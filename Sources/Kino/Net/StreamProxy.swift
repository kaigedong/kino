import Foundation
import Network

/// A loopback HTTP proxy for media playback.
///
/// `AVURLAsset` validates TLS itself and never goes through this app's
/// URLSession, so a NAS with a self-signed certificate is rejected before a
/// single byte is read. A custom URL scheme with a resource-loader delegate
/// would normally solve that, but AVFoundation refuses to determine an asset's
/// type for a non-HTTP scheme and fails with "unsupported URL" before the
/// delegate is consulted. Serving the same bytes from 127.0.0.1 keeps the
/// request on a scheme AVFoundation accepts and on a host with no certificate to
/// argue about, while every read still goes out through the trusting session.
///
/// It speaks just enough HTTP/1.1 for a media player: one request per
/// connection, `Range` honoured, connection closed after the response.
final class StreamProxy {

    private let client: FnOSClient
    private var listener: NWListener?
    /// Total length per stream path, learned from the first response so the
    /// player's follow-up range requests get a correct Content-Range.
    private var knownLength: [String: Int64] = [:]
    private(set) var port: UInt16 = 0
    private let queue = DispatchQueue(label: "app.kino.streamproxy")

    init(client: FnOSClient) {
        self.client = client
    }

    /// Starts on the first free port. Returns false if the listener could not be
    /// created, which the caller surfaces as "video unavailable" rather than
    /// hanging.
    @discardableResult
    func start() -> Bool {
        guard listener == nil else { return true }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: .any)
            listener.newConnectionHandler = { [weak self] conn in
                self?.serve(conn)
            }
            listener.stateUpdateHandler = { [weak self] state in
                if case .ready = state, let p = self?.listener?.port?.rawValue {
                    self?.port = p
                }
            }
            listener.start(queue: queue)
            self.listener = listener
            // The port is assigned asynchronously; wait briefly for it so the
            // first player can be built with a usable URL.
            for _ in 0..<50 where port == 0 {
                Thread.sleep(forTimeInterval: 0.02)
            }
            return port != 0
        } catch {
            return false
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    func url(for path: String) -> URL? {
        guard port != 0 else { return nil }
        return URL(string: "http://127.0.0.1:\(port)\(path)")
    }

    // MARK: - HTTP

    private func serve(_ conn: NWConnection) {
        conn.start(queue: queue)
        // A single receive returns as soon as any byte lands, which can be half
        // a header block; parsing that loses the Range line and the player then
        // waits for a response it will never get. Accumulate until the blank
        // line that ends the head.
        receiveHead(conn, buffer: Data())
    }

    private func receiveHead(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, _ in
            guard let self else { conn.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            let complete = buffer.range(of: Data("\r\n\r\n".utf8)) != nil
            if !complete && !isComplete && buffer.count < 32_768 {
                self.receiveHead(conn, buffer: buffer)
                return
            }
            guard let head = String(data: buffer, encoding: .utf8) else {
                conn.cancel()
                return
            }
            let lines = head.split(separator: "\r\n", omittingEmptySubsequences: false)
            let requestLine = lines.first.map(String.init) ?? ""
            let parts = requestLine.split(separator: " ")
            guard parts.count >= 2 else { conn.cancel(); return }
            let path = String(parts[1])
            let isHead = String(parts[0]).uppercased() == "HEAD"
            // Keep the connection open: a media player sends several requests in
            // sequence (a head probe, then ranges around the index, then the
            // payload) and closing after the first leaves it waiting forever.
            let keepAlive = true

            if ProcessInfo.processInfo.environment["KINO_PROXY_LOG"] == "1" {
                FileHandle.standardError.write(Data("[proxy] \(requestLine) range=\(lines.first(where: { $0.lowercased().hasPrefix("range:") }) ?? "-")\n".utf8))
            }

            var rangeStart: Int64 = 0
            var rangeLength: Int = 1 << 20
            for line in lines.dropFirst() {
                guard line.lowercased().hasPrefix("range:"),
                      let eq = line.range(of: "bytes=") else { continue }
                let spec = line[eq.upperBound...]
                let bounds = spec.split(separator: "-")
                if let first = bounds.first, let s = Int64(first) { rangeStart = s }
                if bounds.count > 1, let last = Int64(bounds[1]), last >= rangeStart {
                    rangeLength = Int(last - rangeStart + 1)
                }
            }

            let total = self.knownLength[path] ?? 0
            Task {
                do {
                    // Ask for the whole requested range and forward it as it
                    // arrives. AVFoundation asks for `bytes=0-<end-of-file>` to
                    // read a duration, and buffering that first means a 200 MB
                    // file has to arrive completely before the first frame.
                    let (bytes, http) = try await self.client.byteStream(
                        path: path, offset: rangeStart, length: rangeLength)
                    let contentLength = Int64(http.value(forHTTPHeaderField: "Content-Length") ?? "") ?? Int64(rangeLength)
                    let fullTotal = Self.total(from: http) ?? (total > 0 ? total : contentLength)
                    self.knownLength[path] = fullTotal

                    let end = rangeStart + max(contentLength, 1) - 1
                    let partial = rangeStart > 0 || contentLength < fullTotal
                    var header = "HTTP/1.1 \(partial ? "206 Partial Content" : "200 OK")\r\n"
                    header += "Content-Type: \(http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream")\r\n"
                    header += "Content-Length: \(isHead ? fullTotal : contentLength)\r\n"
                    header += "Accept-Ranges: bytes\r\n"
                    if partial { header += "Content-Range: bytes \(rangeStart)-\(end)/\(fullTotal)\r\n" }
                    header += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n"

                    if isHead {
                        conn.send(content: Data(header.utf8), completion: .contentProcessed { _ in
                            conn.cancel()
                        })
                        return
                    }
                    conn.send(content: Data(header.utf8), completion: .contentProcessed { _ in })

                    var buffer = Data()
                    buffer.reserveCapacity(64 * 1024)
                    for try await byte in bytes {
                        buffer.append(byte)
                        if buffer.count >= 64 * 1024 {
                            let chunk = buffer
                            buffer.removeAll(keepingCapacity: true)
                            await Self.send(chunk, on: conn)
                        }
                    }
                    if !buffer.isEmpty { await Self.send(buffer, on: conn) }
                    if keepAlive { self.receiveHead(conn, buffer: Data()) } else { conn.cancel() }
                }
            }
        }
    }

    private static func total(from http: HTTPURLResponse) -> Int64? {
        if let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = cr.lastIndex(of: "/"), let n = Int64(cr[cr.index(after: slash)...]) {
            return n
        }
        if let len = http.value(forHTTPHeaderField: "Content-Length"), let n = Int64(len) {
            return n
        }
        return nil
    }

    private static func send(_ data: Data, on conn: NWConnection) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            conn.send(content: data, completion: .contentProcessed { _ in c.resume() })
        }
    }
}

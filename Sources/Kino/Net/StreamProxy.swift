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
/// It speaks just enough HTTP/1.1 for a media player: the client's `Range` is
/// forwarded in the shape it arrived in, the upstream answer is mirrored, and
/// every request gets a response. A request the server refuses is answered with
/// 416 or 502 and the connection is closed, because silence is what makes a
/// player sit out its own timeout.
final class StreamProxy {

    private let client: FnOSClient
    /// `listener` and `port` belong to `queue` alone: the state handler runs there
    /// and is the only place the bound port is learned, so a start on the main
    /// thread and a URL read on a player's thread both go through `onQueue`
    /// instead of touching them.
    private var listener: NWListener?
    private var port: UInt16 = 0
    /// Total length per stream path, learned from the first response so the
    /// player's follow-up range requests get a correct Content-Range.
    private var knownLength: [String: Int64] = [:]
    /// The dictionary is written from the forwarding tasks and read while parsing
    /// the next request, which are different threads.
    private let lengthLock = NSLock()
    private let logs = ProcessInfo.processInfo.environment["KINO_PROXY_LOG"] == "1"
    private let queue = DispatchQueue(label: "app.kino.streamproxy")
    /// Lets `onQueue` tell whether the caller is already running on `queue`.
    private static let queueToken = DispatchSpecificKey<UInt8>()

    /// How much of an open-ended request one response may carry. "Give me the
    /// rest of the file" on a 200 MB video would hold the link for half a minute
    /// while the player is only after the index at the tail, so the span is
    /// bounded and the player asks again for the next slice.
    private static let maxOpenSpan: Int64 = 4 << 20

    init(client: FnOSClient) {
        self.client = client
        queue.setSpecific(key: Self.queueToken, value: 1)
    }

    /// The one door to `listener` and `port`, so they have a single owner. A
    /// caller already on `queue` — a state handler — runs the body inline:
    /// `queue.sync` there would wait for the thread that is already running it.
    private func onQueue<T>(_ body: () -> T) -> T {
        DispatchQueue.getSpecific(key: Self.queueToken) != nil ? body() : queue.sync(execute: body)
    }

    /// Starts on the first free port. Returns false if the listener could not be
    /// created or never became ready, which the caller surfaces as "video
    /// unavailable" rather than hanging.
    @discardableResult
    func start() -> Bool {
        enum Outcome { case running, starting, unbound }

        // The wait for a bound port happens on the caller's thread, never on
        // `queue`: the state handler that ends the wait runs on `queue`, so
        // waiting from inside it would wait for the thread that has to signal.
        let settled = DispatchSemaphore(value: 0)
        let outcome: Outcome = onQueue { () -> Outcome in
            guard listener == nil else { return .running }
            port = 0
            do {
                let params = NWParameters.tcp
                // Loopback and nothing else. Left to itself a listener binds every
                // local interface, and this proxy attaches the session's own
                // Cookie to every upstream request, so on a shared network that
                // is a library anyone can read without signing in. The 127.0.0.1
                // in `url(for:)` only says where this app connects; it hides the
                // exposure rather than preventing it.
                params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
                // The port stays `.any` on both sides: the bind is meant to be
                // "loopback, whichever port is free", and a fixed required port
                // would have to agree with this one or the bind fails. Reuse is
                // kept from the original setup because it is harmless once the
                // endpoint is pinned — it cannot widen a bind that already names
                // an address.
                params.allowLocalEndpointReuse = true
                let listener = try NWListener(using: params, on: .any)
                listener.newConnectionHandler = { [weak self] conn in
                    self?.serve(conn)
                }
                // The port only exists once the listener is ready. That is a state
                // to wait on, not a duration to sleep through: a fixed sleep loop
                // either burns a second of the main thread when the bind is
                // immediate or gives up while the answer is still on its way. The
                // handler runs on the listener's queue and signals exactly once,
                // on ready or on the failure that ends the wait early.
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    switch state {
                    case .ready:
                        // Written on `queue`, where `port` is owned, so a
                        // concurrent `url(for:)` sees 0 until the bind is real and
                        // the bound port afterwards.
                        self?.port = listener?.port?.rawValue ?? 0
                        settled.signal()
                    case .failed, .cancelled:
                        // A listener that died after a successful start must stop
                        // handing out the port it no longer listens on.
                        self?.port = 0
                        settled.signal()
                    default:
                        break
                    }
                }
                self.listener = listener
                listener.start(queue: queue)
                return .starting
            } catch {
                return .unbound
            }
        }

        switch outcome {
        case .unbound:
            return false
        case .running:
            return onQueue { port } != 0
        case .starting:
            // Two seconds is far above the millisecond a loopback bind takes; the
            // timeout only bounds a listener that will never be ready, so the
            // player gets "unavailable" instead of a frozen screen.
            _ = settled.wait(timeout: .now() + 2)
            guard onQueue({ port }) != 0 else {
                onQueue {
                    listener?.cancel()
                    listener = nil
                    port = 0
                }
                return false
            }
            return true
        }
    }

    func stop() {
        // Cancelled under the same owner as the port it serves: a `url(for:)` on
        // another thread must never be handed a port whose socket is already gone.
        onQueue {
            listener?.cancel()
            listener = nil
            port = 0
        }
    }

    func url(for path: String) -> URL? {
        // Synchronous on purpose: the caller needs an answer now, and the value is
        // either the bound port or 0. The block is on `queue` only for the read
        // itself, never while a bind is being awaited.
        let bound = onQueue { port }
        guard bound != 0 else { return nil }
        return URL(string: "http://127.0.0.1:\(bound)\(path)")
    }

    // MARK: - HTTP

    private func serve(_ conn: NWConnection) {
        // One queue per connection. A 200 MB body leaves in 64 KB sends whose
        // completions run on this queue, so sharing it with the listener and
        // with every other connection would queue a download the player is not
        // waiting for in front of the 64 KB sample reads it is.
        let connQueue = DispatchQueue(label: "app.kino.streamproxy.conn")
        conn.start(queue: connQueue)
        // A single receive returns as soon as any byte lands, which can be half
        // a header block; parsing that loses the Range line and the player then
        // waits for a response it will never get. Accumulate until the blank
        // line that ends the head.
        receiveHead(conn, buffer: Data(), queue: connQueue)
    }

    private func receiveHead(_ conn: NWConnection, buffer: Data, queue connQueue: DispatchQueue) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, _ in
            guard let self else { conn.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            let complete = buffer.range(of: Data("\r\n\r\n".utf8)) != nil
            if !complete && !isComplete && buffer.count < 32_768 {
                self.receiveHead(conn, buffer: buffer, queue: connQueue)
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
            let range = Self.requestedRange(in: lines)
            if logs {
                let raw = lines.first(where: { $0.lowercased().hasPrefix("range:") }) ?? "-"
                self.log("\(requestLine) range=\(raw)")
            }
            // Keep the connection open: a media player sends several requests in
            // sequence (a head probe, then ranges around the index, then the
            // payload) and closing after the first leaves it waiting forever.
            Task {
                await self.forward(conn: conn, queue: connQueue, path: path, range: range, isHead: isHead)
            }
        }
    }

    /// Answers one request.
    ///
    /// Every path out of here writes a complete response or closes the
    /// connection. A media player treats an unanswered request as a dead server
    /// and waits for its own timeout, which is the difference between a video
    /// that starts and one that spins for a minute.
    private func forward(conn: NWConnection, queue connQueue: DispatchQueue, path: String,
                         range: FnOSClient.ByteRange?, isHead: Bool) async {
        let knownTotal = cachedTotal(for: path)
        // Set once our own response head is on its way; after that the only
        // honest way to report a failure is to close the connection, because the
        // client has already been promised a body of a stated length.
        var answered = false

        do {
            var upstream = range
            if case let .open(from) = range {
                // An open-ended request has to be bounded here, or one response
                // runs to the end of a 200 MB file. The bound has to respect the
                // file's real length as well: a 4 MiB window starting 40 KB
                // before EOF would end past it, and fnOS answers that with 416.
                let total = knownTotal > 0 ? knownTotal : try await resolveTotal(path: path)
                guard from < total else {
                    finish(conn, status: "416 Range Not Satisfiable",
                           headers: ["Content-Range": "bytes */\(total)", "Content-Length": "0"])
                    return
                }
                upstream = .closed(from: from, to: min(from + Self.maxOpenSpan, total) - 1)
            } else if case let .closed(from, to) = range, knownTotal > 0,
                      from < knownTotal, to >= knownTotal {
                // A player that asks for one byte past the last one should get
                // the tail, not a 416: clamping is what the HTTP spec asks of a
                // server, and fnOS is stricter than that here.
                upstream = .closed(from: from, to: knownTotal - 1)
            }

            let (bytes, http) = try await client.byteStream(path: path, range: upstream)

            if http.statusCode == 416 {
                // The refusal carries no Content-Range of its own, so the total
                // has to come from the cache or a one-byte probe. Without it the
                // player cannot tell "past the end" from "broken".
                let total = knownTotal > 0 ? knownTotal : ((try? await resolveTotal(path: path)) ?? 0)
                guard total > 0 else {
                    finish(conn, status: "502 Bad Gateway", headers: ["Content-Length": "0"])
                    return
                }
                finish(conn, status: "416 Range Not Satisfiable",
                       headers: ["Content-Range": "bytes */\(total)", "Content-Length": "0"])
                return
            }
            guard http.statusCode == 200 || http.statusCode == 206 else {
                finish(conn, status: "502 Bad Gateway", headers: ["Content-Length": "0"])
                return
            }

            let contentLength = Int64(http.value(forHTTPHeaderField: "Content-Length") ?? "") ?? 0
            let total = Self.total(from: http) ?? knownTotal
            if total > 0 { store(total: total, for: path) }

            // Prefer what the server said over what we think we asked for: the
            // two can differ once the range has been clamped.
            var contentRange = http.value(forHTTPHeaderField: "Content-Range")
            if contentRange == nil, http.statusCode == 206, contentLength > 0,
               case let .closed(from, _) = upstream, total > 0 {
                contentRange = "bytes \(from)-\(from + contentLength - 1)/\(total)"
            }
            let status = http.statusCode == 206 ? "206 Partial Content" : "200 OK"
            var head = "HTTP/1.1 \(status)\r\n"
            head += "Content-Type: \(http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream")\r\n"
            // A body with no declared length can only be delimited by closing,
            // and announcing a length we then overrun is worse than closing.
            if contentLength > 0 { head += "Content-Length: \(contentLength)\r\n" }
            if let contentRange { head += "Content-Range: \(contentRange)\r\n" }
            head += "Accept-Ranges: bytes\r\n"
            head += "Connection: \(contentLength > 0 ? "keep-alive" : "close")\r\n\r\n"

            if logs {
                self.log("-> \(http.statusCode) len=\(contentLength) range=\(contentRange ?? "-")")
            }

            answered = true
            conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in })

            if isHead {
                // A HEAD only wanted the shape of the answer; the connection
                // stays usable for the range requests that follow.
                if contentLength > 0 { receiveHead(conn, buffer: Data(), queue: connQueue) } else { conn.cancel() }
                return
            }

            var buffer = Data()
            buffer.reserveCapacity(64 * 1024)
            var sent: Int64 = 0
            var abandoned = false
            for try await byte in bytes {
                buffer.append(byte)
                guard buffer.count >= 64 * 1024 else { continue }
                let chunk = buffer
                buffer.removeAll(keepingCapacity: true)
                if Self.isGone(conn) {
                    abandoned = true
                    break
                }
                if !(await Self.send(chunk, on: conn)) {
                    abandoned = true
                    break
                }
                sent += Int64(chunk.count)
            }
            if !abandoned, !buffer.isEmpty {
                abandoned = !(await Self.send(buffer, on: conn))
                if !abandoned { sent += Int64(buffer.count) }
            }
            if abandoned {
                // A player that gives up on a response should not keep a 200 MB
                // download running over the link it shares with the requests it
                // actually wants; dropping the body stops the pull upstream too.
                if logs { self.log("<- client gone after \(sent) bytes") }
                conn.cancel()
                return
            }
            if logs { self.log("<- \(sent) bytes") }
            if contentLength > 0 { receiveHead(conn, buffer: Data(), queue: connQueue) } else { conn.cancel() }
        } catch {
            // Nothing has been written yet, so the client is still waiting: say
            // something real. After the head is out a short body is the signal,
            // and the client reads a closed connection as a truncated response.
            if answered {
                if logs { self.log("<- aborted mid-body: \(error)") }
                conn.cancel()
            } else {
                finish(conn, status: "502 Bad Gateway", headers: ["Content-Length": "0"])
            }
        }
    }

    /// The client's `Range` in the shape it sent it, or nil for a request without
    /// one. Nil is forwarded as no Range at all: inventing a range changes what
    /// the player is told the file looks like.
    private static func requestedRange(in lines: [Substring]) -> FnOSClient.ByteRange? {
        guard let line = lines.first(where: { $0.lowercased().hasPrefix("range:") }) else { return nil }
        let raw = String(line.drop { $0 != ":" }.dropFirst()).trimmingCharacters(in: .whitespaces)
        guard raw.lowercased().hasPrefix("bytes=") else { return .other(raw) }
        let spec = raw.dropFirst("bytes=".count)
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return .other(raw) }
        let first = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let second = String(parts[1]).trimmingCharacters(in: .whitespaces)
        if first.isEmpty, let n = Int64(second), n > 0 { return .suffix(length: n) }
        if second.isEmpty, let from = Int64(first), from >= 0 { return .open(from: from) }
        if let from = Int64(first), let to = Int64(second), from >= 0, to >= from {
            return .closed(from: from, to: to)
        }
        return .other(raw)
    }

    /// Learns a stream's full length without downloading it: a one-byte range
    /// makes fnOS answer with `Content-Range: bytes 0-0/<total>`. The result is
    /// cached, so this costs one extra round trip per path, once.
    private func resolveTotal(path: String) async throws -> Int64 {
        let (_, http) = try await client.byteStream(path: path, range: .closed(from: 0, to: 0))
        guard let total = Self.total(from: http), total > 0 else {
            throw FnOSError.http(http.statusCode)
        }
        store(total: total, for: path)
        return total
    }

    /// The file's full length as the server states it. A 206 states it after the
    /// slash in `Content-Range`; a 200 can only be the whole file.
    private static func total(from http: HTTPURLResponse) -> Int64? {
        if let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = cr.lastIndex(of: "/"),
           let n = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)), n > 0 {
            return n
        }
        if http.statusCode == 200,
           let len = http.value(forHTTPHeaderField: "Content-Length"),
           let n = Int64(len), n > 0 {
            return n
        }
        return nil
    }

    private func cachedTotal(for path: String) -> Int64 {
        lengthLock.lock()
        defer { lengthLock.unlock() }
        return knownLength[path] ?? 0
    }

    private func store(total: Int64, for path: String) {
        guard total > 0 else { return }
        lengthLock.lock()
        defer { lengthLock.unlock() }
        knownLength[path] = total
    }

    /// Writes a complete, bodiless response and closes. Error answers are the one
    /// place a connection is deliberately ended: the player retries on a fresh
    /// one, and leaving this one open invites a repeat the error still applies to.
    private func finish(_ conn: NWConnection, status: String, headers: [String: String]) {
        var head = "HTTP/1.1 \(status)\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        head += "Connection: close\r\n\r\n"
        if logs { log("<- \(status)") }
        conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in conn.cancel() })
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("[proxy] \(message)\n".utf8))
    }

    /// False means the peer has gone. A player that abandons a response closes
    /// its end, and the first send after that is the only cheap notice of it.
    private static func send(_ data: Data, on conn: NWConnection) async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            conn.send(content: data, completion: .contentProcessed { error in c.resume(returning: error == nil) })
        }
    }

    private static func isGone(_ conn: NWConnection) -> Bool {
        switch conn.state {
        case .failed, .cancelled: return true
        default: return false
        }
    }
}

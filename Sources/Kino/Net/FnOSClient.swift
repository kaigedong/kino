import Foundation

enum FnOSError: LocalizedError {
    case badURL
    case unauthorized
    case server(code: Int, msg: String)
    case http(Int)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "地址无效"
        case .unauthorized: return "登录已失效，请重新登录"
        case let .server(code, msg): return "服务返回 \(code)：\(msg)"
        case let .http(code): return "HTTP \(code)"
        case let .decoding(detail): return "响应解析失败：\(detail)"
        }
    }
}

/// Talks to one fnOS server. Identity is the session cookie the web app itself
/// produced, sent verbatim; request signing reproduces the web app's `authx`.
struct FnOSClient {

    let base: URL
    /// The whole Cookie header the web app's own session produces. fnOS has
    /// moved this twice (`Trim-MC-token`, now `osrt` + `ost`), so the app stores
    /// whatever the login page actually left behind rather than a named field
    /// that will be renamed again.
    let cookie: String
    /// Prefix the stream endpoints hang off. An account session uses `/p`; a
    /// public share mounts the whole photo app under `/s/<id>/busapi/p`, so the
    /// same photo needs a different path. Hardcoding `/p` here 401s on a share.
    var streamBase: String = "/p"

    /// A NAS on the LAN almost always presents a self-signed certificate. The
    /// system refuses it, so the app accepts the trust for the one host the
    /// person typed and nothing else.
    private let session: URLSession

    init(base: URL, cookie: String, streamBase: String = "/p") {
        self.base = base
        self.cookie = cookie
        self.streamBase = streamBase
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = true
        cfg.httpCookieAcceptPolicy = .always
        cfg.timeoutIntervalForRequest = 25
        cfg.waitsForConnectivity = false
        self.session = URLSession(
            configuration: cfg,
            delegate: HostTrust(host: base.host),
            delegateQueue: nil
        )
    }

    private static let decoder: JSONDecoder = JSONDecoder()

    // MARK: - Core

    func url(_ path: String, _ query: [(String, String)] = []) -> URL? {
        guard var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        c.path = path.hasPrefix("/") ? path : "/" + path
        c.queryItems = query.isEmpty ? nil : query.map { URLQueryItem(name: $0.0, value: $0.1) }
        return c.url
    }

    func get<T: Decodable>(_ path: String, _ query: [(String, String)] = []) async throws -> T {
        guard let url = url(path, query) else { throw FnOSError.badURL }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(Signer.authx(path: path, query: query), forHTTPHeaderField: "authx")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        return try await send(req)
    }

    // MARK: - Writes
    //
    // A POST is signed the same way as a GET except that the payload hash is
    // `md5(body)`: the exact bytes on the wire, not a re-serialisation and not a
    // quoted JSON string. Verified against a captured `magic-search/do` request,
    // which is what unblocked every write in this app.

    private func signedPost(_ path: String, body: Data) -> URLRequest? {
        guard let url = url(path) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(Signer.authx(path: path, body: body, method: "POST"), forHTTPHeaderField: "authx")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        req.httpBody = body
        return req
    }

    /// Most write endpoints answer with `data: null` and only the code matters.
    func postVoid(_ path: String, json: [String: Any] = [:]) async throws {
        let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        guard let req = signedPost(path, body: data) else { throw FnOSError.badURL }
        let (resp, http) = try await sendRaw(req)
        let _: Empty = try Self.checkEnvelope(resp, http)
    }

    func post<T: Decodable>(_ path: String, json: [String: Any] = [:]) async throws -> T {
        let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        guard let req = signedPost(path, body: data) else { throw FnOSError.badURL }
        let (resp, http) = try await sendRaw(req)
        return try Self.checkEnvelope(resp, http)
    }

    private func sendRaw(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw FnOSError.http(-1) }
        if http.statusCode == 401 { throw FnOSError.unauthorized }
        guard http.statusCode == 200 else { throw FnOSError.http(http.statusCode) }
        return (data, http)
    }

    private struct CodeOnly: Decodable { let code: Int; let msg: String? }

    private static func checkEnvelope<T: Decodable>(_ data: Data, _ http: HTTPURLResponse) throws -> T {
        let bare = try? decoder.decode(CodeOnly.self, from: data)
        if let bare, bare.code != 0 { throw FnOSError.server(code: bare.code, msg: bare.msg ?? "") }
        if T.self == Empty.self { return Empty() as! T }
        guard let env = try? decoder.decode(Envelope<T>.self, from: data) else {
            throw FnOSError.decoding("无法解析响应")
        }
        if env.code != 0 { throw FnOSError.server(code: env.code, msg: env.msg ?? "") }
        guard let payload = env.data else { throw FnOSError.decoding("data 为空") }
        return payload
    }

    private func send<T: Decodable>(_ req: URLRequest) async throws -> T {
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw FnOSError.http(-1) }
        if http.statusCode == 401 { throw FnOSError.unauthorized }
        guard http.statusCode == 200 else { throw FnOSError.http(http.statusCode) }
        do {
            let env = try Self.decoder.decode(Envelope<T>.self, from: data)
            if env.code != 0 { throw FnOSError.server(code: env.code, msg: env.msg ?? "") }
            guard let payload = env.data else { throw FnOSError.decoding("data 为空") }
            return payload
        } catch let e as FnOSError {
            throw e
        } catch {
            throw FnOSError.decoding(String(describing: error).prefix(160).description)
        }
    }

    // MARK: - Streams
    //
    // Thumbnails and originals are plain GETs with no envelope, so they are
    // fetched as data and handed to SwiftUI as images.

    enum ThumbSize: String { case xs, s, m, o }

    func thumbPath(_ p: Photo, _ size: ThumbSize = .s) -> String? {
        guard let uuid = p.photoUUID else { return nil }
        return "\(streamBase)/api/v1/stream/p/t/\(p.id)/\(size.rawValue)/\(uuid)"
    }

    func originalPath(_ p: Photo) -> String { "\(streamBase)/api/v1/stream/v/\(p.id)" }

    func imageData(_ path: String) async throws -> Data {
        try await imageData(path: path, onProgress: nil)
    }

    /// The bytes of one stream, reported while they arrive.
    ///
    /// A cold original is not a slow transfer, it is a slow first byte: the NAS
    /// renders the `o` rendition when it is first asked for (12.15 s for an
    /// 8.4 MB RAW preview, 0.56 s warm). `data(for:)` says nothing until the
    /// last byte, so the viewer could not tell "rendering" from "stuck". A
    /// download task reports each chunk, and writing to a file rather than
    /// growing a `Data` in memory is what keeps that report free.
    func imageData(
        path: String,
        onProgress: (@MainActor (Int64, Int64) -> Void)?
    ) async throws -> Data {
        guard let url = url(path) else { throw FnOSError.badURL }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(Signer.authx(path: path), forHTTPHeaderField: "authx")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        // The task delegate is the only way to see `didWriteData`; the session's
        // own delegate (`HostTrust`) still answers the certificate challenge.
        let (file, resp) = try await session.download(for: req, delegate: ByteProgress(onProgress))
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = resp as? HTTPURLResponse else { throw FnOSError.http(-1) }
        guard http.statusCode == 200 else {
            throw http.statusCode == 401 ? FnOSError.unauthorized : FnOSError.http(http.statusCode)
        }
        return try Data(contentsOf: file)
    }

    /// A byte range kept in the shape it was asked for.
    ///
    /// fnOS answers 416 when an explicit end runs past the end of the file, so an
    /// open-ended request has to stay open-ended across the hop: rewriting it as
    /// `start-(start+length-1)` is what made the tail of every video — and so the
    /// `moov` of every non-faststart file — unreachable. `.other` carries a shape
    /// this client does not understand (a multipart range, say) through
    /// unchanged instead of guessing at it.
    enum ByteRange: Equatable {
        case closed(from: Int64, to: Int64)
        case open(from: Int64)
        case suffix(length: Int64)
        case other(String)

        var header: String {
            switch self {
            case let .closed(from, to): return "bytes=\(from)-\(to)"
            case let .open(from): return "bytes=\(from)-"
            case let .suffix(length): return "bytes=-\(length)"
            case let .other(raw): return raw
            }
        }
    }

    /// A byte range as a byte stream, so a large range can be forwarded while it
    /// arrives instead of being buffered first. A player asks for whole files;
    /// waiting for a buffered copy is what made playback time out.
    ///
    /// A refused range is returned rather than thrown: a 416 is a usable answer
    /// carrying the total size the caller has to relay, not a transport failure.
    func byteStream(path: String, range: ByteRange?) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        guard let url = url(path) else { throw FnOSError.badURL }
        var req = URLRequest(url: url)
        if let range { req.setValue(range.header, forHTTPHeaderField: "Range") }
        req.setValue(Signer.authx(path: path), forHTTPHeaderField: "authx")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        let (bytes, resp) = try await session.bytes(for: req)
        guard let http = resp as? HTTPURLResponse else { throw FnOSError.http(-1) }
        if http.statusCode == 401 { throw FnOSError.unauthorized }
        return (bytes, http)
    }

    /// One byte range of a stream. AVFoundation asks for ranges, never for whole
    /// files, so a video has to be served the same way from here.
    func streamRange(path: String, offset: Int64, length: Int) async throws -> (data: Data, total: Int64, contentType: String?) {
        guard let url = url(path) else { throw FnOSError.badURL }
        var req = URLRequest(url: url)
        req.setValue("bytes=\(offset)-\(offset + Int64(length) - 1)", forHTTPHeaderField: "Range")
        req.setValue(Signer.authx(path: path), forHTTPHeaderField: "authx")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw FnOSError.http(-1) }
        if http.statusCode == 401 { throw FnOSError.unauthorized }
        guard http.statusCode == 200 || http.statusCode == 206 else { throw FnOSError.http(http.statusCode) }

        var total: Int64 = Int64(data.count)
        if let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = cr.lastIndex(of: "/"),
           let n = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)) {
            total = n
        } else if let len = http.value(forHTTPHeaderField: "Content-Length"), let n = Int64(len) {
            total = n
        }
        return (data, total, http.value(forHTTPHeaderField: "Content-Type"))
    }

    // MARK: - Endpoints

    func galleryTimeline() async throws -> TimelinePage {
        try await get("/p/api/v1/gallery/timeline", [("lan", "zh-CN")])
    }

    /// One endpoint covers the whole read surface: a date window, one album, the
    /// favourites filter and a keyword search are all the same query with an
    /// extra parameter. `start_time` / `end_time` take underscores and
    /// `mode=index` is required; the camelCase the album endpoints use is
    /// rejected here with `code 400 invalid params`.
    func gallery(
        from: String = "2000:01:01 00:00:00",
        to: String = "2030:12:31 23:59:59",
        limit: Int = 600,
        offset: Int = 0,
        albumId: Int? = nil,
        keyword: String? = nil,
        favoritesOnly: Bool = false
    ) async throws -> GalleryPage {
        var q: [(String, String)] = [
            ("start_time", from), ("end_time", to),
            ("limit", "\(limit)"), ("offset", "\(offset)"), ("mode", "index"),
        ]
        if let albumId { q.append(("album_id", "\(albumId)")) }
        if let keyword, !keyword.isEmpty { q.append(("keyword", keyword)) }
        if favoritesOnly { q.append(("is_collect", "1")) }
        return try await get("/p/api/v1/gallery/getList", q)
    }

    /// The bin keeps the same photo shape as the library, plus `createdAt`.
    func recycleBin(limit: Int = 300, offset: Int = 0) async throws -> GalleryPage {
        try await get("/p/api/v1/recycle-bin/list", [
            ("start_time", "2000:01:01 00:00:00"), ("end_time", "2030:12:31 23:59:59"),
            ("limit", "\(limit)"), ("offset", "\(offset)"), ("mode", "index"),
        ])
    }

    /// The fields the server will accept as search filters, with their values.
    // MARK: - Write endpoints
    //
    // Paths and bodies read out of the shipped bundle rather than guessed.

    func setFavorite(_ ids: [Int], on: Bool) async throws {
        try await postVoid(on ? "/p/api/v1/preview/collect" : "/p/api/v1/preview/collect/cancel",
                           json: ["ids": ids])
    }

    func moveToTrash(_ ids: [Int]) async throws {
        try await postVoid("/p/api/v1/recycle-bin/add", json: ["ids": ids])
    }

    func restoreFromTrash(_ ids: [Int]) async throws {
        try await postVoid("/p/api/v1/recycle-bin/restore", json: ["ids": ids])
    }

    func deleteForever(_ ids: [Int]) async throws {
        try await postVoid("/p/api/v1/recycle-bin/delete", json: ["ids": ids])
    }

    /// Emptying the bin is not finished when this call returns: the server
    /// answers `clean-all` with a *background task* and deletes the files
    /// afterwards, so the list is still full the moment the envelope says
    /// `code 0`. The web app follows the task and shows its percentage; we have
    /// no push channel, so the honest equivalent is to watch the list until it
    /// drains. Without the wait the caller reloads a bin that still holds every
    /// photograph it just "cleared", which reads as the button having done
    /// nothing.
    ///
    /// Returns `true` when the bin is empty, `false` if it is still draining
    /// after `timeout` (the task keeps going on the server; the caller should
    /// say so rather than claim success).
    @discardableResult
    func cleanTrash(timeout: TimeInterval = 20) async throws -> Bool {
        // Nothing to delete: do not hand the server an empty task.
        if try await trashIsEmpty() { return true }
        try await postVoid("/p/api/v1/recycle-bin/clean-all")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 400_000_000)
            if try await trashIsEmpty() { return true }
        }
        return try await trashIsEmpty()
    }

    /// One item is enough to answer "is there anything left": the bin is either
    /// empty or it is not.
    private func trashIsEmpty() async throws -> Bool {
        (try await recycleBin(limit: 1)).list?.isEmpty ?? true
    }

    func createAlbum(name: String, ids: [Int]) async throws {
        try await postVoid("/p/api/v1/album/create", json: ["album_name": name, "ids": ids])
    }

    func addToAlbum(ids: [Int], albumId: Int, albumName: String) async throws {
        try await postVoid("/p/api/v1/gallery/addTo/album",
                           json: ["ids": ids, "album_id": albumId, "album_name": albumName])
    }

    /// Natural-language search. The web app calls this "AI 搜索"; the keyword is
    /// a sentence, not a filename.
    func magicSearch(_ keyword: String) async throws -> GalleryPage {
        try await post("/p/api/v1/magic-search/do",
                       json: ["keyword": keyword, "antiFilters": [String]()])
    }

    /// A person's photos. The endpoint wants the date window twice — once
    /// snake_case, once camelCase — and rejects the request with
    /// `code 400 invalid params` if either pair is missing, which is not a
    /// guess: this is the parameter set the web app sends.
    func personPhotos(personId: Int, limit: Int = 600) async throws -> GalleryPage {
        let from = "2000:01:01 00:00:00", to = "2030:12:31 23:59:59"
        return try await get("/p/api/v1/ai-person/photoLibrary/list", [
            ("personId", "\(personId)"),
            ("start_time", from), ("end_time", to),
            ("startTime", from), ("endTime", to),
            ("limit", "\(limit)"), ("offset", "0"),
        ])
    }

    func searchFilters() async throws -> SearchFilterPage {
        try await get("/p/api/v1/search/filterlist", [("show_shooting_information", "1")])
    }

    func albumDay(albumId: Int, from: String, to: String, limit: Int = 600) async throws -> GalleryPage {
        try await get("/p/api/v1/album/baby/getList", [
            ("startTime", from), ("endTime", to), ("albumId", "\(albumId)"),
            ("offset", "0"), ("limit", "\(limit)"),
        ])
    }

    func albums() async throws -> AlbumListPage {
        try await get("/p/api/v1/album/list", [
            ("sort_by", "date_time"), ("sort_direction", "desc"),
            ("offset", "0"), ("limit", "500"), ("lan", "zh-CN"),
        ])
    }

    func people() async throws -> PersonPage {
        try await get("/p/api/v1/ai-person/list", [
            ("orderBy", "name"), ("getAll", "true"), ("lan", "zh-CN"),
        ])
    }

    func smartCategories(_ main: String) async throws -> SmartCategoryPage {
        try await get("/p/api/v1/ai-smart-rec/categories", [
            ("mainCategory", main), ("limit", "60"), ("lan", "zh-CN"),
        ])
    }

    func grants() async throws -> AlbumListPage {
        try await get("/p/api/v1/album_grant/list_to_me", [
            ("offset", "0"), ("limit", "200"),
            ("sort_by", "share_mod_time"), ("sort_direction", "desc"),
        ])
    }

    func tags() async throws -> TagPage {
        try await get("/p/api/v1/explore/tags", [("offset", "0"), ("limit", "200"), ("lan", "zh-CN")])
    }

    func places() async throws -> PlacePage {
        try await get("/p/api/v1/explore/geos", [("offset", "0"), ("limit", "200"), ("lan", "zh-CN")])
    }

    func userInfo() async throws -> AccountInfo {
        try await get("/p/api/v1/user/info")
    }

    func shareLinks() async throws -> ShareLinkPage {
        try await get("/p/api/v1/share_link/list", [("offset", "0"), ("limit", "100")])
    }

    func sysConfig() async throws -> [String: JSONAny] {
        try await get("/p/api/v1/sys_config/list", [("lan", "zh-CN")])
    }

    /// The probe the connect sheet runs: a cheap endpoint whose failure mode is
    /// unambiguous (401 = identity, 5000 = signing, 200 = good).
    func probe() async throws -> String {
        let me: AccountInfo = try await get("/p/api/v1/user/info")
        return me.name ?? "ok"
    }
}

/// A lane for values whose shape the app does not pin down — configuration
/// blobs, user info. Decoding them strictly would break on any server version.
struct JSONAny: Decodable {
    let value: Any
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { value = v }
        else if let v = try? c.decode(Int.self) { value = v }
        else if let v = try? c.decode(Double.self) { value = v }
        else if let v = try? c.decode(String.self) { value = v }
        else if let v = try? c.decode([JSONAny].self) { value = v.map(\.value) }
        else if let v = try? c.decode([String: JSONAny].self) { value = v.mapValues(\.value) }
        else { value = NSNull() }
    }
}


/// Accepts the server trust of exactly one host. A photo app for a home NAS
/// has no alternative: the certificate is self-signed and there is no CA to
/// validate against. Scoping to the host the person entered means the app does
/// not silently trust anything else it is asked to fetch.
final class HostTrust: NSObject, URLSessionDelegate {
    private let host: String?
    init(host: String?) { self.host = host }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              challenge.protectionSpace.host == host
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

/// Reports how much of a download has arrived, at about 10 Hz.
///
/// `URLSession` calls this from its own queue, one message per received chunk —
/// far more than a progress bar can use. Throttling here rather than in the view
/// keeps the rate in one place, and hopping to the main actor means the caller
/// can drive the view's own state without knowing this is not main-actor code.
private final class ByteProgress: NSObject, URLSessionDownloadDelegate {
    private let report: (@MainActor (Int64, Int64) -> Void)?
    /// Nanoseconds of the last report. Zero on the first chunk, so that one goes
    /// out at once and the bar has a value instead of an empty track.
    private var lastReport: UInt64 = 0

    init(_ report: (@MainActor (Int64, Int64) -> Void)?) {
        self.report = report
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        // A server that sends no length (-1) leaves the caller nothing to fill,
        // so it keeps the bar it already has rather than resetting it.
        guard let report, totalBytesExpectedToWrite > 0 else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now &- lastReport >= 100_000_000 else { return }
        lastReport = now
        Task { @MainActor in report(totalBytesWritten, totalBytesExpectedToWrite) }
    }

    /// Empty on purpose: `download(for:delegate:)` hands the finished file back
    /// to `FnOSClient`, so this half of the protocol has no work to do.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

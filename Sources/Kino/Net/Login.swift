import CommonCrypto
import Foundation

/// Native sign-in for fnOS.
///
/// There is no login endpoint. `POST /p/api/v1/login` answers 501; the whole
/// handshake is one encrypted WebSocket frame, followed by one plain HTTP call
/// that spends the ticket it returns. That second call is what mints the
/// session cookies, and it is the step that took a captured real sign-in to
/// find.
///
/// Shape, measured end to end:
///
///     WS  → {"req":"util.crypto.getRSAPub","reqid":…}     ← the RSA key + salt
///     WS  → {"req":"encrypted","iv":…,"rsa":…,"aes":…}
///     WS  ← {"ticket":…,"secret":…,"uid":…,"result":"succ"}
///     HTTP → POST /app/ticket {"ticket":…}                ← rotates ost and osrt
///
/// The password never leaves the process except inside the AES ciphertext. Only
/// the AES key is wrapped with RSA, so the password is not itself protected by
/// the public key — that is the server's design, not a choice here.
///
/// A browsing client needs nothing beyond the cookies: everything afterwards is
/// HTTP with an `authx` header. The `secret` in the reply signs ordinary
/// websocket RPC, which this app never uses.
enum NativeLogin {

    struct Session {
        let cookie: String
        let uid: Int?
        let isAdmin: Bool
        let secret: String?
    }

    enum Failure: LocalizedError {
        case address(String)
        case unreachable(String)
        case rejected(errno: Int, message: String?)
        case ticketFailed
        case noCookies

        var errorDescription: String? {
            switch self {
            case .address(let s): return s
            case .unreachable(let s): return s
            case .rejected(let code, let msg):
                // 131072 is the server's E_USER_PASSWD_ERROR. Naming it is worth
                // more than echoing a number nobody can look up.
                if code == 131072 { return "账号或密码不对" }
                if code == 131073 { return "账号不存在" }
                return msg ?? "登录被拒绝（errno \(code)）"
            case .ticketFailed: return "登录成功但换取会话失败"
            case .noCookies: return "服务器没有下发会话 cookie"
            }
        }
    }

    // MARK: - Entry point

    static func signIn(base: URL, account: String, password: String) async throws -> Session {
        guard base.scheme != nil, base.host != nil else {
            throw Failure.address("地址要形如 https://192.168.x.x:5667")
        }

        let session = makeSession(base: base)
        let socket = try await openSocket(session: session, base: base)
        defer { socket.cancel(with: .goingAway, reason: nil) }

        let (pub, si) = try await requestRSAKey(socket: socket)
        let envelope = try buildEnvelope(account: account, password: password, publicKeyPEM: pub, si: si)
        try await send(envelope, on: socket)

        let reply = try await receiveJSON(socket: socket)
        let result = reply["result"] as? String
        let errno = reply["errno"] as? Int ?? 0
        guard result == "succ" else {
            throw Failure.rejected(errno: errno, message: reply["reason"] as? String ?? reply["msg"] as? String)
        }
        guard let ticket = reply["ticket"] as? String, !ticket.isEmpty else {
            throw Failure.ticketFailed
        }

        // Spending the ticket is what sets the cookies. Sending authx here would
        // be wrong: this route sits outside the signed API.
        try await spendTicket(ticket, session: session, base: base)

        let cookies = HTTPCookieStorage.shared.cookies(for: base) ?? []
        let parts = cookies
            .filter { ["osrt", "ost"].contains($0.name) && !$0.value.isEmpty }
            .map { "\($0.name)=\($0.value)" }
            .sorted()
        guard !parts.isEmpty else { throw Failure.noCookies }

        return Session(
            cookie: parts.joined(separator: "; "),
            uid: reply["uid"] as? Int,
            isAdmin: reply["admin"] as? Bool ?? false,
            secret: reply["secret"] as? String
        )
    }

    // MARK: - Sign out

    /// Deletes every cookie this server left on the device.
    ///
    /// Signing out clears the vault, but the session itself is not in the vault:
    /// the ticket exchange writes `osrt` and `ost` into
    /// `HTTPCookieStorage.shared` (see `makeSession`), and that store is per-app
    /// and persisted. Left alone, the cookies outlive the password that earned
    /// them: the next start can still reach the server, and the next person to
    /// open the app inherits a signed-in session.
    ///
    /// Deliberately not `@MainActor`: the store synchronises its own access, and
    /// both sign-out paths should be able to call this without gaining an
    /// isolation requirement.
    static func purgeSessionCookies(for base: URL) {
        guard let host = base.host, !host.isEmpty else { return }
        purgeSessionCookies(host: host)
    }

    /// The sign-out paths keep the server as a host string (`AppModel.serverLabel`,
    /// `SessionVault.Identity.base`), so the URL form above is a convenience, not
    /// the only way in.
    static func purgeSessionCookies(host: String) {
        let host = host.lowercased()
        guard !host.isEmpty else { return }
        let store = HTTPCookieStorage.shared
        // `cookies(for:)` filters by URL, which skips a cookie whose domain or path
        // does not cover that URL — close to the ones a stale session leaves
        // behind. Matching the cookie's own domain is what makes this leave none.
        for cookie in store.cookies ?? [] where domain(of: cookie, covers: host) {
            store.deleteCookie(cookie)
        }
    }

    /// A cookie's `domain` is `host` for a host-only cookie and `.host` for a
    /// domain cookie; both cover the host itself and, for the latter, everything
    /// below it.
    private static func domain(of cookie: HTTPCookie, covers host: String) -> Bool {
        var domain = cookie.domain.lowercased()
        if domain.hasPrefix(".") { domain.removeFirst() }
        guard !domain.isEmpty else { return false }
        return host == domain || host.hasSuffix("." + domain)
    }

    // MARK: - Transport

    private static func makeSession(base: URL) -> URLSession {
        // `.default` rather than `.ephemeral`: an ephemeral configuration keeps
        // its own cookie store, and assigning the shared one to it is not
        // guaranteed. The ticket exchange only proves itself through Set-Cookie,
        // so this has to be the store that is actually written to.
        let cfg = URLSessionConfiguration.default
        cfg.httpShouldSetCookies = true
        cfg.httpCookieAcceptPolicy = .always
        cfg.timeoutIntervalForRequest = 20
        return URLSession(configuration: cfg, delegate: HostTrust(host: base.host), delegateQueue: nil)
    }

    private static func openSocket(session: URLSession, base: URL) async throws -> URLSessionWebSocketTask {
        var comps = URLComponents()
        comps.scheme = base.scheme == "https" ? "wss" : "ws"
        comps.host = base.host
        comps.port = base.port
        comps.path = base.path.appending("/websocket").replacingOccurrences(of: "//", with: "/")
        comps.queryItems = [URLQueryItem(name: "type", value: "main")]
        guard let url = comps.url else { throw Failure.address("地址无法组成 WebSocket URL") }

        let task = session.webSocketTask(with: url)
        task.resume()
        return task
    }

    private static func send(_ frame: [String: Any], on socket: URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject: frame, options: [.sortedKeys])
        guard let text = String(data: data, encoding: .utf8) else {
            throw Failure.unreachable("请求无法序列化")
        }
        try await socket.send(.string(text))
    }

    private static func receiveJSON(socket: URLSessionWebSocketTask) async throws -> [String: Any] {
        let message: URLSessionWebSocketTask.Message = try await socket.receive()
        let text: String
        switch message {
        case .string(let s): text = s
        case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
        @unknown default: text = ""
        }
        guard let data = text.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.unreachable("服务器返回了无法解析的帧")
        }
        return obj
    }

    // MARK: - Handshake

    private static func requestRSAKey(socket: URLSessionWebSocketTask) async throws -> (String, String) {
        try await send(["req": "util.crypto.getRSAPub", "reqid": requestID()], on: socket)
        let reply = try await receiveJSON(socket: socket)
        guard let pub = reply["pub"] as? String, !pub.isEmpty else {
            throw Failure.unreachable("没有拿到服务器公钥")
        }
        // The salt is per connection and must travel inside the ciphertext, so a
        // missing one is fatal rather than optional.
        let si = (reply["si"] as? String) ?? (reply["si"].map { "\($0)" } ?? "")
        guard !si.isEmpty else { throw Failure.unreachable("没有拿到连接盐值") }
        return (pub, si)
    }

    // MARK: - Envelope

    private static func buildEnvelope(
        account: String,
        password: String,
        publicKeyPEM: String,
        si: String
    ) throws -> [String: Any] {
        // The key is 32 random characters, used as raw bytes. It is not a digest
        // and not base64-decoded; that detail matters because it changes the
        // cipher key.
        let keystream = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
        let aesKey = String((0..<32).map { _ in keystream.randomElement()! })
        var iv = Data(count: 16)
        _ = iv.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }

        let document: [String: Any] = [
            "user": account,
            "password": password,
            "deviceName": deviceName(),
            "deviceType": "PC",
            "stay": true,
            "did": deviceID(),
            "ver": 2,
            "reqid": requestID(),
            "req": "user.login",
            "si": si,
        ]
        let plain = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])

        guard let cipher = aesCBCEncrypt(plain, key: Data(aesKey.utf8), iv: iv) else {
            throw Failure.unreachable("本地加密失败")
        }
        guard let key = rsaPublicKey(fromPEM: publicKeyPEM) else {
            throw Failure.unreachable("服务器公钥无法解析")
        }
        var error: Unmanaged<CFError>?
        guard let wrapped = SecKeyCreateEncryptedData(
            key, .rsaEncryptionPKCS1, Data(aesKey.utf8) as CFData, &error
        ) as Data? else {
            throw Failure.unreachable("无法用服务器公钥封装密钥")
        }

        return [
            "req": "encrypted",
            "iv": iv.base64EncodedString(),
            "rsa": wrapped.base64EncodedString(),
            "aes": cipher.base64EncodedString(),
        ]
    }

    private static func spendTicket(_ ticket: String, session: URLSession, base: URL) async throws {
        guard let url = URL(string: "/app/ticket", relativeTo: base) else {
            throw Failure.address("地址无效")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = try JSONSerialization.data(withJSONObject: ["ticket": ticket], options: [.sortedKeys])
        req.httpBody = body

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw Failure.ticketFailed
        }
        _ = data
    }

    // MARK: - Crypto

    private static func aesCBCEncrypt(_ plain: Data, key: Data, iv: Data) -> Data? {
        var out = Data(count: plain.count + kCCBlockSizeAES128)
        var written = 0
        let status = out.withUnsafeMutableBytes { outBuf -> Int32 in
            guard let outBase = outBuf.baseAddress else { return Int32(kCCParamError) }
            return key.withUnsafeBytes { keyBuf in
                iv.withUnsafeBytes { ivBuf in
                    plain.withUnsafeBytes { inBuf in
                        CCCrypt(
                            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBuf.baseAddress, key.count,
                            ivBuf.baseAddress,
                            inBuf.baseAddress, plain.count,
                            outBase, outBuf.count,
                            &written
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess, written > 0 else { return nil }
        return out.prefix(written)
    }

    /// `SecKeyCreateWithData` wants PKCS#1, not the SPKI wrapper the server
    /// publishes. For a 2048-bit key the inner structure starts right after the
    /// BIT STRING header, so the marker is stable and worth locating rather than
    /// hardcoding a byte count.
    private static func rsaPublicKey(fromPEM pem: String) -> SecKey? {
        let body = pem
            .replacingOccurrences(of: "-----BEGIN PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END PUBLIC KEY-----", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard let der = Data(base64Encoded: body) else { return nil }

        let marker: [UInt8] = [0x03, 0x82, 0x01, 0x0F, 0x00]
        var pkcs1 = der
        let bytes = [UInt8](der)
        if let start = firstIndex(of: marker, in: bytes) {
            pkcs1 = der.subdata(in: (start + marker.count)..<der.count)
        }

        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: pkcs1.count * 8,
        ]
        return SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, nil)
    }

    private static func firstIndex(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
        for i in 0...(haystack.count - needle.count) where haystack[i] == needle[0] {
            if Array(haystack[i..<(i + needle.count)]) == needle { return i }
        }
        return nil
    }

    // MARK: - Identity of this device

    private static func requestID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).lowercased()
    }

    /// Stable per install: the server treats a new device id as a new device, and
    /// a fresh one on every launch would litter the account's device list.
    private static func deviceID() -> String {
        let key = "app.kino.deviceID"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let base36 = String(Int(Date().timeIntervalSince1970 * 1000), radix: 36)
        let rand = { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(13)) }
        let made = "\(base36)-\(rand())-\(rand())"
        UserDefaults.standard.set(made, forKey: key)
        return made
    }

    private static func deviceName() -> String {
        #if os(tvOS)
        return "AppleTV"
        #else
        return "macOS-Kino"
        #endif
    }
}

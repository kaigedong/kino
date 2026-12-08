import Foundation

/// Mints a session from the credentials a person types.
///
/// This is a seam, not an implementation. The fnOS login endpoint is still being
/// reverse-engineered, so every attempt throws rather than returning a client
/// that would fail on its first request: a screen that says 已连接 while holding
/// no session is worse than one that says what it is waiting for.
///
/// Everything downstream already works. Once `signIn` returns a client whose
/// cookie header came from the server's own login response, the timeline,
/// thumbnails and viewer need no change.
enum SignInService {

    enum Failure: LocalizedError {
        case badAddress
        case notImplemented

        var errorDescription: String? {
            switch self {
            case .badAddress:
                return "地址要形如 https://192.168.x.x:5667"
            case .notImplemented:
                return "登录接口还没接上。缺三样东西：fnOS 的登录端点路径、它要求的请求体形状，以及响应里哪个 Set-Cookie 是会话（已知会话是 osrt + ost，但登录那一步还没抓到）。暂时用 KINO_COOKIE 注入一个现成会话。"
            }
        }
    }

    /// TODO(login): POST the account and password to fnOS's login endpoint, read
    /// the session cookie off the response, and return a client carrying it.
    ///
    /// Known: the session is the cookie pair `osrt` + `ost`, sent verbatim as the
    /// Cookie header; the request signing in `Signer` may or may not apply to the
    /// login call itself.
    /// Missing: the endpoint path, the body shape, and whether the cookie lands
    /// on the login response or on a redirect after it.
    static func signIn(server: String, account: String, password: String) async throws -> FnOSClient {
        // Address parsing is real work and is done here rather than in the view:
        // a typo should say so instead of reaching the TODO's error message.
        let trimmed = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme != nil, url.host != nil else {
            throw Failure.badAddress
        }
        throw Failure.notImplemented
    }
}

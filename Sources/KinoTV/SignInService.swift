import Foundation

/// Turns a typed account and password into a client that already carries a
/// session.
///
/// The handshake itself lives in `Net/Login.swift`, which both apps share: tvOS
/// has no WebKit, so a web-based sign-in is not available here and the native
/// one is the only path. This type exists only to keep address parsing and the
/// view's error text out of the transport.
enum SignInService {

    enum Failure: LocalizedError {
        case badAddress

        var errorDescription: String? {
            switch self {
            case .badAddress:
                return "地址要形如 https://192.168.x.x:5667"
            }
        }
    }

    static func signIn(server: String, account: String, password: String) async throws -> FnOSClient {
        let trimmed = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme != nil, url.host != nil else {
            throw Failure.badAddress
        }
        let session = try await NativeLogin.signIn(
            base: url,
            account: account.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password
        )
        return FnOSClient(base: url, cookie: session.cookie)
    }
}

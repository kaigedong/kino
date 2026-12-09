import Foundation
import CryptoKit

/// fnOS signs every API request with an `authx` header.
///
/// Recovered from the shipped web app and verified against two real responses
/// (`/busapi/base` and the album timeline), so this is not a guess:
///
///     payload = md5(decoded(canonicalQuery))            // GET
///     payload = md5(jsonBody)                           // POST
///     sign    = md5(KEY _ path _ nonce _ timestamp _ payload _ APIKEY)
///     authx   = "nonce=<6 digits>&timestamp=<ms>&sign=<md5>"
///
/// `path` is the request path **without** the query string.
enum Signer {
    /// Supplied by the build, not by this repository: these are the fnOS web
    /// client's own constants. Generate `SignerKey.swift` with
    /// `tools/setup-signer-key.sh`; it is gitignored on purpose.
    private static let key = SignerKey.key

    private static let apiKey = SignerKey.apiKey

    static func authx(path: String, query: [(String, String)] = [], body: Data? = nil, method: String = "GET") -> String {
        let nonce = String(Int.random(in: 100_000..<1_000_000))
        let timestamp = String(Int(Date().timeIntervalSince1970 * 1000))

        let payload: String
        if method.uppercased() == "GET" {
            payload = md5(decoded(canonical(query)))
        } else {
            payload = md5(body.flatMap { String(data: $0, encoding: .utf8) } ?? "")
        }

        let raw = [key, path, nonce, timestamp, payload, apiKey].joined(separator: "_")
        return "nonce=\(nonce)&timestamp=\(timestamp)&sign=\(md5(raw))"
    }

    /// Sorted by key, percent-encoded, spaces as %20 — what `URLSearchParams`
    /// produces in the web app before it is decoded again.
    private static func canonical(_ query: [(String, String)]) -> String {
        query
            .sorted { $0.0 < $1.0 }
            .map { "\(escape($0.0))=\(escape($0.1))" }
            .joined(separator: "&")
    }

    private static func escape(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private static func decoded(_ s: String) -> String {
        s.removingPercentEncoding ?? s
    }

    private static func md5(_ s: String) -> String {
        Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

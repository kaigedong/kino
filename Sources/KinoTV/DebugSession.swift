import Foundation

/// DEBUG SCAFFOLDING. Delete this file together with the login TODO in
/// `SignInService`.
///
/// Until the login endpoint exists, the only way to see a real library on screen
/// is to hand the app a session cookie the fnOS web app has already produced:
///
///     SIMCTL_CHILD_KINO_COOKIE="osrt=…; ost=…" \
///     SIMCTL_CHILD_KINO_BASE="https://192.168.x.x:5667" \
///     xcrun simctl launch --console <device> app.kino.tv
///
/// This is not a login and does not pretend to be one. With no cookie in the
/// environment the app shows the sign-in screen, which is the only honest thing
/// it can do while the endpoint is unknown.
///
/// It is not behind `#if DEBUG` on purpose: the .ipa is built with `-O` and no
/// debug flag, so a conditional would make the one build a person sideloads the
/// one build that cannot reach a server.
enum DebugSession {

    static var injected: FnOSClient? {
        let env = ProcessInfo.processInfo.environment
        guard let cookie = env["KINO_COOKIE"], !cookie.isEmpty else { return nil }
        let base = env["KINO_BASE"] ?? "https://10.147.20.x:5667"
        guard let url = URL(string: base), url.host != nil else { return nil }
        return FnOSClient(base: url, cookie: cookie)
    }
}

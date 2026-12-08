import SwiftUI
import WebKit

/// The connect screen. Identity comes from the same place the web app puts it:
/// the person signs in on the real fnOS login page, and the app reads the
/// session cookie that page leaves behind. Nothing about the account is
/// re-implemented, so 2FA or any future login change keeps working.
struct ConnectView: View {
    @Environment(AppModel.self) private var model

    @State private var baseURL = "https://10.147.20.x:5667"
    @State private var token = ""
    @State private var showingLogin = false
    @State private var loginURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Kino").font(.system(size: 34, weight: .bold))
                    Text("你的飞牛相册，在 Mac 上。")
                        .font(Theme.body).foregroundStyle(.secondary)
                }

                field("服务器地址", text: $baseURL, prompt: "https://192.168.x.x:5667")

                HStack(spacing: 10) {
                    Button {
                        loginURL = URL(string: baseURL.hasSuffix("/") ? baseURL + "login" : baseURL + "/login")
                        showingLogin = true
                    } label: {
                        Label("在网页里登录", systemImage: "person.badge.key")
                    }
                    .controlSize(.large)

                    if !token.isEmpty {
                        Label("已取得登录令牌", systemImage: "checkmark.seal.fill")
                            .font(Theme.meta)
                            .foregroundStyle(.green)
                    }
                }

                Divider().opacity(0.4)

                field("登录令牌", text: $token, prompt: "登录后自动填入，也可以手动粘贴")

                if let err = model.errorText {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(Theme.meta)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 12) {
                    Button {
                        Task { await model.connect(baseText: baseURL, token: token) }
                    } label: {
                        Text(model.isBusy ? "连接中…" : "连接")
                            .frame(minWidth: 92)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(model.isBusy || token.isEmpty)

                    if !model.statusLine.isEmpty {
                        Text(model.statusLine).font(Theme.meta).foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(28)
            .frame(width: 470, alignment: .leading)
            .kinoGlass(Theme.rWindow)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Backdrop())
        .sheet(isPresented: $showingLogin) {
            if let loginURL {
                LoginSheet(url: loginURL, host: URL(string: baseURL)?.host) { found in
                    token = found
                    showingLogin = false
                } onCancel: {
                    showingLogin = false
                }
                .frame(width: 780, height: 620)
            }
        }
    }

    @ViewBuilder
    private func field(_ label: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(Theme.micro).foregroundStyle(.secondary)
            TextField(prompt, text: text)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .padding(.horizontal, 11).padding(.vertical, 9)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
        }
    }
}

/// Hosts the real login page. The only thing this does beyond showing a web
/// page is accept the NAS's self-signed certificate for that one host and
/// watch for the session cookie appearing.
struct LoginSheet: NSViewRepresentable {
    let url: URL
    let host: String?
    let onToken: (String) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: url))
        context.coordinator.start(web: web, host: host)
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let parent: LoginSheet
        private var timer: Timer?
        private weak var web: WKWebView?

        init(_ parent: LoginSheet) { self.parent = parent }

        func start(web: WKWebView, host: String?) {
            self.web = web
            let t = Timer(timeInterval: 0.7, repeats: true) { [weak self] _ in
                self?.check()
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }

        private func check() {
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self else { return }
                if let hit = cookies.first(where: { $0.name == "Trim-MC-token" && !$0.value.isEmpty }) {
                    self.timer?.invalidate()
                    let value = hit.value
                    DispatchQueue.main.async { self.parent.onToken(value) }
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust,
                  challenge.protectionSpace.host == parent.host
            else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }

        deinit { timer?.invalidate() }
    }
}


/// A quiet field for the glass to refract. Without something behind it, a glass
/// panel is just a white box; the material only reads when there is light and
/// hue underneath.
struct Backdrop: View {
    var body: some View {
        ZStack {
            Color.black
            RadialGradient(
                colors: [Color(red: 0.24, green: 0.30, blue: 0.45).opacity(0.85), .clear],
                center: UnitPoint(x: 0.22, y: 0.18), startRadius: 20, endRadius: 720
            )
            RadialGradient(
                colors: [Color(red: 0.42, green: 0.26, blue: 0.30).opacity(0.75), .clear],
                center: UnitPoint(x: 0.86, y: 0.88), startRadius: 20, endRadius: 660
            )
            RadialGradient(
                colors: [Color(red: 0.20, green: 0.34, blue: 0.32).opacity(0.55), .clear],
                center: UnitPoint(x: 0.72, y: 0.10), startRadius: 10, endRadius: 460
            )
        }
        .ignoresSafeArea()
    }
}

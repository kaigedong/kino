import SwiftUI

/// Sign in to a NAS. Address, account, password, and nothing else.
///
/// The address is split into host and port because that is how a person thinks
/// about a box on their LAN. The port keeps a default; the host does not,
/// because a wrong host silently pointing at something else is worse than an
/// empty field.
struct ConnectView: View {
    @Environment(AppModel.self) private var model

    @State private var host = ""
    @State private var port = "5667"
    @State private var account = ""
    @State private var password = ""
    @State private var signingIn = false

    private var base: URL? {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = port.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, let n = Int(p), (1...65535).contains(n) else { return nil }
        return URL(string: "https://\(h):\(p)")
    }

    private var canSubmit: Bool {
        base != nil
            && !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
            && !signingIn
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Kino").font(.system(size: 34, weight: .bold))
                    Text("你的飞牛相册，在 Mac 上。")
                        .font(Theme.body).foregroundStyle(.secondary)
                }

                HStack(alignment: .bottom, spacing: 10) {
                    field("地址", text: $host, prompt: "192.168.x.x")
                        .frame(maxWidth: .infinity)
                    field("端口", text: $port, prompt: "5667")
                        .frame(width: 92)
                }

                field("账号", text: $account, prompt: "飞牛账号")
                secureField("密码", text: $password, prompt: "飞牛密码")

                if let err = model.errorText {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(Theme.meta)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 12) {
                    Button {
                        submit()
                    } label: {
                        Text(signingIn ? "登录中…" : "登录")
                            .frame(minWidth: 92)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(!canSubmit)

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
        .task {
            #if DEBUG
            // Verification aid for end-to-end runs: an existing session can be
            // injected instead of typing credentials. Debug builds only.
            let env = ProcessInfo.processInfo.environment
            if let cookie = env["KINO_COOKIE"], !cookie.isEmpty, let h = env["KINO_HOST"], !h.isEmpty {
                host = h
                port = env["KINO_PORT"] ?? "5667"
                await model.connect(baseText: "https://\(h):\(port)", cookie: cookie)
            }
            #endif
        }
    }

    private func submit() {
        guard let base else { return }
        signingIn = true
        Task {
            defer { signingIn = false }
            do {
                let session = try await NativeLogin.signIn(
                    base: base,
                    account: account.trimmingCharacters(in: .whitespacesAndNewlines),
                    password: password
                )
                // The password has done its job; dropping it here keeps it out of
                // any later state snapshot.
                password = ""
                await model.connect(baseText: base.absoluteString, cookie: session.cookie)
            } catch {
                model.errorText = (error as? LocalizedError)?.errorDescription
                    ?? String(describing: error)
            }
        }
    }

    @ViewBuilder
    private func secureField(_ label: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(Theme.micro).foregroundStyle(.secondary)
            SecureField(prompt, text: text)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .padding(.horizontal, 11).padding(.vertical, 9)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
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

import SwiftUI

/// The sign-in screen.
///
/// Host, port, account, password. The host has no default on purpose: a wrong
/// one silently pointing at another box is worse than an empty field. The port
/// does, because the alternative is asking a person with a remote to type 5667
/// every time.
struct SignInView: View {
    @Environment(TimelineStore.self) private var store

    @State private var host = ""
    @State private var port = "5667"
    @State private var account = ""
    @State private var password = ""
    @State private var errorText: String?
    @State private var busy = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Kino").font(TVTheme.display)
                    Text("你的飞牛相册，在电视上。").font(TVTheme.body).foregroundStyle(.secondary)
                }

                HStack(alignment: .bottom, spacing: 16) {
                    field("地址", text: $host, prompt: "192.168.x.x")
                    field("端口", text: $port, prompt: "5667").frame(width: 160)
                }
                field("账号", text: $account, prompt: "fnOS 账号")
                field("密码", text: $password, prompt: "密码", secure: true)

                if let errorText {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .font(TVTheme.meta)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    Task { await submit() }
                } label: {
                    Text(busy ? "登录中…" : "登录").frame(minWidth: 120)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(busy || !canSubmit)
            }
            .padding(48)
            .frame(width: 720, alignment: .leading)
            .kinoGlass(TVTheme.rWindow)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The address and account are not secrets and nobody should type them
        // with a remote twice, so they come back from the saved record even when
        // the automatic sign-in could not use it.
        .task { prefill() }
    }

    private func prefill() {
        guard host.isEmpty, let saved = SessionVault.load(),
              let url = URL(string: saved.base) else { return }
        host = url.host ?? ""
        if let savedPort = url.port { port = String(savedPort) }
        account = saved.account
    }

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
            && !busy
    }

    private func submit() async {
        busy = true
        errorText = nil
        defer { busy = false }
        guard let base else {
            errorText = "地址或端口不对"
            return
        }
        do {
            let client = try await SignInService.signIn(
                server: base.absoluteString, account: account, password: password)
            // Kept before the password is dropped: a later build installed over
            // this one has no container of its own to remember anything in, and
            // the keychain is what it does have.
            SessionVault.save(.init(base: base.absoluteString,
                                    account: account.trimmingCharacters(in: .whitespacesAndNewlines),
                                    password: password))
            // The password has done its job; dropping it keeps it out of later
            // state.
            password = ""
            await store.adopt(client)
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    @ViewBuilder
    private func field(_ label: String, text: Binding<String>, prompt: String, secure: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(TVTheme.meta).foregroundStyle(.secondary)
            Group {
                if secure {
                    SecureField(prompt, text: text)
                } else {
                    TextField(prompt, text: text)
                }
            }
            .textFieldStyle(.plain)
            .font(TVTheme.body)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
        }
    }
}

import SwiftUI

/// The sign-in screen.
///
/// Three fields and a button. The button really calls `SignInService`, which
/// really throws until the fnOS login endpoint is known — nothing here reports a
/// success that did not happen.
struct SignInView: View {
    @Environment(TimelineStore.self) private var store

    @State private var server = "https://192.168.x.x:5667"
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

                field("服务器地址", text: $server, prompt: "https://192.168.x.x:5667")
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
                .disabled(busy)
            }
            .padding(48)
            .frame(width: 720, alignment: .leading)
            .kinoGlass(TVTheme.rWindow)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func submit() async {
        busy = true
        errorText = nil
        defer { busy = false }
        do {
            let client = try await SignInService.signIn(server: server, account: account, password: password)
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

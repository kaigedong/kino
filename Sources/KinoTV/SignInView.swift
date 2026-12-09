import SwiftUI

/// The sign-in screen.
///
/// Host, port, account, password. The host has no default on purpose: a wrong
/// one silently pointing at another box is worse than an empty field. The port
/// does, because the alternative is asking a person with a remote to type 5667
/// every time.
///
/// It serves two occasions and only one of them is being signed out. 设置 →
/// 账户 → 切换账号 / 服务器 draws it over a library that is still signed in, with
/// `onClose` set: there 取消 costs nothing, and a sign-in replaces the session
/// without disturbing the tabs.
struct SignInView: View {
    @Environment(TimelineStore.self) private var store

    /// Set when this screen covers a live library — 设置 → 账户 → 切换账号 / 服务器.
    ///
    /// Then 取消 is drawn beside 登录, Menu closes the screen, and a successful
    /// sign-in hands the new client to the store without taking the tab bar down.
    /// With no closure this is the screen a signed-out app opens on: the only
    /// thing in the window, and the only way out is a sign-in that works.
    var onClose: (() -> Void)?

    @State private var host = ""
    @State private var port = "5667"
    @State private var account = ""
    @State private var password = ""
    @State private var errorText: String?
    @State private var busy = false

    /// Which control holds the highlight. Named rather than left to the focus
    /// engine because a form with nothing focused swallows the first Menu press
    /// (it lands on a field instead of closing the screen), and because 切换账号
    /// should open on the one field it knows is still empty.
    private enum Field: Hashable {
        case host, port, account, password, submit, cancel
    }

    @FocusState private var focus: Field?

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Kino").font(TVTheme.display)
                    Text("你的飞牛相册，在电视上。").font(TVTheme.body).foregroundStyle(.secondary)
                }

                HStack(alignment: .bottom, spacing: 16) {
                    field("地址", text: $host, prompt: "192.168.x.x", at: .host)
                        .frame(maxWidth: .infinity)
                    // Wide enough for four digits: the box used to render `56…`,
                    // and a port a person cannot read is a port they retype.
                    field("端口", text: $port, prompt: "5667", at: .port).frame(width: 180)
                }
                field("账号", text: $account, prompt: "fnOS 账号", at: .account)
                field("密码", text: $password, prompt: "密码", at: .password, secure: true)

                if let errorText {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .font(TVTheme.meta)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 20) {
                    Button {
                        Task { await submit() }
                    } label: {
                        Text(busy ? "登录中…" : "登录").frame(minWidth: 120)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(busy || !canSubmit)
                    .focused($focus, equals: .submit)

                    if let onClose {
                        // The way out that loses nothing: the session this screen
                        // covers is untouched until a sign-in succeeds.
                        Button(action: onClose) {
                            // Sized like 确认层's two buttons: `.card` draws its
                            // plate around the label, and bare text does not read
                            // as something a remote can land on.
                            Text("取消")
                                .font(TVTheme.body.weight(.semibold))
                                .frame(width: 150, height: 64)
                        }
                        .buttonStyle(.card)
                        .disabled(busy)
                        .focused($focus, equals: .cancel)
                    }
                }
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
        .task {
            prefill()
            #if DEBUG
            seedForm()
            #endif
        }
        .onAppear {
            // 切换账号 opens on the password: the address and the account came
            // from the running session, and the password is the one thing this
            // form cannot fill in. Asked for in the pass after the screen exists,
            // the same race (and the same fix) as the viewer's bar.
            guard onClose != nil else { return }
            DispatchQueue.main.async { focus = .password }
        }
        // Menu is the other 取消. On the signed-out screen there is nothing to
        // close, so the closure is nil and the press keeps doing what it did.
        .onExitCommand { onClose?() }
    }

    private func prefill() {
        guard host.isEmpty else { return }
        if let saved = SessionVault.load(), let url = URL(string: saved.base) {
            host = url.host ?? ""
            if let savedPort = url.port { port = String(savedPort) }
            account = saved.account
            return
        }
        // A session handed over from the environment (a simulator run) left no
        // record in the vault, but its client still knows the address, and
        // 切换账号 then arrives with one field fewer to type.
        if let base = store.client?.base {
            host = base.host ?? ""
            if let livePort = base.port { port = String(livePort) }
        }
    }

    #if DEBUG
    /// Verification aid, simulator build only: `KINO_SWITCH_FORM="<host>|<port>|<account>|<password>"`
    /// fills the form the way a person with a keyboard would. The automation
    /// runner cannot type into a tvOS text field — the on-screen keyboard is a
    /// focus grid, and there is no key event to send — so a scripted run that has
    /// to reach 登录 from a wrong address or a wrong port seeds it here. Same
    /// shape as the record `SessionVault` keeps, and the same kind of hook as
    /// `KINO_SAVE`.
    private func seedForm() {
        guard let raw = ProcessInfo.processInfo.environment["KINO_SWITCH_FORM"] else { return }
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4 else { return }
        host = parts[0]
        port = parts[1]
        account = parts[2]
        password = parts[3]
    }
    #endif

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
            // Switching keeps the screen it came from: the library behind this
            // one is re-read in place rather than replaced by a spinner.
            await store.adopt(client, keepingScreen: onClose != nil)
            onClose?()
        } catch {
            // The same shape `TimelineStore` uses: a login that cannot reach the
            // server arrives as a bare `URLError`, and `String(describing:)` on
            // one is a paragraph of NSError keys — unreadable on a television,
            // and this screen exists to say what went wrong in one line.
            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    @ViewBuilder
    private func field(_ label: String, text: Binding<String>, prompt: String,
                       at: Field, secure: Bool = false) -> some View {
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
            .focused($focus, equals: at)
            .font(TVTheme.body)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
        }
    }
}

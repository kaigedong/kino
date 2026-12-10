import SwiftUI

/// What is on screen: the sign-in screen, the tabbed library, or one photograph
/// over all of it. One window, one decision at a time.
struct RootView: View {
    @Environment(TimelineStore.self) private var store

    /// The viewer is handed the photographs it steps through; walking past the
    /// end is the opened screen's business, not this one's.
    @State private var viewer: ViewerRequest?
    @State private var relay = FocusRelay()
    /// Which photograph is behind everything. Written by the grids' highlights,
    /// read by `AmbientBackdrop`, owned here because the backdrop has to outlive
    /// every screen that could tell it something.
    @State private var ambience = FocusAmbience()
    /// Set by 设置 → 账户 → 退出登录. The library is taken off screen and the
    /// sign-in screen drawn in its place; see `signOut`.
    @State private var signingOut = false
    /// Set by 设置 → 账户 → 切换账号 / 服务器. The sign-in screen is drawn over the
    /// library instead of in place of it, so 取消 leaves the session it covers
    /// exactly as it was: closing the flag is the whole of "cancel".
    @State private var switchingAccount = false

    var body: some View {
        ZStack {
            // The canvas is the focused photograph, washed out. Everything the
            // tabs draw sits on top of it and lets it show through, and a
            // screen that has not focused a picture yet gets the gradient rather
            // than a black frame.
            AmbientBackdrop()

            // Nothing behind the viewer may answer a press. While a photograph
            // is open the library is covered, so a highlight that wandered
            // there would be invisible focus: presses would open a different
            // photograph underneath the one on screen. The same goes for the
            // sign-in screen a switch draws: a highlight left on the tab bar
            // would take the presses meant for the form.
            content
                .disabled(viewer != nil || switchingAccount)
                .environment(relay)

            // Bound to a new name on purpose: shadowing the `viewer` property
            // here makes the 6.4 type checker abort while naming the closure
            // argument, and the view never compiles.
            if let request = viewer, let client = store.client {
                ViewerScreen(
                    photos: request.photos,
                    startIndex: request.index,
                    label: request.label,
                    client: client,
                    // Where the run started. The viewer keeps its own copy and
                    // moves it as it walks, so this is only the first value.
                    origin: request.origin,
                    extend: request.extend,
                    // 回收站 opened this one: the viewer's actions become 还原 and
                    // 彻底删除, and both take the photograph out of the bin the
                    // grid behind is showing.
                    trash: request.trash,
                    onClose: { origin, position, _ in
                        // Back to the tile the person is actually on, in the grid
                        // they are actually in: stepping over midnight moves the
                        // run into another day, and a highlight sent to the day
                        // it was opened from lands on that day's last tile and
                        // drags the screen back there. A viewer that never
                        // reported a grid — one opened on a flat run — still
                        // closes onto the one that opened it.
                        let group = origin.isEmpty ? request.origin : origin
                        relay.focus(.cell(group: group, index: max(0, position)))
                        viewer = nil
                    }
                )
                .zIndex(10)
            }

            if switchingAccount {
                ZStack {
                    // Washes the library out and eats the presses that land
                    // beside the form.
                    Color.black.opacity(0.6)
                        .ignoresSafeArea()
                    SignInView(onClose: { switchingAccount = false })
                }
                .zIndex(20)
            }
        }
        // One instance for the window: a grid writes it, a viewer falling back to
        // it and the backdrop under both read it, and it must not be rebuilt
        // whenever a screen is.
        .environment(ambience)
        .onChange(of: store.phase) { _, phase in
            // Signing in again is what takes the sign-in screen away: `SignInView`
            // hands the new client to the store, and the store leaves `.ready` on
            // the way in. A failure lands on `.failed`, which is a screen with a
            // 重试 button — better than sitting on a sign-in form that has already
            // worked.
            if phase != .ready { signingOut = false }
            // The backdrop needs a session to fetch its renditions with, and the
            // store is what holds one. Signing out takes it away; signing in
            // again hands over a new one.
            ambience.client = store.client
        }
        .onChange(of: store.generation) { _, _ in
            // 切换账号 replaces the client under a library that is already on
            // screen, so the phase stays `.ready` and the hook above never runs:
            // without this the backdrop would keep fetching its renditions with
            // the session that just left.
            ambience.client = store.client
        }
        .task {
            #if DEBUG
            // Verification aid for the saved sign-in: writing a record from the
            // environment is how a machine without the password can prove the
            // keychain round trip, and that it survives the app being replaced.
            if let raw = ProcessInfo.processInfo.environment["KINO_SAVE"] {
                let parts = raw.split(separator: "|").map(String.init)
                if parts.count == 3 {
                    SessionVault.save(.init(base: parts[0], account: parts[1], password: parts[2]))
                }
            }
            #endif
            await store.start()
            ambience.client = store.client
            #if DEBUG
            // The same verification aid `AppModel` has on the Mac: open the
            // newest day's first photograph so the viewer can be looked at
            // without a remote. Debug builds only.
            if ProcessInfo.processInfo.environment["KINO_VIDEO"] == "1" {
                // Verification aid: land on a video directly, so the transport
                // bar can be looked at without stepping through photographs.
                for day in store.months.prefix(2).flatMap(\.days).prefix(12) {
                    let photos = await store.photos(for: day)
                    if let position = photos.firstIndex(where: { $0.isVideo }) {
                        viewer = ViewerRequest(photos: photos, index: position,
                                               label: day.title,
                                               origin: TimelineScreen.group(for: day))
                        break
                    }
                }
            } else if ProcessInfo.processInfo.environment["KINO_OPEN"] == "1",
               let photo = await store.newestPhoto() {
                viewer = ViewerRequest(photos: [photo], index: 0, label: nil)
            } else if let raw = ProcessInfo.processInfo.environment["KINO_OPEN"],
                      let n = Int(raw), n > 1,
                      let day = await store.newestDay() {
                let photos = await store.photos(for: day)
                let walker = DayWalker(day: day, store: store)
                viewer = ViewerRequest(photos: photos, index: 0, label: day.title,
                                       origin: TimelineScreen.group(for: day),
                                       extend: { direction in await walker.step(direction) })
            }
            #endif
        }
    }

    private func open(_ request: ViewerRequest) {
        viewer = request
    }

    @ViewBuilder
    private var content: some View {
        if signingOut {
            SignInView()
        } else {
            switch store.phase {
            case .signedOut:
                SignInView()

            case .loading:
                VStack(spacing: 16) {
                    ProgressView()
                    Text("正在读取时间轴…").font(TVTheme.body).foregroundStyle(.secondary)
                }

            case .ready:
                if let client = store.client {
                    LibraryTabs(
                        client: client,
                        months: store.months,
                        dayCount: store.dayCount,
                        viewerOpen: viewer != nil,
                        onOpen: { open($0) },
                        onSignOut: signOut,
                        switchingAccount: switchingAccount,
                        onSwitchAccount: { switchingAccount = true }
                    )
                }

            case let .failed(message):
                FailureView(message: message) { Task { await store.reload() } }
            }
        }
    }

    /// 设置 → 账户 → 退出登录.
    ///
    /// The vault is cleared, so the next launch has nothing to sign in with and
    /// opens on the sign-in screen — which is the same state `.signedOut` names.
    /// The in-memory session goes with the library: `RootView` stops drawing
    /// `LibraryTabs`, and the store's client, month list and day cache are only
    /// reachable from there.
    ///
    /// `TimelineStore.phase` itself cannot be reset from here — its setter is
    /// private to that type — and that file is being edited on another branch this
    /// round, so the screen is decided by this flag instead. `SignInView` calls
    /// `store.adopt`, which rebuilds client, months and cache for whoever signs in
    /// next, so nothing stale survives into the next session.
    private func signOut() {
        // The cookie outlives the vault entry: it sits in shared storage, so
        // signing out has to revoke it rather than leave it on disk.
        if let base = SessionVault.load().flatMap({ URL(string: $0.base) }) {
            NativeLogin.purgeSessionCookies(for: base)
        }
        SessionVault.clear()
        viewer = nil
        signingOut = true
    }
}

private struct FailureView: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.tertiary)
            Text("读取失败").font(TVTheme.title)
            Text(message)
                .font(TVTheme.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 820)
            Button("重试", action: onRetry)
                .buttonStyle(.glassProminent)
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

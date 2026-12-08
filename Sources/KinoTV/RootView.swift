import SwiftUI

/// What is on screen: the sign-in screen, the tabbed library, or one photograph
/// over all of it. One window, one decision at a time.
struct RootView: View {
    @Environment(TimelineStore.self) private var store

    /// The viewer is handed the photographs it steps through; walking past the
    /// end is the opened screen's business, not this one's.
    @State private var viewer: ViewerRequest?
    @State private var relay = FocusRelay()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Nothing behind the viewer may answer a press. While a photograph
            // is open the library is covered, so a highlight that wandered
            // there would be invisible focus: presses would open a different
            // photograph underneath the one on screen.
            content
                .disabled(viewer != nil)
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
                    extend: request.extend,
                    onClose: { position, _ in
                        // Back to the tile the person opened, in the grid they
                        // opened it from. The group matters: the timeline has a
                        // grid per day and a growth album has one per day too,
                        // and on a delete the position is the tile that took the
                        // deleted photograph's place.
                        relay.focus(.cell(group: request.origin,
                                          index: max(0, position)))
                        viewer = nil
                    }
                )
                .zIndex(10)
            }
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
                    onOpen: { open($0) }
                )
            }

        case let .failed(message):
            FailureView(message: message) { Task { await store.reload() } }
        }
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

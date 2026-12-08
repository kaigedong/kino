import SwiftUI

/// What is on screen: the sign-in screen, the tabbed library, or one photograph
/// over all of it. One window, one decision at a time.
struct RootView: View {
    @Environment(TimelineStore.self) private var store

    /// The viewer is handed the photographs it steps through plus, for a
    /// timeline run, the day they came from so it can walk into the next one.
    @State private var viewer: ViewerRequest?
    @State private var viewerDay: DayGroup?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Nothing behind the viewer may answer a press. While a photograph
            // is open the library is covered, so a highlight that wandered
            // there would be invisible focus: presses would open a different
            // photograph underneath the one on screen.
            content
                .disabled(viewer != nil)

            // Bound to a new name on purpose: shadowing the `viewer` property
            // here makes the 6.4 type checker abort while naming the closure
            // argument, and the view never compiles.
            if let request = viewer, let client = store.client {
                ViewerScreen(
                    photos: request.photos,
                    startIndex: request.index,
                    label: request.label,
                    client: client,
                    extend: { direction in
                        // Only a timeline run has days to walk into; an album or
                        // a search result ends where it ends.
                        guard let day = viewerDay,
                              let next = store.day(offsetBy: direction, from: day)
                        else { return nil }
                        let photos = await store.photos(for: next)
                        guard !photos.isEmpty else { return nil }
                        viewerDay = next
                        return (photos, direction > 0 ? 0 : photos.count - 1, next.title)
                    },
                    onClose: { viewer = nil; viewerDay = nil }
                )
                .zIndex(10)
            }
        }
        .task {
            await store.start()
            #if DEBUG
            // The same verification aid `AppModel` has on the Mac: open the
            // newest day's first photograph so the viewer can be looked at
            // without a remote. Debug builds only.
            if ProcessInfo.processInfo.environment["KINO_OPEN"] == "1",
               let photo = await store.newestPhoto() {
                viewer = ViewerRequest(photos: [photo], index: 0, label: nil, day: nil)
            } else if let raw = ProcessInfo.processInfo.environment["KINO_OPEN"],
                      let n = Int(raw), n > 1,
                      let day = await store.newestDay() {
                let photos = await store.photos(for: day)
                viewerDay = day
                viewer = ViewerRequest(photos: photos, index: 0, label: day.title, day: day)
            }
            #endif
        }
    }

    private func open(_ request: ViewerRequest) {
        viewerDay = request.day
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

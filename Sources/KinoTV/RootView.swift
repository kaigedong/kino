import SwiftUI

/// What is on screen: the sign-in screen, the timeline, or one photograph over
/// it. One window, one decision at a time.
struct RootView: View {
    @Environment(TimelineStore.self) private var store

    /// The viewer steps through a whole day, so it is handed the day rather than
    /// one photograph. Keeping the list here also means closing and reopening
    /// does not refetch it.
    @State private var viewingDay: [Photo] = []
    @State private var viewingIndex: Int?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            // Nothing behind the viewer may answer a press. While a photograph
            // is open the timeline is covered, so a highlight that wandered
            // there would be invisible focus: presses would open a different
            // day's photograph underneath the one on screen, and the delete
            // question would still be up when they did.
            content
                .disabled(viewingIndex != nil)

            if let viewingIndex, !viewingDay.isEmpty, let client = store.client {
                ViewerScreen(
                    photos: viewingDay,
                    startIndex: viewingIndex,
                    client: client
                ) { self.viewingIndex = nil }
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
                viewingDay = [photo]
                viewingIndex = 0
            } else if let raw = ProcessInfo.processInfo.environment["KINO_OPEN"],
                      let n = Int(raw), n > 1,
                      let day = await store.newestDayPhotos() {
                viewingDay = day
                viewingIndex = 0
            }
            #endif
        }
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
                TimelineScreen(
                    months: store.months,
                    client: client,
                    serverLabel: store.serverLabel,
                    dayCount: store.dayCount,
                    onOpen: { photos, position in
                        viewingDay = photos
                        viewingIndex = position
                    }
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
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
            Text("读取失败").font(TVTheme.title)
            Text(message)
                .font(TVTheme.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 760)
            Button("重试", action: onRetry)
                .buttonStyle(.glassProminent)
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

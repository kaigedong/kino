import SwiftUI

/// What is on screen: the sign-in screen, the timeline, or one photograph over
/// it. One window, one decision at a time.
struct RootView: View {
    @Environment(TimelineStore.self) private var store

    @State private var viewing: Photo?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content

            if let viewing, let client = store.client {
                ViewerScreen(photo: viewing, client: client) { self.viewing = nil }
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
                viewing = photo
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
                    onOpen: { viewing = $0 }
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

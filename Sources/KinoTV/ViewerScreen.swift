import SwiftUI

/// One photograph, full screen.
///
/// The whole image is fetched at its original size rather than reusing the
/// thumbnail: the point of tapping is to look closely. Back and the Menu button
/// both return to the timeline.
struct ViewerScreen: View {
    let photo: Photo
    let client: FnOSClient
    let onClose: () -> Void

    @FocusState private var backFocused: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            RemoteImage(path: photo.originalPath(client), client: client, contentMode: .fit, holdsPlaceholder: false)
                .ignoresSafeArea()
                .padding(24)

            VStack {
                HStack(alignment: .top) {
                    Button(action: onClose) {
                        Label("返回", systemImage: "chevron.left")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .focused($backFocused)

                    Spacer(minLength: 0)
                }

                Spacer(minLength: 0)

                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(photo.fileName ?? "—").font(TVTheme.body.weight(.medium))
                        if let date = photo.capturedAt {
                            Text(date.formatted(date: .abbreviated, time: .shortened))
                                .font(TVTheme.meta)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .kinoGlass(TVTheme.rCard)
            }
            .padding(40)
        }
        // The Menu button is the only way back on a remote, and it is what
        // `onExitCommand` receives.
        .onExitCommand(perform: onClose)
        .defaultFocus($backFocused, true)
    }
}

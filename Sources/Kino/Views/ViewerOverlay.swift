import SwiftUI

/// The full-screen viewer. It carries only what a person needs while looking at
/// one photograph: which one this is, when it was taken, and the way out.
struct ViewerOverlay: View {
    let photos: [Photo]
    let index: Int
    let client: FnOSClient
    let onStep: (Int) -> Void
    let onClose: () -> Void

    @State private var chrome = true

    private var photo: Photo { photos[min(index, photos.count - 1)] }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
                .onTapGesture { withAnimation(Theme.spring) { chrome.toggle() } }

            Thumbnail(path: photo.originalPath(client), client: client, contentMode: .fit)
                .ignoresSafeArea()
                .padding(40)

            VStack {
                HStack {
                    Button(action: onClose) {
                        Label("返回", systemImage: "chevron.left")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .keyboardShortcut(.escape, modifiers: [])

                    Spacer()

                    if chrome {
                        HStack(spacing: 12) {
                            Text("\(index + 1) / \(photos.count)")
                                .font(Theme.meta).foregroundStyle(.secondary)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                        }
                        .kinoGlassCapsule()
                    }
                }
                .padding(18)

                Spacer()

                if chrome {
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(photo.fileName ?? "—").font(Theme.body.weight(.medium))
                            HStack(spacing: 6) {
                                if let date = photo.capturedAt {
                                    Text(date.formatted(date: .abbreviated, time: .shortened))
                                }
                                if let w = photo.width, let h = photo.height {
                                    Text("· \(w)×\(h)")
                                }
                                if let size = photo.fileSize {
                                    Text("· " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                }
                            }
                            .font(Theme.micro).foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            navButton("chevron.left") { onStep(-1) }
                                .disabled(index == 0)
                                .keyboardShortcut(.leftArrow, modifiers: [])
                            navButton("chevron.right") { onStep(1) }
                                .disabled(index >= photos.count - 1)
                                .keyboardShortcut(.rightArrow, modifiers: [])
                        }
                    }
                    .padding(14)
                    .kinoGlass(Theme.rCard)
                    .padding(18)
                }
            }
            .opacity(chrome ? 1 : 0)
            .animation(Theme.spring, value: chrome)
        }
        .transition(.opacity)
    }

    private func navButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 30, height: 26)
        }
        .buttonStyle(.glass)
    }
}

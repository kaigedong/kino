import AVFoundation
import SwiftUI

/// The full-screen viewer. It carries only what a person needs while looking at
/// one photograph: which one this is, when it was taken, and the way out.
struct ViewerOverlay: View {
    let photos: [Photo]
    let index: Int
    let client: FnOSClient
    let context: AppModel.ViewerContext
    let onStep: (Int) -> Void
    let onClose: () -> Void
    let onFavorite: (Photo) -> Void
    let onTrash: (Photo) -> Void
    let onRestore: (Photo) -> Void
    let onDeleteForever: (Photo) -> Void

    @State private var chrome = true

    /// Deleting asks first. A photograph put in the trash can be brought back,
    /// so the question is a guard against a slipped click rather than a
    /// warning; the permanent delete asks because there is no way back.
    @State private var pendingDelete: PendingDelete?

    private enum PendingDelete: Identifiable {
        case trash, forever
        var id: Int { self == .trash ? 0 : 1 }
    }

    /// A Live Photo's motion clip plays once when it comes into view and then
    /// gives way to the still. The proxy has to outlive the body, so both it and
    /// the player are held here rather than built inline.
    @State private var motionProxy: StreamProxy?
    @State private var motionPlayer: AVPlayer?
    @State private var showingMotion = false

    private var photo: Photo { photos[min(index, photos.count - 1)] }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
                .onTapGesture { withAnimation(Theme.spring) { chrome.toggle() } }

            if let motionPlayer, showingMotion {
                MotionSurface(player: motionPlayer)
                    .ignoresSafeArea()
                    .padding(40)
                    .transition(.opacity)
            } else {
                Thumbnail(path: photo.originalPath(client), client: client, contentMode: .fit)
                    .ignoresSafeArea()
                    .padding(40)
            }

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
                            if context == .library {
                                // The heart shows the state the server holds, not
                                // a local toggle, so a failed write is visible.
                                navButton(photo.isFavorite ? "heart.fill" : "heart") {
                                    onFavorite(photo)
                                }
                                .help(photo.isFavorite ? "取消收藏" : "收藏")
                                navButton("trash") { pendingDelete = .trash }
                                    .help("移到回收站")
                            } else {
                                navButton("arrow.uturn.backward") { onRestore(photo) }
                                    .help("恢复")
                                navButton("trash.slash") { pendingDelete = .forever }
                                    .help("彻底删除")
                            }
                            Divider().frame(height: 16).opacity(0.4)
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
        .task(id: photo.id) { await playMotionIfLive() }
        .onDisappear { stopMotion() }
        .confirmationDialog(
            pendingDelete == .forever ? "彻底删除这张照片？" : "删除这张照片？",
            isPresented: Binding(get: { pendingDelete != nil },
                                 set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { which in
            if which == .forever {
                Button("彻底删除", role: .destructive) {
                    pendingDelete = nil
                    onDeleteForever(photo)
                }
            } else {
                Button("移到回收站", role: .destructive) {
                    pendingDelete = nil
                    onTrash(photo)
                }
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: { which in
            Text(which == .forever ? "不会进回收站，无法恢复。" : "会移到回收站，之后可以在那里恢复。")
        }
    }

    /// The server exposes a Live Photo's motion at the same stream path a video
    /// uses, and only for stills that actually have one, so no extra probe is
    /// needed to know whether to try.
    private func playMotionIfLive() async {
        stopMotion()
        guard photo.isLivePhoto else { return }

        let proxy = motionProxy ?? StreamProxy(client: client)
        guard proxy.start(), let url = proxy.url(for: photo.videoPath(client)) else { return }
        motionProxy = proxy

        let player = AVPlayer(url: url)
        motionPlayer = player
        withAnimation(.easeOut(duration: 0.18)) { showingMotion = true }
        player.play()

        for await _ in NotificationCenter.default.notifications(
            named: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem) {
            break
        }
        withAnimation(.easeOut(duration: 0.3)) { showingMotion = false }
    }

    private func stopMotion() {
        motionPlayer?.pause()
        motionPlayer = nil
        showingMotion = false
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

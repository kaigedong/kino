import AVKit
import SwiftUI

/// One photograph, full screen, with no chrome until it is asked for.
///
/// The remote model, which is the whole design:
///
///     ← →   step through the day          (while the bar is hidden)
///     ↓     reveal the bar, focus enters it
///     ↑     leave the bar, focus returns to the photo
///     click replay motion / pause video, or press the focused bar button
///     back  close the bar if open, otherwise leave the viewer
///
/// List-first was rejected because leaving the bar on screen makes a 65-inch
/// display into a form. The bar is a layer, and while it is open left and right
/// belong to the layer, not to the photographs — that is the only ambiguity in
/// this model, so the photo dims when focus leaves it.
struct ViewerScreen: View {
    let photos: [Photo]
    let startIndex: Int
    let client: FnOSClient
    let onClose: () -> Void

    @Environment(TimelineStore.self) private var store

    @State private var index: Int
    @State private var barOpen = false
    @State private var hintVisible = true
    @FocusState private var photoFocused: Bool
    @FocusState private var barFocus: BarAction?

    @State private var proxy: StreamProxy?
    @State private var player: AVPlayer?
    @State private var playingVideoPart = false

    init(photos: [Photo], startIndex: Int, client: FnOSClient, onClose: @escaping () -> Void) {
        self.photos = photos
        self.startIndex = max(0, min(startIndex, max(0, photos.count - 1)))
        self.client = client
        self.onClose = onClose
        _index = State(initialValue: self.startIndex)
    }

    private var photo: Photo? {
        photos.indices.contains(index) ? photos[index] : nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            surface
                .ignoresSafeArea()
                .padding(28)
                // Dimming the photograph is the signal that focus has moved into
                // the bar. Without it, left and right silently changing meaning
                // reads as the remote having stopped working.
                .opacity(barOpen ? 0.55 : 1)
                .animation(.easeOut(duration: 0.22), value: barOpen)

            if let photo {
                VStack {
                    Spacer(minLength: 0)
                    HStack {
                        Spacer(minLength: 0)
                        Text("\(index + 1) / \(photos.count)")
                            .font(TVTheme.meta)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(.black.opacity(0.35), in: .capsule)
                            .opacity(hintVisible && !barOpen ? 1 : 0)
                            .animation(.easeOut(duration: 0.5), value: hintVisible)
                    }
                    .padding(32)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .id(photo.id)
            }

            if barOpen, let photo {
                VStack {
                    Spacer(minLength: 0)
                    infoBar(photo)
                        .padding(.horizontal, 44)
                        .padding(.bottom, 44)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
        }
        .focusable()
        .focused($photoFocused)
        .onMoveCommand { direction in
            guard !barOpen else { return }
            switch direction {
            case .left: step(-1)
            case .right: step(1)
            case .down: openBar()
            default: break
            }
        }
        .onExitCommand {
            if barOpen { closeBar() } else { close() }
        }
        .onPlayPauseCommand { primaryAction() }
        .onAppear {
            photoFocused = true
            scheduleHintFade()
            startPlaybackIfNeeded()
            #if DEBUG
            // Verification aid: reveal the bar without a remote, so the layer
            // can be inspected on a machine with no simulator GUI. Debug only.
            if ProcessInfo.processInfo.environment["KINO_BAR"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { openBar() }
            }
            #endif
        }
        .onDisappear { stopPlayback() }
    }

    // MARK: - The image surface

    @ViewBuilder
    private var surface: some View {
        if let player, playingVideoPart {
            // A video's own player, without Apple's transport bar: our bar is the
            // only chrome, which is the point of the design.
            VideoSurface(player: player)
        } else if let photo {
            RemoteImage(path: photo.originalPath(client), client: client,
                        contentMode: .fit, holdsPlaceholder: false)
        }
    }

    // MARK: - The bar

    private enum BarAction: Hashable, CaseIterable {
        case favorite, replay, delete
    }

    @ViewBuilder
    private func infoBar(_ photo: Photo) -> some View {
        HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 5) {
                Text(photo.fileName ?? "—").font(TVTheme.body.weight(.semibold))
                HStack(spacing: 8) {
                    if let date = photo.capturedAt {
                        Text(date.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let w = photo.width, let h = photo.height { Text("· \(w)×\(h)") }
                    if let size = photo.fileSize {
                        Text("· " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    }
                    if photo.isLivePhoto { Text("· 实况") }
                }
                .font(TVTheme.meta)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 24)

            if photo.isVideo || photo.isLivePhoto {
                barButton(.replay, symbol: photo.isVideo ? "playpause" : "livephoto.play",
                          label: photo.isVideo ? "播放 / 暂停" : "重播动态")
            }
            barButton(.favorite, symbol: photo.isFavorite ? "heart.fill" : "heart",
                      label: photo.isFavorite ? "取消收藏" : "收藏")
            barButton(.delete, symbol: "trash", label: "删除")
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 20)
        .kinoGlass(TVTheme.rCard)
    }

    private func barButton(_ action: BarAction, symbol: String, label: String) -> some View {
        Button {
            perform(action)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 22, weight: .semibold))
                Text(label).font(TVTheme.meta)
            }
            .frame(width: 128, height: 74)
        }
        .buttonStyle(.card)
        .focused($barFocus, equals: action)
        .accessibilityLabel(Text(label))
    }

    // MARK: - Actions

    private func step(_ delta: Int) {
        let next = index + delta
        guard photos.indices.contains(next) else { return }
        index = next
        restartHintFade()
        stopPlayback()
        startPlaybackIfNeeded()
    }

    private func openBar() {
        barOpen = true
        photoFocused = false
        // Focus has to land somewhere inside the layer, or the first press of
        // left or right would move through photographs the person cannot see the
        // bar of.
        DispatchQueue.main.async { barFocus = firstBarAction() }
    }

    private func closeBar() {
        barFocus = nil
        barOpen = false
        DispatchQueue.main.async { photoFocused = true }
    }

    private func firstBarAction() -> BarAction {
        if let photo, photo.isVideo || photo.isLivePhoto { return .replay }
        return .favorite
    }

    private func primaryAction() {
        guard let photo else { return }
        if photo.isVideo { toggleVideo() }
        else if photo.isLivePhoto { playMotionOnce() }
    }

    private func perform(_ action: BarAction) {
        guard let photo else { return }
        switch action {
        case .replay:
            if photo.isVideo { toggleVideo() } else { playMotionOnce() }
        case .favorite:
            Task {
                try? await client.setFavorite([photo.id], on: !photo.isFavorite)
                await store.reload()
                closeBar()
            }
        case .delete:
            Task {
                try? await client.moveToTrash([photo.id])
                await store.reload()
                close()
            }
        }
    }

    private func close() {
        stopPlayback()
        onClose()
    }

    // MARK: - Playback

    /// Both a video and a Live Photo's motion come from the same stream route, and
    /// a self-signed server cannot be read by AVFoundation directly, so both go
    /// through the loopback proxy.
    private func startPlaybackIfNeeded() {
        guard let photo else { return }
        guard photo.isVideo || photo.isLivePhoto else { return }

        let proxy = proxy ?? StreamProxy(client: client)
        guard proxy.start(), let url = proxy.url(for: photo.videoPath(client)) else { return }
        self.proxy = proxy

        let item = AVPlayer(url: url)
        player = item
        playingVideoPart = photo.isVideo
        item.play()
        if photo.isLivePhoto {
            // Motion is a flourish, not a state: it plays once and the still
            // beneath it takes over again.
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item.currentItem,
                queue: .main
            ) { _ in
                playingVideoPart = false
            }
        }
    }

    private func playMotionOnce() {
        guard let player, let photo else { return }
        if photo.isVideo { toggleVideo(); return }
        player.seek(to: .zero)
        player.play()
    }

    private func toggleVideo() {
        guard let player else { return }
        if player.timeControlStatus == .playing { player.pause() } else { player.play() }
    }

    private func stopPlayback() {
        player?.pause()
        player = nil
        playingVideoPart = false
    }

    // MARK: - Index hint

    private func scheduleHintFade() {
        hintVisible = true
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            hintVisible = false
        }
    }

    private func restartHintFade() {
        hintVisible = true
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            hintVisible = false
        }
    }
}

/// An `AVPlayerViewController` with no controls of its own, so the viewer's bar
/// stays the only chrome. SwiftUI's `VideoPlayer` is avoided deliberately: it
/// aborts during metadata initialisation on this SDK.
struct VideoSurface: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = false
        vc.videoGravity = .resizeAspect
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== player { vc.player = player }
    }
}

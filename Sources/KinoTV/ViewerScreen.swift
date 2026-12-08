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
    let client: FnOSClient
    let onClose: () -> Void

    /// Walks to the next or previous day (or the next or previous list, for a
    /// grid that has no days) when stepping off the end of what is loaded.
    /// Returns nil at the true end of the collection.
    typealias Extend = (_ direction: Int) async -> (photos: [Photo], index: Int, label: String?)?

    @Environment(TimelineStore.self) private var store

    @State private var photos: [Photo]
    @State private var index: Int
    /// The day this run of photographs belongs to, shown beside the counter so
    /// stepping into the next day does not look like the counter reset itself.
    @State private var label: String?
    @State private var barOpen = false
    @State private var hintVisible = true
    @FocusState private var photoFocused: Bool
    @FocusState private var barFocus: BarAction?

    /// Deleting is behind a question. While it is up, everything that could
    /// take focus or answer a direction press behind it is switched off.
    @State private var confirmingDelete = false
    /// A failed write. The photograph is still there, and the viewer says so
    /// rather than closing as if the delete had worked.
    @State private var notice: String?

    @State private var extending = false

    @State private var proxy: StreamProxy?
    @State private var player: AVPlayer?
    @State private var playingVideoPart = false

    private let extend: Extend?

    init(photos: [Photo], startIndex: Int, label: String? = nil,
         client: FnOSClient, extend: Extend? = nil,
         onClose: @escaping () -> Void) {
        self.client = client
        self.onClose = onClose
        self.extend = extend
        let start = max(0, min(startIndex, max(0, photos.count - 1)))
        _photos = State(initialValue: photos)
        _index = State(initialValue: start)
        _label = State(initialValue: label)
    }

    private var photo: Photo? {
        photos.indices.contains(index) ? photos[index] : nil
    }

    /// `12月7日 周一 · 3 / 7`. The counter alone is per day, so the day has to be
    /// beside it or crossing midnight reads as a bug.
    private var hintText: String {
        let position = "\(index + 1) / \(photos.count)"
        guard let label else { return position }
        return "\(label) · \(position)"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // The photograph itself is the thing focus rests on — not the whole
            // stack. Two reasons: a focusable container that also holds the
            // question is what made moving between the question's two buttons a
            // dead key, and a sibling is far easier to switch off while the
            // question is up than an ancestor is.
            surface
                .ignoresSafeArea()
                // Dimming the photograph is the signal that focus has moved into
                // the bar. Without it, left and right silently changing meaning
                // reads as the remote having stopped working.
                .opacity(barOpen ? 0.55 : 1)
                .animation(.easeOut(duration: 0.22), value: barOpen)
                .focusable()
                .focused($photoFocused)
                .disabled(confirmingDelete)

            if let photo {
                VStack {
                    Spacer(minLength: 0)
                    HStack {
                        Spacer(minLength: 0)
                        Text(hintText)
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

            // A write that failed. Top centre, away from both the index hint and
            // the bar, so it cannot be mistaken for either.
            if let notice {
                VStack {
                    Text(notice)
                        .font(TVTheme.meta)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20).padding(.vertical, 11)
                        .background(.black.opacity(0.55), in: .capsule)
                        .padding(.top, 44)
                    Spacer(minLength: 0)
                }
                .transition(.opacity)
            }

            if confirmingDelete {
                ConfirmLayer(question: Self.deleteQuestion,
                             onConfirm: deleteConfirmed,
                             onCancel: cancelDelete)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: confirmingDelete)
        .animation(.easeOut(duration: 0.25), value: notice)
        .onMoveCommand { direction in
            guard !barOpen, !confirmingDelete else { return }
            switch direction {
            case .left: step(-1)
            case .right: step(1)
            case .down: openBar()
            default: break
            }
        }
        .onExitCommand {
            if confirmingDelete { cancelDelete() }
            else if barOpen { closeBar() }
            else { close() }
        }
        .onPlayPauseCommand { if !confirmingDelete { primaryAction() } }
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
            // The confirmation layer, for a screenshot of the question itself.
            if ProcessInfo.processInfo.environment["KINO_CONFIRM"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    openBar()
                    askDelete()
                }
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
                Image(systemName: symbol).font(.system(size: 25, weight: .semibold))
                Text(label).font(TVTheme.meta)
            }
            .frame(width: 152, height: 86)
        }
        .buttonStyle(.card)
        .focused($barFocus, equals: action)
        // While the question is up nothing behind it may take focus, or the
        // remote could move the highlight out of the layer that is asking.
        .disabled(confirmingDelete)
        .accessibilityLabel(Text(label))
    }

    // MARK: - Actions

    private func step(_ delta: Int) {
        let next = index + delta
        if photos.indices.contains(next) {
            land(on: next)
            return
        }
        // Stepping off the end of a day loads the day beside it. Without this a
        // person sliding right just hits a wall in the middle of the library.
        guard let extend, !extending else { return }
        extending = true
        Task {
            let loaded = await extend(delta)
            extending = false
            guard let loaded else { return }
            photos = loaded.photos
            label = loaded.label
            land(on: loaded.index)
        }
    }

    private func land(on next: Int) {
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
                do {
                    try await client.setFavorite([photo.id], on: !photo.isFavorite)
                } catch {
                    showNotice("收藏失败：\(Self.message(error))")
                    return
                }
                await store.reload()
                closeBar()
            }
        case .delete:
            askDelete()
        }
    }

    // MARK: - Deleting

    private static let deleteQuestion = ConfirmLayer.Question(
        title: "删除这张照片？",
        message: "会移到回收站，之后可以在那里恢复。",
        confirmLabel: "删除",
        symbol: "trash"
    )

    /// The question, asked with the photograph still on screen behind it.
    private func askDelete() {
        guard photo != nil else { return }
        barFocus = nil
        notice = nil
        confirmingDelete = true
    }

    /// Back, cancel, or a press that missed the card: nothing has happened yet,
    /// and the bar takes the focus back on the button that asked.
    private func cancelDelete() {
        guard confirmingDelete else { return }
        confirmingDelete = false
        DispatchQueue.main.async { barFocus = .delete }
    }

    private func deleteConfirmed() {
        guard let photo else { return }
        confirmingDelete = false
        Task {
            do {
                try await client.moveToTrash([photo.id])
            } catch {
                // Closing here would say "deleted" while the photograph is
                // still on the server, so the viewer stays and explains.
                barFocus = .delete
                showNotice("删除失败：\(Self.message(error))")
                return
            }
            await store.reload()
            close()
        }
    }

    private func showNotice(_ text: String) {
        notice = text
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if notice == text { notice = nil }
        }
    }

    private static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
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
        // A Live Photo's motion is video too. Leaving `playingVideoPart` false
        // for one kept the still on screen while the player ran behind it, so
        // the motion played with sound only.
        playingVideoPart = true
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
        withAnimation(.easeOut(duration: 0.18)) { playingVideoPart = true }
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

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

    /// Zoom and pan are committed values, so a gesture that ends anywhere lands
    /// somewhere stable. The live value while the fingers are still down is
    /// `zoom * magnification`, which keeps the picture under the fingers without
    /// a state write on every frame.
    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var magnification: CGFloat = 1
    @GestureState private var pan: CGSize = .zero

    private static let maxZoom: CGFloat = 6
    private static let doubleTapZoom: CGFloat = 2

    /// The picture is loaded here rather than through `Thumbnail` because the
    /// viewer has to tell waiting from failing — a grey rectangle cannot — and
    /// it needs the decoded size to know how far a zoomed picture may be
    /// dragged. `retry` is the retry button's whole job: it is part of the task
    /// id, so asking again is a new load, not a new view.
    @State private var image: NSImage?
    @State private var failed = false
    @State private var retry = 0

    /// The keys sit on the container, so the focus must too. Reduce Motion only
    /// drops the snaps and fades; the pinch still follows the fingers, because
    /// that is the gesture rather than decoration.
    @FocusState private var keysFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Deleting asks first. A photograph put in the trash can be brought back,
    /// so the question is a guard against a slipped click rather than a
    /// warning; the permanent delete asks because there is no way back.
    @State private var pendingDelete: PendingDelete?

    private enum PendingDelete: Identifiable, Equatable {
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
                .onTapGesture { chrome.toggle() }

            if let motionPlayer, showingMotion {
                MotionSurface(player: motionPlayer)
                    .ignoresSafeArea()
                    .padding(40)
                    .transition(.opacity)
            } else {
                GeometryReader { proxy in
                    picture(in: proxy.size)
                }
                .padding(40)
            }

            chromeLayer
                // Hidden chrome is a transparent state, not a hidden control: an
                // invisible hit target is a button answering a click nobody
                // aimed at it.
                .opacity(chrome ? 1 : 0)
                .allowsHitTesting(chrome)
                // The same ghost, one layer down: an invisible control is still
                // in reach of a screen reader.
                .accessibilityHidden(!chrome)
                .animation(chromeAnimation, value: chrome)
        }
        .transition(.opacity)
        .focusable()
        .focusEffectDisabled()
        .focused($keysFocused)
        .onAppear { keysFocused = true }
        // The keys belong to the container, not to the buttons: the buttons are
        // what disappears with the chrome, and stepping through photographs
        // should survive that.
        .onKeyPress(.escape) { onClose(); return .handled }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .task(id: photo.id) { await playMotionIfLive() }
        .task(id: loadKey) { await load() }
        // The dialog takes the focus with it when it closes, and the keys live
        // on this container, so it has to take the focus back.
        .onChange(of: pendingDelete) { _, pending in
            if pending == nil { keysFocused = true }
        }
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

    // MARK: - The picture

    private func picture(in container: CGSize) -> some View {
        let fitted = fittedSize(in: container)
        return ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: container.width, height: container.height)
                    .scaleEffect(liveScale)
                    .offset(liveOffset(in: container, fitted: fitted))
                    .contentShape(.rect)
                    .gesture(magnify(in: container, fitted: fitted))
                    .simultaneousGesture(panGesture(in: container, fitted: fitted))
                    // Double click zooms, single click shows or hides the
                    // chrome. The tap counts are what decide between them, and a
                    // single click is ignored while zoomed, so a click aimed at
                    // panning never undresses the picture.
                    .onTapGesture(count: 2) { toggleZoom(in: container, fitted: fitted) }
                    .onTapGesture { if zoom <= 1 { chrome.toggle() } }
                    .accessibilityLabel(Text(photo.fileName ?? "照片"))
                    .accessibilityValue("\(index + 1) / \(photos.count)")
                    .accessibilityHint("双击放大或缩小")
            } else if failed {
                loadFailed
            } else {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .accessibilityLabel("正在加载照片")
            }
        }
        .frame(width: container.width, height: container.height)
    }

    /// The failure is a state a person can leave, not a dead end: the retry is
    /// the same load asked for again, through the task id.
    private var loadFailed: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 24))
                .foregroundStyle(.tertiary)
            Text("这张照片没能加载")
                .font(Theme.body)
                .foregroundStyle(.secondary)
            Button("重试") { retry += 1 }
                .buttonStyle(.glass)
                .accessibilityLabel("重试加载这张照片")
                .accessibilityHint("重新从服务器取这张照片")
        }
    }

    private var chromeLayer: some View {
        VStack {
            HStack {
                Button(action: onClose) {
                    Label("返回", systemImage: "chevron.left")
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .help("返回")

                Spacer()

                HStack(spacing: 12) {
                    Text("\(index + 1) / \(photos.count)")
                        .font(Theme.meta).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                }
                .kinoGlassCapsule()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("第 \(index + 1) 张，共 \(photos.count) 张")
            }
            .padding(18)

            Spacer()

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
                        navButton(photo.isFavorite ? "heart.fill" : "heart",
                                  label: photo.isFavorite ? "取消收藏" : "收藏") {
                            onFavorite(photo)
                        }
                        navButton("trash", label: "移到回收站") { pendingDelete = .trash }
                    } else {
                        navButton("arrow.uturn.backward", label: "恢复") { onRestore(photo) }
                        navButton("trash.slash", label: "彻底删除") { pendingDelete = .forever }
                    }
                    Divider().frame(height: 16).opacity(0.4)
                    navButton("chevron.left", label: "上一张") { onStep(-1) }
                        .disabled(index == 0)
                    navButton("chevron.right", label: "下一张") { onStep(1) }
                        .disabled(index >= photos.count - 1)
                }
            }
            .padding(14)
            .kinoGlass(Theme.rCard)
            .padding(18)
        }
    }

    // MARK: - Zoom and pan

    private var liveScale: CGFloat {
        clampedZoom(zoom * magnification)
    }

    private func liveOffset(in container: CGSize, fitted: CGSize) -> CGSize {
        clampedOffset(
            CGSize(width: offset.width + pan.width, height: offset.height + pan.height),
            scale: liveScale,
            container: container,
            fitted: fitted
        )
    }

    private func clampedZoom(_ value: CGFloat) -> CGFloat {
        min(max(value, 1), Self.maxZoom)
    }

    /// The drawn size at 1×. Together with the container it is the whole truth
    /// about how far a zoomed picture may travel: past its own edge there is
    /// nothing left to look at.
    private func fittedSize(in container: CGSize) -> CGSize {
        guard let size = image?.size, size.width > 0, size.height > 0,
              container.width > 0, container.height > 0 else { return container }
        let ratio = min(container.width / size.width, container.height / size.height)
        return CGSize(width: size.width * ratio, height: size.height * ratio)
    }

    private func clampedOffset(_ raw: CGSize, scale: CGFloat, container: CGSize, fitted: CGSize) -> CGSize {
        let maxX = max(0, (fitted.width * scale - container.width) / 2)
        let maxY = max(0, (fitted.height * scale - container.height) / 2)
        return CGSize(width: min(max(raw.width, -maxX), maxX),
                      height: min(max(raw.height, -maxY), maxY))
    }

    private func toggleZoom(in container: CGSize, fitted: CGSize) {
        let target: CGFloat = zoom > 1 ? 1 : Self.doubleTapZoom
        withAnimation(motionAnimation) {
            zoom = target
            // Back at 1× the bounds collapse to zero, which is also the reset.
            offset = clampedOffset(offset, scale: target, container: container, fitted: fitted)
        }
    }

    private func magnify(in container: CGSize, fitted: CGSize) -> some Gesture {
        MagnifyGesture(minimumScaleDelta: 0)
            .updating($magnification) { value, state, _ in
                state = value.magnification
            }
            .onEnded { value in
                let target = clampedZoom(zoom * value.magnification)
                withAnimation(motionAnimation) {
                    zoom = target
                    offset = clampedOffset(offset, scale: target, container: container, fitted: fitted)
                }
            }
    }

    /// Only while zoomed: at 1× a drag has nothing to move, and a click still
    /// has to reach the tap gestures, which is why the threshold is not zero.
    private func panGesture(in container: CGSize, fitted: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($pan) { value, state, _ in
                guard zoom > 1 else { return }
                state = value.translation
            }
            .onEnded { value in
                guard zoom > 1 else { return }
                withAnimation(motionAnimation) {
                    offset = clampedOffset(
                        CGSize(width: offset.width + value.translation.width,
                               height: offset.height + value.translation.height),
                        scale: zoom, container: container, fitted: fitted
                    )
                }
            }
    }

    // MARK: - Loading

    /// A new photograph, or the same one asked for again.
    private var loadKey: String { "\(photo.id)-\(retry)" }

    private func load() async {
        // Another photograph starts at fit: carrying a zoom across a step would
        // land on a detail nobody chose.
        resetZoom()
        failed = false
        let path = photo.originalPath(client)
        if let hit = Thumbnails.shared.cached(path) {
            image = hit
            return
        }
        image = nil
        let loaded = await Thumbnails.shared.image(path, client: client, maxPixelSize: nil)
        // Stepping away cancels this task; a cancelled load must not paint, and
        // its absence is not a failure.
        guard !Task.isCancelled else { return }
        if let loaded {
            image = loaded
        } else {
            failed = true
        }
    }

    private func resetZoom() {
        zoom = 1
        offset = .zero
    }

    // MARK: - Motion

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
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showingMotion = true }
        player.play()

        for await _ in NotificationCenter.default.notifications(
            named: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem) {
            break
        }
        withAnimation(motionAnimation) { showingMotion = false }
    }

    private func stopMotion() {
        motionPlayer?.pause()
        motionPlayer = nil
        showingMotion = false
    }

    // MARK: - Measurements

    private var chromeAnimation: Animation? { reduceMotion ? nil : Theme.spring }
    private var motionAnimation: Animation? { reduceMotion ? nil : .easeOut(duration: 0.3) }

    /// The buttons carry their meaning in words as well as in a glyph: a symbol
    /// name is not something a screen reader can read out.
    private func navButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 30, height: 26)
        }
        .buttonStyle(.glass)
        .help(label)
        .accessibilityLabel(Text(label))
    }

    /// The disabled buttons already refuse the ends; the keys have to refuse
    /// them too instead of wrapping or calling a step that cannot happen. An open
    /// question also pins the photograph: stepping behind it would move the
    /// confirmation onto another one.
    private func step(_ delta: Int) {
        guard pendingDelete == nil, photos.indices.contains(index + delta) else { return }
        onStep(delta)
    }
}

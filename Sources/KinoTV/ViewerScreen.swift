import AVFoundation
import SwiftUI

/// One photograph, full screen, with no chrome until it is asked for.
///
/// The remote model, which is the whole design:
///
///     ← →   step through the day; with a video's bar open, jump the seek step
///           (10 or 30 seconds, 设置 → 浏览 → 快进步长)
///     ↓     reveal the bar
///     ↑     dismiss the bar
///     click play or pause a video, replay a Live Photo's motion, or press the
///           focused bar button
///     back  close the bar if open, otherwise leave the viewer
///
/// List-first was rejected because leaving the bar on screen makes a 65-inch
/// display into a form. The bar is a layer, and for a still photograph it holds
/// the focus while it is open — that is the only ambiguity in this model, so the
/// photograph dims when focus leaves it. A video's bar holds no buttons and takes
/// no focus: the only controls it needs are the ones the remote already has, and
/// taking the focus would have taken ← → away from the ten-second jumps.
struct ViewerScreen: View {
    let client: FnOSClient
    /// Reports the position it finished on and whether a photograph was deleted,
    /// so the grid behind can put the focus back where the person left it.
    let onClose: (_ position: Int, _ deleted: Bool) -> Void

    @Environment(TimelineStore.self) private var store
    @Environment(AppSettings.self) private var settings

    @State private var photos: [Photo]
    @State private var index: Int
    /// The day this run of photographs belongs to, shown beside the counter so
    /// stepping into the next day does not look like the counter reset itself.
    @State private var label: String?
    @State private var barOpen = false
    @State private var hintVisible = true
    @FocusState private var photoFocused: Bool
    @FocusState private var barFocus: BarAction?
    /// The layer a long press opens on a video. The bar stays a read-out — that
    /// is what keeps ← → scrubbing — so a video's two write actions live here
    /// instead, one press away from the picture.
    @State private var videoActionsOpen = false
    @FocusState private var actionFocus: VideoAction?

    /// Deleting is behind a question. While it is up, everything that could
    /// take focus or answer a direction press behind it is switched off.
    @State private var confirmingDelete = false
    /// A failed write. The photograph is still there, and the viewer says so
    /// rather than closing as if the delete had worked.
    @State private var notice: String?

    @State private var extending = false
    /// Set once a delete actually landed, so the grid knows the list shrank.
    @State private var didDelete = false
    /// Video progress, polled while a player exists.
    @State private var progress: Double = 0
    @State private var elapsed: Double = 0
    @State private var duration: Double = 0
    @State private var progressTask: Task<Void, Never>?

    @State private var proxy: StreamProxy?
    @State private var player: AVPlayer?
    @State private var playingVideoPart = false
    /// Whether the player has produced a frame yet. Until it has, the player is
    /// transparent and the photograph's own poster shows instead: a video's
    /// layer is black before its first frame, and a flash of black between two
    /// videos is the defect this exists to remove.
    @State private var videoReady = false
    @State private var endObserver: NSObjectProtocol?
    @State private var stallObserver: NSObjectProtocol?
    /// Whether the person wants the clip to be running. A stall pauses the
    /// player and leaves it paused; this is what tells the retry that going
    /// again is what was asked for, and that a deliberate pause was not.
    @State private var wantsPlayback = false

    private let extend: ViewerExtend?

    init(photos: [Photo], startIndex: Int, label: String? = nil,
         client: FnOSClient, extend: ViewerExtend? = nil,
         onClose: @escaping (_ position: Int, _ deleted: Bool) -> Void) {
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

    /// What the counter does after the first two seconds.
    ///
    /// 常显 (the default) leaves `3 / 29` in the corner for as long as the
    /// photograph is open; 自动淡出 is the fade this viewer shipped with. The bar
    /// still hides it in `fade` mode — a bar that states the position makes the
    /// corner repeat itself — and leaves it in `always` mode, which is what
    /// "always" has to mean.
    private var hintShown: Bool {
        settings.counterMode == .always || (hintVisible && !barOpen)
    }

    /// Whether the picture gives up its brightness to the bar. Only a still does:
    /// see `openBar` for why a video's bar never holds the focus.
    private var dimsForBar: Bool {
        barOpen && photo?.isVideo != true
    }

    var body: some View {
        ZStack {
            // An upright photograph does not fill a television, and the black
            // bars it used to leave are the one thing on this screen that is
            // not a photograph. The same layer the grid sits on, made from the
            // picture being looked at, fills them with its own colour. It does
            // not move when the bar opens: the bar is chrome over a picture, not
            // a different screen.
            AmbientBackdrop(photo: photo)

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
                //
                // A video is never dimmed. Its bar does not take focus, so there
                // is nothing to signal — and laying a 55% wash over a moving
                // picture to say "a read-out appeared" is the shadow that made
                // the video look frozen.
                .opacity(dimsForBar ? 0.55 : 1)
                .animation(.easeOut(duration: 0.22), value: dimsForBar)
                // A still's bar takes the focus, so the picture must stop
                // being a focus candidate the moment it opens. It used to stay
                // one, and the first press of down left the focus on the
                // picture — which draws no ring — so the bar's buttons never got
                // it and every arrow was swallowed: the bar looked open and dead
                // until back closed it again. A video's bar is only a read-out,
                // so the picture keeps the focus there and ← → still scrub.
                .focusable(photo?.isVideo == true || !barOpen)
                .focused($photoFocused)
                .disabled(confirmingDelete || videoActionsOpen)
                // Select on the picture is the least surprising way to pause:
                // the bar is a read-out, so the click has to land on the thing
                // being watched. Holding it is how a video's write actions are
                // reached, and `exclusively(before:)` is what keeps one press
                // from being both: the long press is tried first, and only a
                // press it rejects goes on to be the tap. Two separate gesture
                // modifiers fire together on tvOS, so a hold also toggled
                // playback.
                .gesture(
                    LongPressGesture(minimumDuration: 0.6)
                        .onEnded { _ in openVideoActions() }
                        .exclusively(before: TapGesture().onEnded { tapOnSurface() })
                )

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
                            .opacity(hintShown ? 1 : 0)
                            .animation(.easeOut(duration: 0.5), value: hintVisible)
                    }
                    .padding(32)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .id(photo.id)
            }

            if barOpen, !videoActionsOpen, let photo {
                VStack {
                    Spacer(minLength: 0)
                    infoBar(photo)
                        .padding(.horizontal, 44)
                        .padding(.bottom, 44)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                // The bar claims the focus itself, once it exists. Asking from
                // `openBar()` raced the appearance transition, and a focus
                // request that loses that race is dropped without a word.
                .onAppear {
                    guard !photo.isVideo, barFocus == nil else { return }
                    barFocus = firstBarAction()
                }
            }

            // The same bottom slot as the bar, so the layer reads as this
            // picture's controls rather than as a panel from somewhere else. The
            // bar is not drawn under it: one of the two is the thing the presses
            // are going to.
            if videoActionsOpen, let photo {
                VStack {
                    Spacer(minLength: 0)
                    videoActionLayer(photo)
                        .padding(.horizontal, 44)
                        .padding(.bottom, 44)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                .onAppear {
                    // Same race as the bar's: asking in the pass that creates
                    // the layer is dropped, one turn later it lands.
                    DispatchQueue.main.async { actionFocus = .favorite }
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
        .animation(.easeOut(duration: 0.16), value: videoActionsOpen)
        .animation(.easeOut(duration: 0.25), value: notice)
        .onMoveCommand(perform: handleMove)
        .onExitCommand {
            if confirmingDelete { cancelDelete() }
            else if videoActionsOpen { closeVideoActions() }
            else if barOpen { closeBar() }
            else { close() }
        }
        .onPlayPauseCommand { if !confirmingDelete && !videoActionsOpen { primaryAction() } }
        .onChange(of: photoFocused) { _, focused in
            // Up from a still's bar hands the focus back to the photograph, and
            // the bar goes with it: left and right have changed meaning again,
            // and a bar that stays while the highlight has left it lies about
            // where the presses are going.
            guard focused, barOpen, !confirmingDelete else { return }
            closeBar()
        }
        .onAppear {
            photoFocused = true
            scheduleHintFade()
            startPlaybackIfNeeded()
            #if DEBUG
            // Verification aid: reveal the bar without a remote, so the layer
            // can be inspected on a machine with no simulator GUI. Debug only.
            if ProcessInfo.processInfo.environment["KINO_BAR"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { openBar() }
                // The same handler the remote reaches, so a screenshot can show
                // the bar and a jump without a remote on the machine.
                if let raw = ProcessInfo.processInfo.environment["KINO_SEEK"],
                   let seconds = Double(raw) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                        handleMove(seconds < 0 ? .left : .right)
                    }
                }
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
        ZStack {
            // The still is always underneath. Swapping the player out for it
            // when motion ended showed one black frame first, because the image
            // view was being created at that moment; this way the frame that
            // ends is simply uncovered.
            if let photo {
                // Two stages for a still: the small renditions go up at once,
                // the full one fades over them with a progress bar once the NAS
                // starts taking a while. A video's poster is already the small
                // rendition, so it has no ladder and no bar — its own poster
                // plus the player is the map.
                RemoteImage(path: posterPath(photo), client: client,
                            contentMode: .fit, holdsPlaceholder: false,
                            placeholders: placeholderPaths(photo),
                            showsProgress: !photo.isVideo)
            }
            if let player, playingVideoPart {
                // A video's own player, without Apple's transport bar: our bar
                // is the only chrome, which is the point of the design.
                VideoSurface(player: player) { ready in videoReady = ready }
                    // The layer stays invisible until it has a frame, so the
                    // poster above shows through instead of a black rectangle.
                    .opacity(videoReady ? 1 : 0)
                    .animation(.easeOut(duration: 0.12), value: videoReady)
            }
        }
    }

    /// What is behind the player.
    ///
    /// A photograph has itself. A video has no still in the library to fall back
    /// on, so it gets the server's own poster frame; without it, every step onto
    /// a video starts from black no matter how fast the player is.
    private func posterPath(_ photo: Photo) -> String {
        // A still never comes from `/stream/v/`: for a Live Photo that route
        // answers with the motion clip, and UIKit gets a QuickTime file where it
        // expected an image. Shared albums drop the `additional` block, so the
        // shipped URL is absent exactly where the fallback used to fire. The
        // original-size thumbnail is the still the server will render for any
        // photo, Live or not.
        guard photo.isVideo else {
            return photo.thumbPath(.o, client) ?? photo.originalPath(client)
        }
        return photo.thumbPath(.m, client) ?? photo.originalPath(client)
    }

    /// The rungs the picture climbs before the original lands. The `s` rendition
    /// is the one the grid drew, so it is already decoded and shows in a frame;
    /// `m` is sharper but the NAS renders it on first use, so it comes second.
    /// A video's poster is already `m` and it has nothing to climb.
    private func placeholderPaths(_ photo: Photo) -> [String] {
        guard !photo.isVideo else { return [] }
        return [photo.thumbPath(.s, client), photo.thumbPath(.m, client)].compactMap { $0 }
    }

    // MARK: - The bar

    /// Only a still photograph's bar holds things to press. A video's bar is a
    /// read-out, so it has no cases here at all.
    private enum BarAction: Hashable, CaseIterable {
        case replay, favorite, delete
    }

    /// What a video's long-press layer offers. Deliberately not `BarAction`:
    /// replay belongs to a Live Photo, and the bar has no cases on a video.
    private enum VideoAction: Hashable, CaseIterable {
        case favorite, delete
    }

    @ViewBuilder
    private func infoBar(_ photo: Photo) -> some View {
        if photo.isVideo {
            videoBar(photo)
        } else {
            stillBar(photo)
        }
    }

    /// A video is watched, so its bar only reports: where the picture is, and
    /// what the remote will do next. It deliberately holds nothing to press.
    ///
    /// Seek buttons were the obvious thing to put here and they were wrong three
    /// times over: two more stops for the highlight, a second way to do what the
    /// remote already does, and — the moment the bar took the presses — left and
    /// right stopped scrubbing and started walking a highlight instead. One row,
    /// no focus, and ← → own the ten-second jumps.
    private func videoBar(_ photo: Photo) -> some View {
        HStack(spacing: 22) {
            Image(systemName: playPauseSymbol)
                .font(.system(size: 21, weight: .semibold))
                .frame(width: 26)

            Text(photo.fileName ?? "—")
                .font(TVTheme.body.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 520, alignment: .leading)

            progressTrack

            Text("\(Self.clock(elapsed)) / \(Self.clock(duration))")
                .font(TVTheme.meta)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Text("← → \(settings.seekStep) 秒")
                .font(TVTheme.meta)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
        // Not the full 16:9 width: a read-out that runs edge to edge reads as a
        // system banner rather than as this picture's transport.
        .frame(maxWidth: 1240)
        .kinoGlass(TVTheme.rCard)
        // A bar that cannot take focus is not allowed to take presses either:
        // the person is aiming at the video, not at this.
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(photo.fileName ?? "视频")，\(Self.clock(elapsed))，共 \(Self.clock(duration))"))
    }

    private var progressTrack: some View {
        Capsule()
            .fill(.white.opacity(0.18))
            .frame(height: 7)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule()
                        .fill(.white.opacity(0.9))
                        .frame(width: max(4, geo.size.width * progress))
                }
            }
    }

    private var playPauseSymbol: String {
        player?.timeControlStatus == .playing ? "pause.fill" : "play.fill"
    }

    private static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s)
                     : String(format: "%d:%02d", m, s)
    }

    /// The bar a still photograph and a Live Photo get.
    @ViewBuilder
    private func stillBar(_ photo: Photo) -> some View {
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

            if photo.isLivePhoto {
                barButton(.replay, symbol: "livephoto.play", label: "重播动态")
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

    /// Every direction press in the viewer, in one place.
    ///
    /// A video and a still disagree about what ← → mean while the bar is up,
    /// and that is the whole of the ambiguity here, so it is worth being able to
    /// read it in one screenful.
    private func handleMove(_ direction: MoveCommandDirection) {
        guard !confirmingDelete else { return }
        // The action layer has the focus, and its buttons are the only thing a
        // direction press could mean there. Letting the presses through would
        // seek behind it and, on ↓, open the bar underneath it.
        guard !videoActionsOpen else { return }
        if photo?.isVideo == true {
            switch direction {
            case .down: openBar()
            case .up: closeBar()
            // With the bar open, ← → are the ten-second jumps. With it closed
            // they still walk to the neighbouring photograph, which is the only
            // way out of a video that is not worth watching to the end.
            case .left:
                if barOpen { seek(by: -Double(settings.seekStep)) } else { step(-1) }
            case .right:
                if barOpen { seek(by: Double(settings.seekStep)) } else { step(1) }
            default: break
            }
            return
        }
        guard !barOpen else { return }
        switch direction {
        case .left: step(-1)
        case .right: step(1)
        case .down: openBar()
        default: break
        }
    }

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
        guard !barOpen else { return }
        barOpen = true
        // A video's bar is a read-out, so focus stays on the picture. That is
        // what keeps ← → scrubbing: had the bar taken focus, the same two keys
        // would have walked a highlight through it instead.
        guard let photo, !photo.isVideo else { return }
        photoFocused = false
        // Focus has to land somewhere inside the layer, or the first press of
        // left or right would walk through photographs the person cannot see the
        // bar of. The bar does it in its own `onAppear`; see the comment there.
    }

    private func closeBar() {
        guard barOpen else { return }
        barFocus = nil
        barOpen = false
        DispatchQueue.main.async { photoFocused = true }
    }

    /// Where the highlight starts when the bar opens. A video never gets here:
    /// its bar cannot take focus, so there is nothing to start on.
    private func firstBarAction() -> BarAction {
        guard let photo else { return .favorite }
        if photo.isLivePhoto { return .replay }
        return .favorite
    }

    private func primaryAction() {
        guard let photo else { return }
        if photo.isVideo { primeOrToggle(photo) }
        else if photo.isLivePhoto { playMotionOnce() }
    }

    /// A press that means "move" when nothing has been built yet: with autoplay
    /// off there is no player, so the press starts one instead of toggling air.
    private func primeOrToggle(_ photo: Photo) {
        if player == nil { beginPlayback(photo) } else { toggleVideo() }
    }

    /// A short press on the picture: a video pauses, and a still has nothing to
    /// do here. A hold never reaches this; see the gesture on `surface`.
    private func tapOnSurface() {
        guard let photo, photo.isVideo, !confirmingDelete, !videoActionsOpen else { return }
        openBar()
        primeOrToggle(photo)
    }

    private func perform(_ action: BarAction) {
        guard let photo else { return }
        switch action {
        case .replay:
            playMotionOnce()
        case .favorite:
            Task {
                let on = !photo.isFavorite
                do {
                    try await client.setFavorite([photo.id], on: on)
                } catch {
                    showNotice("收藏失败：\(Self.message(error))")
                    return
                }
                markFavorite(of: photo.id, on)
                // A refresh, never a reload: the viewer is open over a tab and
                // a pushed screen, and those have to survive the write.
                await store.refresh()
                closeBar()
            }
        case .delete:
            askDelete()
        }
    }

    // MARK: - The video action layer

    /// The two write actions a video's bar deliberately does not hold.
    ///
    /// The bar has to stay one read-out row that owns no focus, because that is
    /// what keeps ← → scrubbing the clip. So the actions sit behind a long press
    /// on the picture instead of in the bar. A still already has them as buttons
    /// in its bar and a Live Photo has no delete of its own here, so this does
    /// nothing for either of them.
    private func openVideoActions() {
        guard let photo, photo.isVideo, !confirmingDelete, !videoActionsOpen else { return }
        videoActionsOpen = true
        // The picture gives the focus up, the same way it does for a still's
        // bar: two things holding focus at once is what leaves the arrows
        // walking photographs behind an open layer.
        photoFocused = false
    }

    private func closeVideoActions() {
        guard videoActionsOpen else { return }
        actionFocus = nil
        videoActionsOpen = false
        DispatchQueue.main.async { photoFocused = true }
    }

    /// Two buttons in one row, hugging their own width: a layer over the
    /// picture, not a screen. Room around them is for the focus platter, which
    /// `.card` draws outside the button's frame.
    private func videoActionLayer(_ photo: Photo) -> some View {
        HStack(spacing: 14) {
            videoActionButton(.favorite,
                              symbol: photo.isFavorite ? "heart.fill" : "heart",
                              label: photo.isFavorite ? "取消收藏" : "收藏")
            videoActionButton(.delete, symbol: "trash", label: "删除")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .kinoGlass(TVTheme.rCard)
    }

    private func videoActionButton(_ action: VideoAction, symbol: String,
                                   label: String) -> some View {
        Button {
            perform(action)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 25, weight: .semibold))
                Text(label).font(TVTheme.meta)
            }
            .frame(width: 172, height: 86)
        }
        .buttonStyle(.card)
        .focused($actionFocus, equals: action)
        // Nothing behind the question may take focus, or the remote could move
        // the highlight out of the layer that is asking.
        .disabled(confirmingDelete)
        .accessibilityLabel(Text(label))
    }

    private func perform(_ action: VideoAction) {
        guard let photo else { return }
        switch action {
        case .favorite:
            Task {
                let on = !photo.isFavorite
                do {
                    try await client.setFavorite([photo.id], on: on)
                } catch {
                    showNotice("收藏失败：\(Self.message(error))")
                    return
                }
                // The layer stays open, so the label has to flip right here:
                // pressing 收藏 again would otherwise send the same instruction
                // and read as a press that was ignored.
                markFavorite(of: photo.id, on)
                await store.refresh()
            }
        case .delete:
            askDelete()
        }
    }

    /// The viewer steps a copy of the list, so a write has to land in that copy
    /// too. Without this the heart keeps repeating what the server said a moment
    /// ago, and the next press sends the same instruction again.
    private func markFavorite(of id: Int, _ on: Bool) {
        guard let i = photos.firstIndex(where: { $0.id == id }) else { return }
        photos[i] = photos[i].withFavorite(on)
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
        // A video asked from the long-press layer, and that layer closes rather
        // than sitting open and unfocused behind the question: after a cancel
        // the picture is where the presses have to go, so the layer must not be
        // left covering the bottom of the screen with nothing to press in it.
        actionFocus = nil
        videoActionsOpen = false
        notice = nil
        confirmingDelete = true
    }

    /// Back, cancel, or a press that missed the card: nothing has happened yet.
    ///
    /// A still asked from its bar, and gets that button back. A video asked from
    /// the action layer, which closed to ask, so the picture takes the focus —
    /// `barFocus` there would point at a button that a video's bar does not
    /// have, and the focus engine would have nothing to give it to.
    private func cancelDelete() {
        guard confirmingDelete else { return }
        confirmingDelete = false
        if photo?.isVideo == true {
            DispatchQueue.main.async { photoFocused = true }
            return
        }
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
                if photo.isVideo { DispatchQueue.main.async { photoFocused = true } }
                else { barFocus = .delete }
                showNotice("删除失败：\(Self.message(error))")
                return
            }
            didDelete = true
            await store.refresh()
            close()
        }
    }

    /// The seek step (10 or 30 seconds, see `AppSettings.seekStep`), clamped to
    /// the clip. The read-out is moved here rather than waiting for the poll: at
    /// half a second per tick, a jump would otherwise look as though the press had
    /// done nothing.
    private func seek(by seconds: Double) {
        guard let player else { return }
        let end = player.currentItem?.duration.seconds ?? .nan
        let target = player.currentTime().seconds + seconds
        let upperBound = end.isFinite && end > 0 ? end : target
        let clamped = CMTime(seconds: min(max(0, target), upperBound), preferredTimescale: 600)
        // While the bar is open the picture is what has the focus, so this is
        // the one place a person fiddles with the playhead: seeking should feel
        // like scrubbing, not like the clip restarting.
        player.seek(to: clamped, toleranceBefore: .zero, toleranceAfter: .zero)
        elapsed = max(0, clamped.seconds)
        if duration > 0 { progress = min(1, elapsed / duration) }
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
        onClose(index, didDelete)
    }

    // MARK: - Playback

    /// Both a video and a Live Photo's motion come from the same stream route, and
    /// a self-signed server cannot be read by AVFoundation directly, so both go
    /// through the loopback proxy.
    private func startPlaybackIfNeeded() {
        guard let photo else { return }
        guard photo.isVideo || photo.isLivePhoto else { return }
        // Two switches, because a clip and a Live Photo's motion are two
        // different things to want. Off means the picture waits for a press: the
        // player is built then (`primePlayback`), not here, so nothing is
        // buffered behind a still that was never asked to move.
        let autoplay = photo.isVideo ? settings.autoplayVideo : settings.autoplayLive
        guard autoplay else { return }
        beginPlayback(photo)
    }

    /// Builds the player for the photograph on screen and starts it.
    private func beginPlayback(_ photo: Photo) {
        let proxy = proxy ?? StreamProxy(client: client)
        guard proxy.start() else { return }
        self.proxy = proxy

        guard let made = makePlayer(photo) else { return }
        player = made
        videoReady = false
        startProgressPolling()
        // A Live Photo's motion is video too. Leaving `playingVideoPart` false
        // for one kept the still on screen while the player ran behind it, so
        // the motion played with sound only.
        playingVideoPart = true
        wantsPlayback = true
        // A stall is a dip in the download, not a decision and not a failure.
        // Automatic waiting is switched off (see `makePlayer`), and the price of
        // that is exactly this: the player stops and stays stopped until it is
        // told to go again. Without this the video froze on a frame with several
        // seconds of it already buffered and never moved on.
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver) }
        stallObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled, object: made.currentItem, queue: .main
        ) { [weak made] _ in
            guard let made else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard wantsPlayback, let player, player === made,
                      player.timeControlStatus != .playing else { return }
                player.play()
            }
        }
        made.play()
        if photo.isLivePhoto {
            // Motion is a flourish, not a state: it plays once and the still
            // beneath it takes over again.
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: made.currentItem,
                queue: .main
            ) { _ in
                playingVideoPart = false
            }
        }
    }

    /// The player for the photograph on screen.
    ///
    /// Two settings matter and both are about starting. AVFoundation's default
    /// is to wait until it has a generous forward buffer before the first frame
    /// appears, and to keep pulling far ahead — on a 205 MB clip whose index sits
    /// at the far end, that reads as "nothing happens until it has all
    /// downloaded". Playing as soon as there is anything to play, with a small
    /// buffer, is what makes a press feel like a press.
    private func makePlayer(_ photo: Photo) -> AVPlayer? {
        guard let proxy, let url = proxy.url(for: photo.videoPath(client)) else { return nil }
        let player = AVPlayer(url: url)
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
        player.currentItem?.preferredForwardBufferDuration = 3
        return player
    }

    private func playMotionOnce() {
        guard let photo else { return }
        if photo.isVideo { primeOrToggle(photo); return }
        // 实况照片自动播放 关 leaves no player behind; 重播动态 is the press that
        // asks for one.
        guard let player else {
            beginPlayback(photo)
            return
        }
        withAnimation(.easeOut(duration: 0.18)) { playingVideoPart = true }
        player.seek(to: .zero)
        player.play()
    }

    private func toggleVideo() {
        guard let player else { return }
        if player.timeControlStatus == .playing {
            wantsPlayback = false
            player.pause()
            return
        }
        // At the end a player that is told to play does nothing at all, and the
        // glyph says "play" while the picture sits on its last frame: rewind
        // first so the press does what it looks like it does.
        let end = player.currentItem?.duration.seconds ?? .nan
        if end.isFinite, end > 0, player.currentTime().seconds >= end - 0.15 {
            player.seek(to: .zero)
        }
        wantsPlayback = true
        player.play()
    }

    /// Ends playback.
    ///
    /// There is no warm cache any more. Keeping the previous and next video
    /// buffered sounds free and is not: each held player goes on reading its own
    /// file, so watching one clip meant three were being pulled off the NAS at
    /// once, and the one on screen was the one that starved.
    private func stopPlayback() {
        progressTask?.cancel()
        progressTask = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let stallObserver {
            NotificationCenter.default.removeObserver(stallObserver)
            self.stallObserver = nil
        }
        wantsPlayback = false
        player?.pause()
        player = nil
        videoReady = false
        playingVideoPart = false
        progress = 0
        elapsed = 0
        duration = 0
    }

    /// One poll for the whole bar: elapsed, remaining and the fill. Half a second
    /// is enough to keep a second hand honest without waking up for nothing.
    private func startProgressPolling() {
        progressTask?.cancel()
        progressTask = Task {
            while !Task.isCancelled {
                if let player, let item = player.currentItem {
                    tracePlayback(player, item)
                    let total = item.duration.seconds
                    let now = player.currentTime().seconds
                    if total.isFinite, total > 0 {
                        duration = total
                        elapsed = min(max(0, now), total)
                        progress = elapsed / total
                    } else if now.isFinite {
                        // Size still unknown: show the position without a fill.
                        elapsed = max(0, now)
                    }
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    /// The same kind of switch `StreamProxy` has. A video that will not start
    /// looks identical whether the bytes never arrived or the player stopped on
    /// purpose, and this is the one line that tells them apart.
    ///
    ///     SIMCTL_CHILD_KINO_TRACE=1 ... xcrun simctl launch --console-pty
    private func tracePlayback(_ player: AVPlayer, _ item: AVPlayerItem) {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["KINO_TRACE"] == "1" else { return }
        let buffered = item.loadedTimeRanges
            .map { String(format: "%.1f+%.1f", $0.timeRangeValue.start.seconds, $0.timeRangeValue.duration.seconds) }
            .joined(separator: ",")
        let line = "[player] tcs=\(player.timeControlStatus.rawValue)"
            + " pos=\(String(format: "%.2f", player.currentTime().seconds))"
            + " dur=\(String(format: "%.1f", item.duration.seconds))"
            + " keep=\(item.isPlaybackLikelyToKeepUp)"
            + " empty=\(item.isPlaybackBufferEmpty)"
            + " wait=\(player.reasonForWaitingToPlay?.rawValue ?? "-")"
            + " buf=[\(buffered)]\n"
        FileHandle.standardError.write(Data(line.utf8))
        #endif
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

/// A playing video and nothing else.
///
/// `AVPlayerViewController` was used here for its layer, but it paints its own
/// view black until the first frame is decoded — which is exactly the flash that
/// shows when stepping from one video to the next. An `AVPlayerLayer` in a plain
/// view has no background of its own, so the poster underneath stays visible
/// until the layer reports a frame, and the viewer switches on that report.
struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    /// Called with `true` once the layer has a frame to draw, and again with
    /// `false` when a new item has none yet.
    let onReady: (Bool) -> Void

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.backgroundColor = .clear
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        context.coordinator.watch(view.playerLayer)
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        guard view.playerLayer.player !== player else { return }
        view.playerLayer.player = player
        context.coordinator.watch(view.playerLayer)
    }

    func makeCoordinator() -> Coordinator { Coordinator(onReady: onReady) }

    /// A view whose own layer is the player layer. Nothing else to draw.
    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    final class Coordinator {
        private let onReady: (Bool) -> Void
        private var observation: NSKeyValueObservation?

        init(onReady: @escaping (Bool) -> Void) { self.onReady = onReady }

        func watch(_ layer: AVPlayerLayer) {
            observation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [onReady] layer, _ in
                let ready = layer.isReadyForDisplay
                DispatchQueue.main.async { onReady(ready) }
            }
        }
    }
}

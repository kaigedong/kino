import AVFoundation
import SwiftUI

/// One photograph, full screen, with no chrome until it is asked for.
///
/// The remote model, which is the whole design:
///
///     ← →   step through the day; with a video's bar open, jump ten seconds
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
    /// Prepared players for the photograph before and after this one, so a step
    /// lands on a video that can already draw. Two at most — that is the whole
    /// budget, and it is exactly what the remote reaches for.
    @State private var warm: [Int: WarmPlayer] = [:]
    @State private var endObserver: NSObjectProtocol?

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

    /// Whether the picture gives up its brightness to the bar. Only a still does:
    /// see `openBar` for why a video's bar never holds the focus.
    private var dimsForBar: Bool {
        barOpen && photo?.isVideo != true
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
                .disabled(confirmingDelete)
                .onTapGesture {
                    // Select on the picture is the least surprising way to
                    // pause: the bar is a read-out, so the click has to land on
                    // the thing being watched.
                    guard let photo, photo.isVideo, !confirmingDelete else { return }
                    openBar()
                    toggleVideo()
                }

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
                // The bar claims the focus itself, once it exists. Asking from
                // `openBar()` raced the appearance transition, and a focus
                // request that loses that race is dropped without a word.
                .onAppear {
                    guard !photo.isVideo, barFocus == nil else { return }
                    barFocus = firstBarAction()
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
            guard !confirmingDelete else { return }
            // A video: the bar is open, so ← → jump ten seconds; closed, they
            // still walk to the next and previous photograph, which is the only
            // way out of a video that is not worth watching to the end.
            if photo?.isVideo == true {
                switch direction {
                case .down: openBar()
                case .up: closeBar()
                case .left:
                    if barOpen { seek(by: -10) } else { step(-1) }
                case .right:
                    if barOpen { seek(by: 10) } else { step(1) }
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
        .onExitCommand {
            if confirmingDelete { cancelDelete() }
            else if barOpen { closeBar() }
            else { close() }
        }
        .onPlayPauseCommand { if !confirmingDelete { primaryAction() } }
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
        .onDisappear {
            stopPlayback()
            discardWarm()
        }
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
                RemoteImage(path: posterPath(photo), client: client,
                            contentMode: .fit, holdsPlaceholder: false)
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
        guard photo.isVideo else { return photo.originalPath(client) }
        return photo.thumbPath(.m, client) ?? photo.originalPath(client)
    }

    // MARK: - The bar

    /// Only a still photograph's bar holds things to press. A video's bar is a
    /// read-out, so it has no cases here at all.
    private enum BarAction: Hashable, CaseIterable {
        case replay, favorite, delete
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

            Text("← → 10 秒")
                .font(TVTheme.meta)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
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
        // The player being left behind is kept: stepping back is the most common
        // move after stepping forward, and its buffers are still there.
        stopPlayback(keepingWarm: true)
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
        if photo.isVideo { toggleVideo() }
        else if photo.isLivePhoto { playMotionOnce() }
    }

    private func perform(_ action: BarAction) {
        guard let photo else { return }
        switch action {
        case .replay:
            playMotionOnce()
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
            didDelete = true
            await store.reload()
            close()
        }
    }

    /// Ten seconds, clamped to the clip. The read-out is moved here rather than
    /// waiting for the poll: at half a second per tick, a jump would otherwise
    /// look as though the press had done nothing.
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
        discardWarm()
        onClose(index, didDelete)
    }

    // MARK: - Playback

    /// Both a video and a Live Photo's motion come from the same stream route, and
    /// a self-signed server cannot be read by AVFoundation directly, so both go
    /// through the loopback proxy.
    private func startPlaybackIfNeeded() {
        guard let photo else { return }
        guard photo.isVideo || photo.isLivePhoto else { return }

        let proxy = proxy ?? StreamProxy(client: client)
        guard proxy.start() else { return }
        self.proxy = proxy

        // A player prepared while the previous photograph was on screen is the
        // reason stepping to the next video does not wait for a connection.
        guard let item = takeWarm(photo) ?? makePlayer(photo) else { return }
        player = item
        videoReady = false
        startProgressPolling()
        // A Live Photo's motion is video too. Leaving `playingVideoPart` false
        // for one kept the still on screen while the player ran behind it, so
        // the motion played with sound only.
        playingVideoPart = true
        item.play()
        if photo.isLivePhoto {
            // Motion is a flourish, not a state: it plays once and the still
            // beneath it takes over again.
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item.currentItem,
                queue: .main
            ) { _ in
                playingVideoPart = false
            }
        }
        warmNeighbours()
    }

    private func takeWarm(_ photo: Photo) -> AVPlayer? {
        guard let prepared = warm.removeValue(forKey: photo.id) else { return nil }
        return prepared.player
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

    /// The same player, kept for the step back.
    private func makeWarm(_ photo: Photo) -> WarmPlayer? {
        guard let proxy, let url = proxy.url(for: photo.videoPath(client)) else { return nil }
        return WarmPlayer(url: url)
    }

    /// Keeps the photograph before and after this one prepared, and drops
    /// everything else: two buffered videos is the whole budget.
    private func warmNeighbours() {
        guard let current = photo else { return }
        let neighbours = [-1, 1]
            .map { index + $0 }
            .filter { photos.indices.contains($0) }
            .map { photos[$0] }

        for candidate in neighbours
        where candidate.isVideo || candidate.isLivePhoto {
            guard candidate.id != current.id, warm[candidate.id] == nil,
                  let made = makeWarm(candidate) else { continue }
            warm[candidate.id] = made
        }

        let allowed = Set(neighbours.map(\.id))
        for id in Array(warm.keys) where !allowed.contains(id) {
            warm[id]?.cancel()
            warm[id] = nil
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
        if player.timeControlStatus == .playing {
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
        player.play()
    }

    /// Ends playback, and hands the player that was on screen to the warm cache
    /// on a step: the photograph just left is the one the person most often
    /// steps back to.
    private func stopPlayback(keepingWarm: Bool = false) {
        progressTask?.cancel()
        progressTask = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let player {
            player.pause()
            if keepingWarm, let photo, photo.isVideo || photo.isLivePhoto {
                warm[photo.id] = WarmPlayer(player: player)
            }
        }
        player = nil
        videoReady = false
        playingVideoPart = false
        progress = 0
        elapsed = 0
        duration = 0
    }

    private func discardWarm() {
        for held in warm.values { held.cancel() }
        warm.removeAll()
    }

    /// One poll for the whole bar: elapsed, remaining and the fill. Half a second
    /// is enough to keep a second hand honest without waking up for nothing.
    private func startProgressPolling() {
        progressTask?.cancel()
        progressTask = Task {
            while !Task.isCancelled {
                if let player, let item = player.currentItem {
                    #if DEBUG
                    if ProcessInfo.processInfo.environment["KINO_TRACE"] == "1" {
                        let line = "[player] status=\(item.status.rawValue) tcs=\(player.timeControlStatus.rawValue) pos=\(String(format: "%.2f", player.currentTime().seconds)) dur=\(String(format: "%.2f", item.duration.seconds)) ready=\(videoReady) part=\(playingVideoPart) err=\(item.error.map { "\($0)" } ?? "-")\n"
                        FileHandle.standardError.write(Data(line.utf8))
                    }
                    #endif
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

/// A player prepared one step before it is needed.
///
/// Creating the player is what makes it read the file's header and its index, so
/// the step after this one lands on a clip that already knows where its frames
/// are. That is the whole job: it is warmed, not started.
///
/// It used to preroll as well, and that killed the app. `preroll(atRate:)` raises
/// an Objective-C exception if the player is not in a state to serve it, and the
/// status observation fires on a thread where that exception is fatal — the
/// viewer died with SIGABRT in `-[AVPlayer prerollAtRate:completionHandler:]`.
/// The index read is the part that saves time anyway, and it happens on its own.
///
/// `isMuted` is not set: the warm player is never told to play, and a player at
/// rest makes no sound.
final class WarmPlayer {
    let player: AVPlayer

    init(url: URL) {
        player = AVPlayer(url: url)
        player.actionAtItemEnd = .pause
        // Warm, not greedy: a neighbour that buffers megabytes in the
        // background takes the bandwidth of the clip someone is watching.
        player.currentItem?.preferredForwardBufferDuration = 1
        player.automaticallyWaitsToMinimizeStalling = false
    }

    /// A player that has already been on screen. Nothing to prepare: its buffers
    /// are the reason it is worth keeping.
    init(player: AVPlayer) {
        self.player = player
        player.pause()
    }

    func cancel() {
        player.pause()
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

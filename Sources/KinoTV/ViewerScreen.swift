import AVFoundation
import SwiftUI

/// One photograph, full screen, with no chrome until it is asked for.
///
/// The remote model, which is the whole design:
///
///     ← →   step through the day; with a video's bar open, jump the seek step
///           (10 or 30 seconds, 设置 → 浏览 → 快进步长) — and, once the bar holds
///           the focus, walk the bar's buttons instead of seeking
///     ↓     reveal the bar; pressed again, hand the bar's buttons the focus
///     ↑     give the focus back to the picture, bar still open; from the scrub
///           state, dismiss the bar
///     click play or pause a video, replay a Live Photo's motion, or press the
///           focused bar button
///     back  close the bar if open, otherwise leave the viewer
///
/// List-first was rejected because leaving the bar on screen makes a 65-inch
/// display into a form. The bar is a layer: a still's takes the focus the moment
/// it opens, and the photograph dims to say so. A video's bar is the one
/// two-state thing here, so it is worth reading carefully. Opened by ↓ it stays a
/// read-out and the picture keeps the focus, because ← → scrubbing is what a
/// person watching a clip expects from those two keys. Pressed ↓ again the
/// highlight moves into the bar — the same buttons a still's bar carries — and
/// from then on ← → walk them. ↑ hands the focus back to the picture and leaves
/// the bar open, so getting back to scrubbing is one press rather than a walk
/// around the bar. The write actions used to exist only behind a 0.6 s long
/// press; they are in the bar now, and the long press still works.
struct ViewerScreen: View {
    let client: FnOSClient
    /// Opened from 回收站. The library no longer shows these photographs, so the
    /// bar's two actions become 还原 and 删除: putting one back where it came from,
    /// and the second half of what 删除 in the library only ever means the first
    /// half of. Favouriting is not offered — a photograph on its way out is not
    /// something to keep.
    let trash: Bool
    /// Reports the grid it finished in, the position it finished on and whether a
    /// photograph was deleted, so the grid behind can put the focus back where the
    /// person left it. The grid is the one actually on screen: stepping over
    /// midnight moves into another day's grid.
    let onClose: (_ origin: String, _ position: Int, _ deleted: Bool) -> Void

    @Environment(TimelineStore.self) private var store
    @Environment(AppSettings.self) private var settings

    @State private var photos: [Photo]
    @State private var index: Int
    /// The day this run of photographs belongs to, shown beside the counter so
    /// stepping into the next day does not look like the counter reset itself.
    @State private var label: String?
    /// The grid of the day currently on screen. It starts as the one the viewer
    /// was opened from and moves with `label` as the run walks into other days,
    /// because the highlight has to come back to the day the person is looking at
    /// — not to the last tile of the day they opened.
    @State private var currentOrigin: String
    @State private var barOpen = false
    /// Whether the bar holds the focus — i.e. whether the arrow keys walk its
    /// buttons (and stop stepping through photographs or seeking). A still's bar
    /// is in this state from the moment it opens; a video's only after the second
    /// ↓. See `handleMove`, which is where the two meanings are kept apart.
    @State private var barInActions = false
    @State private var hintVisible = true
    @FocusState private var photoFocused: Bool
    @FocusState private var barFocus: BarAction?
    /// The layer a long press opens on a video: the same two write actions the
    /// bar now carries, one press away with the whole picture still on screen.
    /// It predates the bar's buttons and stays because a hold on the picture is
    /// the shortest route to 删除 without opening anything.
    @State private var videoActionsOpen = false
    @FocusState private var actionFocus: BarAction?

    /// Deleting is behind a question. While it is up, everything that could
    /// take focus or answer a direction press behind it is switched off.
    @State private var confirmingDelete = false
    /// A failed write. The photograph is still there, and the viewer says so
    /// rather than closing as if the delete had worked.
    @State private var notice: String?

    @State private var extending = false
    /// Set once a write actually took the photograph out of the run this viewer
    /// was opened on, so the grid knows the list shrank. A restore in 回收站 is
    /// the same thing from here: the photograph is no longer there to step onto.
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
         client: FnOSClient, origin: String = "", extend: ViewerExtend? = nil,
         trash: Bool = false,
         onClose: @escaping (_ origin: String, _ position: Int, _ deleted: Bool) -> Void) {
        self.client = client
        self.onClose = onClose
        self.extend = extend
        self.trash = trash
        let start = max(0, min(startIndex, max(0, photos.count - 1)))
        _photos = State(initialValue: photos)
        _index = State(initialValue: start)
        _label = State(initialValue: label)
        _currentOrigin = State(initialValue: origin)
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
    /// a video's bar keeps the picture as the thing being watched even when the
    /// highlight is in the bar, so dimming would be a wash over the frame the
    /// person is deciding about rather than a signal that focus moved.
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
                // A video is never dimmed. The bar's own highlight is what says
                // the arrows have changed meaning, and laying a 55% wash over a
                // moving picture to say "a read-out appeared" is the shadow that
                // made the video look frozen.
                .opacity(dimsForBar ? 0.55 : 1)
                .animation(.easeOut(duration: 0.22), value: dimsForBar)
                // A still's bar takes the focus, so the picture must stop
                // being a focus candidate the moment it opens. It used to stay
                // one, and the first press of down left the focus on the
                // picture — which draws no ring — so the bar's buttons never got
                // it and every arrow was swallowed: the bar looked open and dead
                // until back closed it again. A video's picture is focusable in
                // the scrub state only — that is what makes the second ↓ work.
                //
                // 只让 scrub 态可聚焦，是这一步的关键：action 态里按钮刚出现，如果
                // 画面仍然是个候选，焦点引擎会留在画面上（它先到），一句
                // `barFocus = .favorite` 抢不过它——模拟器实测：提示已经变成
                // 「↑ 返回」，两颗按钮却一颗都不亮。把画面从候选里拿掉之后，能聚焦
                // 的只剩条上的按钮，焦点就一定有地方落。
                .focusable(photo?.isVideo == true ? !barInActions : !barOpen)
                .focused($photoFocused)
                .disabled(confirmingDelete || videoActionsOpen)
                // Select on the picture is the least surprising way to pause:
                // in the scrub state the click has to land on the thing being
                // watched. Holding it is how a video's write actions are also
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
                    // 条开着的时候把计数抬到它上面。视频的条从左边一路铺到按钮，
                    // 右下角那枚「12月7日 周日 · 1 / 29」会被压在玻璃底下——两种
                    // 字号叠在一起，谁也读不清（1080p 截图里很明显）。常显是设置里
                    // 的选择，所以它不消失，只是让位。
                    //
                    // 168 是给单行条量的（126 高 + 44 底边距）。视频条现在是两行、
                    // 184 高（20 + 按钮 86 + 28 + 时间行 30 + 20），同一个数会把计数
                    // 塞进玻璃里，所以视频给 236：条顶 228，留 8 点缝。照片条没变高，
                    // 就还用 168——两种条同一个槽位，但高度不一样，按各自的高度抬。
                    .padding(.horizontal, 32)
                    .padding(.top, 32)
                    .padding(.bottom, barOpen ? (photo.isVideo ? 236 : 168) : 32)
                    .animation(.easeOut(duration: 0.16), value: barOpen)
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
                // request that loses that race is dropped without a word. A
                // video's bar is created in the scrub state and takes no focus
                // then; the buttons claim it from their own `onAppear` on the
                // second ↓.
                .onAppear {
                    guard barInActions, barFocus == nil else { return }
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
                    // the layer is dropped, one turn later it lands. The first
                    // button is 还原 in 回收站 and 收藏 elsewhere.
                    DispatchQueue.main.async { actionFocus = layerActions.first }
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
                ConfirmLayer(question: trash ? Self.deleteForeverQuestion : Self.deleteQuestion,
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
            // A video's bar is different: the picture owning the focus is its
            // scrub state, and that state lives with the bar open. Closing here
            // would make ↑ cost the person the bar as well, and the way back to
            // the scrub would be a second ↓ instead of a single ↑.
            if photo?.isVideo == true {
                leaveBarActions()
                return
            }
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
                // KINO_ACTIONS=1 presses ↓ a second time, so the second state of
                // a video's bar — the buttons holding the highlight — can be
                // photographed on a machine with no remote.
                if ProcessInfo.processInfo.environment["KINO_ACTIONS"] == "1" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                        enterBarActions()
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

    /// Everything the bar can offer, in the order the highlight walks it.
    ///
    /// One enum for the bar and for the long-press layer: the two draw the same
    /// actions from the same list, so they can never disagree about what the
    /// photograph on screen allows. 回收站 swaps the middle case — a photograph the
    /// library has thrown away has no 收藏, but it does have a way back and a way
    /// to make the removal final.
    private enum BarAction: Hashable, CaseIterable {
        case replay, favorite, restore, delete
    }

    @ViewBuilder
    private func infoBar(_ photo: Photo) -> some View {
        if photo.isVideo {
            videoBar(photo)
        } else {
            stillBar(photo)
        }
    }

    /// Which of the four this photograph's bar carries, left to right.
    ///
    /// A video reads the same list as a still: it has no motion to replay, and
    /// in the library it gets 收藏/删除 exactly as a still does.
    private var barActions: [BarAction] {
        guard let photo else { return [] }
        var actions: [BarAction] = []
        // 重播动态 is a Live Photo's motion; a video is its own motion.
        if photo.isLivePhoto { actions.append(.replay) }
        actions.append(trash ? .restore : .favorite)
        actions.append(.delete)
        return actions
    }

    /// What the long-press layer offers: the bar's actions, minus a Live Photo's
    /// replay. The layer only ever has a video under it, so that case never
    /// arrives — the filter is here to say so rather than to work around it.
    private var layerActions: [BarAction] {
        barActions.filter { $0 != .replay }
    }

    /// A video is watched, so its bar reports where the picture is and what the
    /// remote will do next — and, since this round, carries the same write
    /// actions a still's bar does.
    ///
    /// The two states are the whole design, and they are what lets the bar hold
    /// buttons without taking ← → away from the playhead:
    ///
    /// - scrub: the picture keeps the focus, `barInActions` is false, and the
    ///   actions are drawn as plain labels. Nothing in the bar is a focus
    ///   candidate, so a direction press cannot move the highlight into it and
    ///   both arrows keep jumping the seek step.
    /// - action: a second ↓ flips the flag, the labels become buttons, and ← →
    ///   walk them. ↑ hands the focus back to the picture and leaves the bar
    ///   open, so scrubbing is one press away again.
    ///
    /// Seek buttons were the obvious thing to put here and they were wrong three
    /// times over: two more stops for the highlight, a second way to do what the
    /// remote already does, and — the moment the bar took the presses — left and
    /// right stopped scrubbing. That is why the actions join the bar only in the
    /// state the person asked for with the second ↓.
    ///
    /// The shape is two rows, and it is the shape every player the person
    /// already knows has: what the clip is and what can be done to it on top,
    /// one track under it. It was a single row before — play glyph, name, a
    /// 280pt track, a read-out, then the buttons — and that row read as a status
    /// bar with a gauge in it: four things competing for one line, and a track
    /// short enough that a 2:26 clip moved it in visible steps rather than as a
    /// playhead. Bringing the buttons up onto their own row is what buys the
    /// track the whole width of the glass, which is the point of a transport.
    private func videoBar(_ photo: Photo) -> some View {
        // 28, not 14: `.card` 的高亮底盘要比按钮自己的框往外长一圈（实测上下各约 17pt），
        // 而这条的第二行就是进度轨。间距按"按钮之间"量出来的数会让聚焦的「收藏」把
        // 底盘压到轨道上——1080p 截图里正好看到右边那截轨道钻进底盘底下。28 才留出
        // 底盘下的 11 点净空，是"两行"而不是"两行叠着"。
        VStack(alignment: .leading, spacing: 28) {
            HStack(spacing: 20) {
                Image(systemName: playPauseSymbol)
                    .font(.system(size: 21, weight: .semibold))
                    .frame(width: 26)

                Text(photo.fileName ?? "—")
                    .font(TVTheme.body.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    // 名字给个上限而不是吃剩余空间：这一行右边是按钮，名字一长
                    // 就把「↓ 操作」挤到玻璃外面去。中段省略号让它自己决定砍哪里。
                    .frame(maxWidth: 320, alignment: .leading)

                Spacer(minLength: 24)

                // The second ↓ is not a secret. The bar says what it does, and
                // once the highlight is in it the same row says how to get back
                // out. Parked immediately left of the buttons rather than after
                // the name: the row has a lot of glass between the two now, and
                // a hint stranded in the middle of it belongs to nothing.
                Text(barInActions ? "↑ 返回" : "↓ 操作 · ← → \(settings.seekStep) 秒")
                    .font(TVTheme.small)
                    // 从 tertiary 提到 secondary：这句话挪到了右边的按钮旁边，
                    // 而右边这块玻璃正对着画面里最亮的部分（地板、白墙），19pt 的
                    // 三级灰压上去等于没写。它仍然是这条里最弱的一行——比时间码
                    // 弱一档就够了，不需要弱到读不出来。
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 210, alignment: .trailing)

                barActionCluster(photo)
            }

            timeRow
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 20)
        // Bounded rather than the full 16:9 width: a plate that runs edge to
        // edge reads as a system banner rather than as this picture's transport.
        // The cap is what keeps the buttons on a 1080p screen; the track is the
        // one thing here allowed to take every point the cap leaves it.
        .frame(maxWidth: 1400)
        .kinoGlass(TVTheme.rCard)
        // In the scrub state the bar is still a read-out, and a read-out is not
        // allowed to take presses either: the person is aiming at the video, not
        // at it. Once the buttons are real buttons they have to be pressable.
        .allowsHitTesting(barInActions)
        .accessibilityElement(children: barInActions ? .contain : .combine)
        .accessibilityLabel(Text("\(photo.fileName ?? "视频")，\(Self.clock(elapsed))，共 \(Self.clock(duration))"))
    }

    /// The bottom row of a video's bar: where the clip is, and the track that
    /// says it at a glance.
    ///
    /// The two clocks are pinned to a fixed width so the track's ends do not
    /// breathe as the numbers roll — `0:09` and `0:10` are the same length in a
    /// monospaced face but `9:59` and `10:00` are not, and a bar whose left edge
    /// jumps once a minute looks like it is being redrawn. 92 is `1:02:03`
    /// (the longest thing `clock` returns) plus a hair, so the widest clip a
    /// home video library has still fits. The track is the only flexible child,
    /// so it absorbs the whole difference and nothing else in the card can be
    /// pushed out by it.
    private var timeRow: some View {
        HStack(spacing: 16) {
            Text(Self.clock(elapsed))
                .frame(width: 92, alignment: .leading)

            progressTrack

            Text(Self.clock(duration))
                .frame(width: 92, alignment: .trailing)
        }
        .font(TVTheme.meta)
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }

    /// One line, the whole width of the glass, with the playhead drawn on it.
    ///
    /// The fixed 280pt capsule this replaces was set that wide to keep the
    /// single row from overflowing, and the price was a progress read-out too
    /// short to say anything: at 2:26 the filled part moved in jumps you could
    /// count. Now that the buttons have a row of their own there is nothing to
    /// overflow, so the track takes the width and `maxWidth: .infinity` is safe
    /// again — it is the one child in the row allowed to stretch, and it is
    /// doing exactly that job.
    ///
    /// The knob is not decoration: at three metres a 6pt fill boundary on a
    /// dark photograph is hard to find, and a dot at the playhead is the thing
    /// the eye locks onto. It is part of the read-out and not a control: this
    /// row takes no press in either state — the buttons above it are the only
    /// things on the bar that ever do.
    private var progressTrack: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let filled = max(6, width * progress)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.18))
                    .frame(height: 6)
                Capsule()
                    .fill(.white.opacity(0.92))
                    .frame(width: filled, height: 6)
                Circle()
                    .fill(.white)
                    .frame(width: 13, height: 13)
                    // Clamped to the ends: at 0 the dot would hang over the left
                    // corner, and at the end of a clip it would overhang the cap.
                    .offset(x: min(max(0, filled - 6.5), max(0, width - 13)))
            }
        }
        // The track is 6pt; the row needs the knob's 13. The extra eight points
        // of height are what keep the dot from being clipped and from dragging
        // the row's baseline around.
        .frame(height: 14)
        .frame(maxWidth: .infinity)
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

            barActionCluster(photo)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 20)
        .kinoGlass(TVTheme.rCard)
    }

    /// The buttons on either kind of bar: one row, one rhythm, the same weight
    /// as a still's always had.
    ///
    /// Which of the two things this draws is the video's two-state model in one
    /// line — in the scrub state the same shapes are labels, so the focus engine
    /// has nothing to move to and ← → keep seeking. The two are separate branches
    /// rather than a flag inside one row on purpose: the buttons have to appear
    /// as a new subtree, or their `onAppear` never runs and the focus the second
    /// ↓ asked for is never claimed.
    @ViewBuilder
    private func barActionCluster(_ photo: Photo) -> some View {
        if barInActions {
            HStack(spacing: 14) {
                ForEach(barActions, id: \.self) { action in
                    barButton(action, photo)
                }
            }
            // `.card` 的高亮底板画在按钮自己的框外面，宽出十几点；不留这道空，
            // 聚焦的「收藏」会把左边的「↑ 返回」压掉一截（1080p 截图里正好看到）。
            .padding(.leading, 22)
            .onAppear {
                // The row did not exist one update ago — a second ↓ created it
                // — and a focus request in that same pass is dropped (the bar's
                // own `onAppear` documents the same race). One turn later it
                // lands.
                DispatchQueue.main.async {
                    guard barInActions, barOpen else { return }
                    // Not guarded on `barFocus == nil` any more: `enterBarActions`
                    // has already asked for the same target, and a second request
                    // for the same value is harmless, while a lost one leaves the
                    // bar in its button state with nothing focused.
                    barFocus = firstBarAction()
                }
            }
        } else {
            HStack(spacing: 14) {
                ForEach(barActions, id: \.self) { action in
                    barActionFace(action, photo).allowsHitTesting(false)
                }
            }
            // Same reservation as the buttons above, so the bar does not jump when
            // the highlight moves in.
            .padding(.leading, 22)
        }
    }

    private func barButton(_ action: BarAction, _ photo: Photo) -> some View {
        Button {
            perform(action)
        } label: {
            barActionFace(action, photo)
        }
        .buttonStyle(.card)
        .focused($barFocus, equals: action)
        // While the question is up nothing behind it may take focus, or the
        // remote could move the highlight out of the layer that is asking.
        .disabled(confirmingDelete)
        .accessibilityLabel(Text(actionLabel(action, photo)))
    }

    /// Icon over word at the size a bar button has, shared by the button and its
    /// unpressable twin so the bar does not reflow when the highlight moves in:
    /// the only thing that changes is the platter appearing under it.
    private func barActionFace(_ action: BarAction, _ photo: Photo) -> some View {
        VStack(spacing: 6) {
            Image(systemName: actionSymbol(action, photo))
                .font(.system(size: 25, weight: .semibold))
            Text(actionLabel(action, photo)).font(TVTheme.meta)
        }
        .frame(width: 152, height: 86)
    }

    private func actionSymbol(_ action: BarAction, _ photo: Photo) -> String {
        switch action {
        case .replay: return "livephoto.play"
        case .favorite: return photo.isFavorite ? "heart.fill" : "heart"
        case .restore: return "arrow.uturn.backward"
        case .delete: return "trash"
        }
    }

    private func actionLabel(_ action: BarAction, _ photo: Photo) -> String {
        switch action {
        case .replay: return "重播动态"
        case .favorite: return photo.isFavorite ? "取消收藏" : "收藏"
        case .restore: return "还原"
        case .delete: return "删除"
        }
    }

    // MARK: - Actions

    /// Every direction press in the viewer, in one place.
    ///
    /// A video and a still disagree about what ← → mean while the bar is up, and
    /// the video's own bar means two different things depending on which state it
    /// is in. That is the whole of the ambiguity here, so it is worth being able
    /// to read it in one screenful.
    private func handleMove(_ direction: MoveCommandDirection) {
        guard !confirmingDelete else { return }
        // The action layer has the focus, and its buttons are the only thing a
        // direction press could mean there. Letting the presses through would
        // seek behind it and, on ↓, open the bar underneath it.
        guard !videoActionsOpen else { return }
        if photo?.isVideo == true {
            switch direction {
            case .down:
                // First ↓ opens the bar as a read-out, second ↓ puts the
                // highlight in it. One key, two states, no extra button.
                if barOpen { enterBarActions() } else { openBar() }
            case .up:
                // Out of the buttons first, and only then out of the bar: ↑ in
                // the scrub state is the shipped "dismiss the bar" press.
                if barInActions { leaveBarActions() } else { closeBar() }
            // With the bar open and its highlight out, ← → are the ten-second
            // jumps. With it closed they still walk to the neighbouring
            // photograph, which is the only way out of a video that is not worth
            // watching to the end.
            case .left, .right:
                let sign: Double = direction == .left ? -1 : 1
                // In the action state the arrows walk the bar's buttons — the
                // focus engine does that — and must not seek behind the
                // highlight the person is aiming at.
                guard !barInActions else { return }
                if barOpen { seek(by: sign * Double(settings.seekStep)) }
                else { step(direction == .left ? -1 : 1) }
            default: break
            }
            return
        }
        // A still's bar takes the focus the moment it opens, so every direction
        // press there belongs to its buttons and the focus engine walks them.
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
            // The run now belongs to another day, so the grid behind changed
            // too. An empty origin means the walker had nothing to say about it
            // — a run that is its own page list, say — and the grid the viewer
            // was opened from is still the right place to return to.
            if !loaded.origin.isEmpty { currentOrigin = loaded.origin }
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
        // A video's bar opens in the scrub state and takes no focus: the picture
        // keeps it, which is what keeps ← → seeking. The actions are still drawn
        // — as labels — so the bar looks the same in both states and the second
        // ↓ only has to move the highlight, not change the layout.
        guard let photo, !photo.isVideo else { return }
        barInActions = true
        photoFocused = false
        // Focus has to land somewhere inside the layer, or the first press of
        // left or right would walk through photographs the person cannot see the
        // bar of. The bar does it in its own `onAppear`; see the comment there.
    }

    /// ↓ on an open bar: the highlight moves into it, and ← → stop seeking and
    /// start walking these buttons.
    private func enterBarActions() {
        guard barOpen, !barInActions, !barActions.isEmpty else { return }
        barInActions = true
        // The picture gives the focus up so that only one thing can hold it. The
        // buttons this creates claim it themselves, one turn later — and this
        // second request is the one that actually lands: the cluster's own
        // `onAppear` races the surface losing focus, and when it loses, the bar
        // says "↑ 返回" while the highlight is still on the picture (seen on the
        // simulator after a remote ↓).
        photoFocused = false
        DispatchQueue.main.async {
            guard barInActions, barOpen else { return }
            barFocus = barActions.first
        }
    }

    /// ↑ from the buttons: back to the picture, bar still open in the scrub
    /// state. Closing here as well would make ↑ cost the person the bar, and the
    /// way back to the playhead would be ↓ ↓ instead of ↑.
    private func leaveBarActions() {
        guard barInActions else { return }
        barFocus = nil
        barInActions = false
        DispatchQueue.main.async { photoFocused = true }
    }

    private func closeBar() {
        guard barOpen else { return }
        barFocus = nil
        // Dropped with the bar, not left behind: the next bar opened on a video
        // has to start as a read-out, or the first ↓ would jump straight into
        // the buttons and swallow the seek that press used to give.
        barInActions = false
        barOpen = false
        DispatchQueue.main.async { photoFocused = true }
    }

    /// Where the highlight starts when the bar takes the focus: the leftmost
    /// action this photograph has, so the order on screen and the order the
    /// arrows walk are the same one.
    private func firstBarAction() -> BarAction {
        barActions.first ?? .delete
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
    ///
    /// Only reachable while the picture holds the focus, i.e. with the bar closed
    /// or open in the scrub state — the click lands on the thing being watched,
    /// which is why it is also the press that brings the bar up.
    private func tapOnSurface() {
        guard let photo, photo.isVideo, !confirmingDelete, !videoActionsOpen else { return }
        openBar()
        primeOrToggle(photo)
    }

    /// One handler for both places a write can be asked from — the bar and the
    /// long-press layer — so the two can never do different things to the same
    /// photograph, and 回收站 only has to change the actions, not the effects.
    private func perform(_ action: BarAction) {
        guard let photo else { return }
        switch action {
        case .replay:
            playMotionOnce()
        case .favorite:
            let fromLayer = videoActionsOpen
            Task {
                let on = !photo.isFavorite
                do {
                    try await client.setFavorite([photo.id], on: on)
                } catch {
                    showNotice("收藏失败：\(Self.message(error))")
                    return
                }
                // The bar may stay open (the long-press layer keeps its label,
                // and pressing 收藏 again would otherwise send the same
                // instruction and read as a press that was ignored), or it may
                // close the way a still's bar always has: the write is visible
                // in the grid behind, and there is nothing left to press here.
                markFavorite(of: photo.id, on)
                // A refresh, never a reload: the viewer is open over a tab and
                // a pushed screen, and those have to survive the write.
                await store.refresh()
                guard !fromLayer else { return }
                closeBar()
            }
        case .restore:
            Task {
                do {
                    try await client.restoreFromTrash([photo.id])
                } catch {
                    // The photograph is still in 回收站, so the viewer stays and
                    // explains instead of closing as if it had gone back.
                    restoreFocusAfterQuestion(.restore)
                    showNotice("还原失败：\(Self.message(error))")
                    return
                }
                // Back in the library, so it has left the run this viewer was
                // opened on; the grid behind is told the same way a delete
                // tells it.
                didDelete = true
                await store.refresh()
                close()
            }
        case .delete:
            askDelete()
        }
    }

    // MARK: - The video action layer

    /// The same two write actions a video's bar now holds, kept where they were
    /// — behind a long press on the picture.
    ///
    /// It predates the bar's buttons and stays because the hold is a shorter
    /// route than ↓ ↓ when the picture is already filling the screen. The bar is
    /// the discoverable one; this is the one a person who has used the viewer
    /// before reaches for, so both stay and both run through `perform`.
    private func openVideoActions() {
        guard let photo, photo.isVideo, !confirmingDelete, !videoActionsOpen else { return }
        videoActionsOpen = true
        // The picture gives the focus up, the same way it does for the bar's
        // buttons: two things holding focus at once is what leaves the arrows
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
            ForEach(layerActions, id: \.self) { action in
                videoActionButton(action, photo)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .kinoGlass(TVTheme.rCard)
    }

    private func videoActionButton(_ action: BarAction, _ photo: Photo) -> some View {
        Button {
            perform(action)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: actionSymbol(action, photo))
                    .font(.system(size: 25, weight: .semibold))
                Text(actionLabel(action, photo)).font(TVTheme.meta)
            }
            .frame(width: 172, height: 86)
        }
        .buttonStyle(.card)
        .focused($actionFocus, equals: action)
        // Nothing behind the question may take focus, or the remote could move
        // the highlight out of the layer that is asking.
        .disabled(confirmingDelete)
        .accessibilityLabel(Text(actionLabel(action, photo)))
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

    /// 回收站 asks a different question, because the answer is different: the
    /// library's 删除 only moves a photograph to the bin, and this one takes it
    /// off the server. The confirm button says 删除 and carries trash.slash, so
    /// the layer cannot be mistaken for the softer question above.
    private static let deleteForeverQuestion = ConfirmLayer.Question(
        title: "彻底删除这张照片？",
        message: "无法恢复。",
        confirmLabel: "删除",
        symbol: "trash.slash"
    )

    /// The question, asked with the photograph still on screen behind it.
    private func askDelete() {
        guard photo != nil else { return }
        barFocus = nil
        // A video asked from the long-press layer, and that layer closes rather
        // than sitting open and unfocused behind the question: after a cancel
        // the layer must not be left covering the bottom of the screen with
        // nothing to press in it. `barOpen`/`barInActions` stay as they were, so
        // a question asked from the bar gives the focus back to the bar.
        actionFocus = nil
        videoActionsOpen = false
        notice = nil
        confirmingDelete = true
    }

    /// Back, cancel, or a press that missed the card: nothing has happened yet.
    ///
    /// The highlight goes back to what asked the question. A bar did and is
    /// still open behind the layer, so the 删除 button takes it — that is the
    /// still's shipped behaviour and the video bar's buttons make it the video's
    /// too, once they exist (`barInActions`). A video asked from the long-press
    /// layer, and that layer closed to ask, so the picture takes the focus.
    private func cancelDelete() {
        guard confirmingDelete else { return }
        confirmingDelete = false
        restoreFocusAfterQuestion()
    }

    /// Puts the highlight back where the question came from, for both a cancel
    /// and a write that failed. The asynchronous hop is the same one the focus
    /// rules in HANDOFF describe: the subtree was re-enabled by this update, and
    /// assigning into it in the same pass is dropped.
    ///
    /// The button it lands on is the caller's, and that matters in 回收站: a
    /// failed 还原 must not park the highlight on 删除, where the next press asks
    /// the irreversible question.
    private func restoreFocusAfterQuestion(_ action: BarAction = .delete) {
        if barOpen && barInActions {
            DispatchQueue.main.async { barFocus = action }
            return
        }
        DispatchQueue.main.async { photoFocused = true }
    }

    private func deleteConfirmed() {
        guard let photo else { return }
        confirmingDelete = false
        Task {
            do {
                // 回收站's 删除 is final. Both land in the same place afterwards
                // — the viewer closes on a refreshed store — but only one of
                // them can be undone from the bin.
                if trash {
                    try await client.deleteForever([photo.id])
                } else {
                    try await client.moveToTrash([photo.id])
                }
            } catch {
                // Closing here would say "deleted" while the photograph is
                // still on the server, so the viewer stays and explains.
                restoreFocusAfterQuestion()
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
        // With the picture still holding the focus (the scrub state), this is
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
        onClose(currentOrigin, index, didDelete)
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

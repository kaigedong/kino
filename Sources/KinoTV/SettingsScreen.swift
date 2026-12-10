import SwiftUI

/// 设置: the handful of decisions this app leaves to its owner.
///
/// A list rather than a grid: a person reads these once, looks for the one they
/// remember, and leaves. Each row states its current value, so the screen answers
/// "what did I set this to" without opening anything. Select either flips the value
/// (开/关) or opens a small panel of choices; there is no 应用 button, because a
/// setting that needs confirming is a form and this is a television.
///
/// The anatomy is the system's, not a card of rows. Every row is its own plate
/// standing straight on the canvas — symbol in a rounded tile, title, value hard
/// right, a hairline in the gap between rows of one group and nothing between
/// groups but space and a small heading. The first version wrapped each group in
/// one glass card with 1pt dividers inside it and it read as a web form: a page of
/// boxes with a table in each. On a ten-foot screen a list is a column you feel
/// your way down with a remote, one row lit at a time; a card around the group is
/// exactly what stops a row from looking like the thing the highlight belongs to.
/// The plates are the `.card` style's own, so the highlight is the system's
/// gesture and not a wash this file invented.
///
/// What is deliberately not here, and why. These are design decisions, not
/// preferences, and a switch for each of them would make the picture worse:
///
/// - 字体大小. The type scale is set for three metres (see `TVTheme`); a person
///   who shrinks it gets a screen that only they can read.
/// - 信息条一行. The video bar is one read-out row precisely so ← → keep
///   scrubbing; two rows would put buttons back under the highlight.
/// - 视频长按动作层. The long press is how a video reaches 收藏 and 删除 without
///   giving up the bar's arrow keys.
/// - 时间线分组，类型 chips. The calendar is the shape of a photo library.
///
/// 沉浸背景 and 模糊强度 were held back until the thing they switch existed: a
/// row wired to nothing is a fake entry, which this app does not ship. The
/// backdrop is `AmbientBackdrop` now, so the rows are here.
///
/// RAW decoding has no row either: tvOS has no RAW decoder, so the server's
/// transcoded original is the only path that works (task-3 measured it).
struct SettingsScreen: View {
    let client: FnOSClient
    /// 退出登录. `RootView` owns it: it is the view that can take the library away
    /// and put the sign-in screen back.
    let onSignOut: () -> Void
    /// 切换账号 / 服务器, and whether that screen is up. Owned by `RootView` for
    /// the same reason 退出登录 is: it covers the whole window.
    let switching: Bool
    let onSwitchAccount: () -> Void
    /// 选择面板开着的时候把标签栏一起关掉。理由在 `LibraryTabs.barBlocked`：
    /// 只关自己背后的内容不够，标签栏是兄弟，被关掉的行会把焦点甩给它。
    @Binding var barBlocked: Bool

    @Environment(AppSettings.self) private var settings

    @FocusState private var focus: Row?
    /// The tab bar's name for this screen's up press. Settings has no focusable
    /// control of its own above the first row, so the band over that row points at
    /// the tab the person is on.
    private let anchors = FocusAnchors.shared
    /// The row whose choices are open, and the focus inside that layer. Only one
    /// layer at a time, and the list behind it is disabled while it is up — the
    /// same rule the recycle bin's question follows, for the same reason: a
    /// highlight left behind a layer eats the press meant for the layer.
    @State private var choosing: Row?
    @FocusState private var choiceFocus: String?
    @State private var notice: String?
    /// Read from the keychain once, on appear: `SessionVault.load` is a SecItem
    /// call, not something to do while drawing a row.
    @State private var account = "—"

    /// 具体对象 is the only layer whose contents are a network answer, so it is
    /// the only one with three states. 72 albums and 55 people are read once per
    /// opening; a failure says so and offers 重试 instead of an empty list that
    /// reads as "you have no albums".
    @State private var picks: [CarouselPick] = []
    @State private var pickLoad: PickLoad = .idle

    private enum PickLoad: Equatable {
        case idle, loading, loaded, failed
    }

    /// The focus id of the retry button. Not a pick id, so it cannot collide with
    /// one.
    private static let retryFocus = "retry"

    // MARK: - The rows

    /// Every row, in the order the screen draws them. One enum so the groups, the
    /// values and the presses cannot disagree about what exists.
    private enum Row: String, Hashable {
        case columns
        case immersive
        case blur
        case counter
        case seek
        case autoplayVideo
        case autoplayLive
        case carousel
        case carouselSource
        case carouselPick
        case carouselSlide
        case carouselIdle
        case carouselLandscape
        case carouselFit
        case prefetch
        case clearCache
        case server
        case account
        case switchAccount
        case signOut
        case version
        case build

        var title: String {
            switch self {
            case .columns: return "每行照片数"
            case .immersive: return "沉浸背景"
            case .blur: return "模糊强度"
            case .counter: return "位置计数"
            case .seek: return "快进步长"
            case .autoplayVideo: return "视频自动播放"
            case .autoplayLive: return "实况照片自动播放"
            case .carousel: return "轮播"
            case .carouselIdle: return "闲置进入"
            case .carouselSource: return "来源"
            case .carouselPick: return "具体对象"
            case .carouselSlide: return "幻灯片时长"
            case .carouselLandscape: return "优先横图"
            case .carouselFit: return "画面"
            case .prefetch: return "原图预热"
            case .clearCache: return "清除图片缓存"
            case .server: return "服务器地址"
            case .account: return "账号"
            case .switchAccount: return "切换账号 / 服务器"
            case .signOut: return "退出登录"
            case .version: return "版本号"
            case .build: return "构建号"
            }
        }

        /// The glyph on the tile in front of the title.
        ///
        /// Written out per row rather than derived from the group: two rows of
        /// one group often do different jobs (来源 and 画面), and an icon that
        /// only repeats the group heading is decoration. Every symbol here ships
        /// in SF Symbols 2 or earlier, so none of them can come out as a blank
        /// tile on a set this build has not been tried against.
        var symbol: String {
            switch self {
            case .columns: return "square.grid.3x2"
            case .immersive: return "circle.lefthalf.filled"
            case .blur: return "camera.filters"
            case .counter: return "number.square"
            case .seek: return "goforward.10"
            case .autoplayVideo: return "play.rectangle"
            case .autoplayLive: return "livephoto"
            case .carousel: return "play.rectangle.on.rectangle"
            case .carouselSource: return "square.stack"
            case .carouselPick: return "target"
            case .carouselSlide: return "timer"
            case .carouselIdle: return "moon.zzz"
            case .carouselLandscape: return "aspectratio"
            case .carouselFit: return "arrow.up.left.and.arrow.down.right"
            case .prefetch: return "arrow.down.circle"
            case .clearCache: return "trash"
            case .server: return "server.rack"
            case .account: return "person.crop.circle"
            case .switchAccount: return "arrow.triangle.2.circlepath"
            case .signOut: return "rectangle.portrait.and.arrow.right"
            case .version: return "info.circle"
            case .build: return "hammer"
            }
        }

        /// Select opens a layer of choices instead of flipping the value.
        var isChoice: Bool {
            switch self {
            case .columns, .blur, .counter, .seek, .carouselSlide, .carouselIdle,
                 .carouselSource, .carouselPick, .carouselFit:
                return true
            default: return false
            }
        }

        /// Select opens a screen rather than flipping the value: the chevron is
        /// drawn for both a layer of choices and the sign-in screen.
        var opensScreen: Bool { isChoice || self == .switchAccount }

        /// Shown, but not focusable: a row that reports and cannot be changed. A
        /// focusable row that does nothing when pressed is a control that lies.
        var isReadOnly: Bool {
            switch self {
            case .server, .account, .version, .build: return true
            default: return false
            }
        }
    }

    /// Every group, in the order the screen draws them.
    ///
    /// 具体对象 only exists while 来源 names an object: a row that opens an empty
    /// list is a row that lies, and 全部/收藏/视频/实况 have no object to name.
    ///
    /// The group keeps its name 轮播 — every other screen and every comment in
    /// this app sends a person to 设置 → 轮播 → …, and renaming the section would
    /// make the slideshow's own empty state point at a heading that no longer
    /// exists. The interval row is therefore 幻灯片时长 and not just 时长: it says
    /// which clock it sets, and it cannot be mistaken for 闲置进入 two rows down.
    ///
    /// It sits after the pair that picks the photographs and before 闲置进入, so
    /// the three rows that answer "how long" are together.
    private var groups: [(title: String, rows: [Row])] {
        var carousel: [Row] = [.carousel, .carouselSource]
        if settings.carouselSource.needsPick { carousel.append(.carouselPick) }
        carousel += [.carouselSlide, .carouselIdle, .carouselLandscape, .carouselFit]
        return [
            ("外观", [.columns, .immersive, .blur]),
            ("浏览", [.counter, .seek]),
            ("播放", [.autoplayVideo, .autoplayLive]),
            ("轮播", carousel),
            ("加载", [.prefetch, .clearCache]),
            // 切换账号 sits above 退出登录: the reversible way out of this session
            // first, and the one that clears the keychain last.
            ("账户", [.server, .account, .switchAccount, .signOut]),
            // 服务器 lives in 账户, where a person looking for the address looks. Said
            // once: two rows with the same string on one page reads as a bug.
            ("关于", [.version, .build]),
        ]
    }

    var body: some View {
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("设置")
                        .font(TVTheme.listTitle)
                        .padding(.top, TVTheme.topPadding)
                        .padding(.leading, 22)
                        // A little wider than the gap under a group heading: the
                        // title is the section's name, not a label on the first
                        // group, and at 26 the two read as one block.
                        .padding(.bottom, 34)

                    ForEach(Array(groups.enumerated()), id: \.element.title) { index, group in
                        groupView(group)
                            // Only the first row of the first group needs this:
                            // a row further down already has the row above it.
                            .focusTopBand(anchors.currentTab,
                                          enabled: index == 0
                                              && focus == groups.first?.rows.first)
                    }
                }
                // A row on a 1648pt canvas leaves a person looking from a title at
                // one edge to its value at the other. 1040 is the widest column
                // that still reads as one line; the gutter is what takes it off
                // the window edge, and the system list has the same margin.
                .frame(maxWidth: 1040, alignment: .leading)
                .padding(.horizontal, TVTheme.gutter)
                .padding(.bottom, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Nothing behind the choice layer may take focus or a press.
            .disabled(choosing != nil)

            if choosing != nil {
                choiceLayer
                    // Read when the layer opens, and again when 来源 hands it on to
                    // 具体对象: the id changes, the list is refetched.
                    .task(id: choosing) {
                        guard choosing == .carouselPick else { return }
                        await loadPicks()
                    }
            }

            if let notice {
                VStack {
                    Text(notice)
                        .font(TVTheme.meta)
                        .padding(.horizontal, 20).padding(.vertical, 11)
                        .background(.black.opacity(0.6), in: .capsule)
                        .padding(.top, 44)
                    Spacer(minLength: 0)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: choosing != nil)
        .animation(.easeOut(duration: 0.2), value: notice)
        .task {
            account = SessionVault.load()?.account ?? "—"
        }
        .onChange(of: switching) { _, up in
            // The list is disabled while the sign-in screen is up, so nothing here
            // holds the highlight when it closes and the focus engine starts again
            // at the top of the screen — the tab bar. Same cause, same fix, as
            // `closeChoices`.
            guard !up else { return }
            DispatchQueue.main.async { focus = .switchAccount }
            // A switch may have signed a different account in, and the row above
            // read the keychain once, on appear.
            account = SessionVault.load()?.account ?? "—"
        }
    }

    // MARK: - One group

    /// A heading and its rows, with hairlines between the rows and nothing else.
    ///
    /// The heading is `small` and secondary on purpose: it names the group, it is
    /// not something to read from the sofa, and a heading set near the size of
    /// the rows it covers makes two competing columns of text. The 14pt gap under
    /// it is the smallest one that clears the focused row's platter — `.card`
    /// grows it a few points past the row's own frame, and a heading has
    /// descenders.
    private func groupView(_ group: (title: String, rows: [Row])) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(group.title)
                // Semibold at `small` rather than one step up the scale: a
                // heading at the row's size competes with the rows, and this one
                // has to survive three metres next to a 29pt title. Weight is the
                // cheap half of that legibility — it sharpens the letterforms
                // without growing the line.
                .font(TVTheme.small.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 22)
                .padding(.bottom, 14)

            ForEach(Array(group.rows.enumerated()), id: \.element) { index, row in
                if index > 0 { separator }
                rowView(row)
            }
        }
        // Space, not a card, is what separates groups: the group has to read as
        // one run of the same kind of thing without becoming a box again. 46 is
        // what makes the heading visibly nearer the rows under it than the group
        // above it — at 34 the two gaps measured the same on screen, and a
        // heading that floats between two groups names neither.
        .padding(.bottom, 46)
    }

    /// Only ever drawn inside a group. Between groups the space and the heading
    /// say it; a line there would draw the box this screen just got rid of.
    private var separator: some View {
        Rectangle()
            .fill(.white.opacity(0.08))
            .frame(height: 1)
            .padding(.horizontal, 22)
    }

    // MARK: - One row

    @ViewBuilder
    private func rowView(_ row: Row) -> some View {
        if row.isReadOnly {
            // A button with the focus taken out of it, not a bare label. The
            // `.card` style is what draws a row's plate, and a readonly row drawn
            // as plain text sat in a column of plates as if it had fallen out of
            // the list — 服务器地址 and 账号 are rows in the system's settings app
            // too; only the highlight is missing. `.focusable(false)` is what
            // keeps it out of the focus chain: `.disabled` draws no plate at all,
            // which is the one thing this row must not lose.
            Button {} label: {
                rowLabel(row)
            }
            .buttonStyle(.card)
            .focusable(false)
        } else {
            Button {
                activate(row)
            } label: {
                rowLabel(row)
                    // The whole width is the target, not the letters on it: on a
                    // remote, a press lands wherever the highlight is, and a row
                    // that highlights full width but only reacts in the middle is
                    // a dead strip at both ends.
                    .contentShape(.rect)
            }
            .buttonStyle(.card)
            .focused($focus, equals: row)
            .accessibilityLabel(Text("\(row.title)，\(value(row))"))
        }
    }

    private func rowLabel(_ row: Row) -> some View {
        HStack(spacing: 22) {
            symbolTile(row)
            Text(row.title)
                .font(TVTheme.body)
                .lineLimit(1)
            Spacer(minLength: 16)
            Text(value(row))
                .font(TVTheme.meta)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            // The chevron is the only hint that select opens something rather
            // than flipping what is already shown.
            if row.opensScreen {
                Image(systemName: "chevron.right")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The glyph in front of the title, in a rounded square of its own.
    ///
    /// Neutral rather than coloured. The system's settings app tints this tile
    /// per section, but this app has one colour — white on a dark canvas — and a
    /// tile that invented three others would be the only new colours on the
    /// screen (see `TVTheme`). The tile's job here is to give the row a left edge
    /// the eye can run down, and a wash of white does that without promising a
    /// colour code.
    private func symbolTile(_ row: Row) -> some View {
        Image(systemName: row.symbol)
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(.white.opacity(0.92))
            .frame(width: 46, height: 46)
            .background(.white.opacity(0.14), in: .rect(cornerRadius: TVTheme.rCard))
    }

    /// What the row says it is set to. Every value here comes from the model, so
    /// the row cannot claim something the app is not doing.
    private func value(_ row: Row) -> String {
        switch row {
        case .columns: return "\(settings.columns) 张"
        case .immersive: return Self.onOff(settings.immersiveBackdrop)
        case .blur: return settings.blurStrength.title
        case .counter: return settings.counterMode.title
        case .seek: return "\(settings.seekStep) 秒"
        case .autoplayVideo: return Self.onOff(settings.autoplayVideo)
        case .autoplayLive: return Self.onOff(settings.autoplayLive)
        case .carousel: return Self.onOff(settings.carouselEnabled)
        case .carouselSlide: return "\(settings.carouselSlideSeconds) 秒"
        case .carouselIdle: return "\(settings.carouselIdleMinutes) 分钟"
        case .carouselSource: return settings.carouselSource.title
        case .carouselPick: return pickTitle
        case .carouselLandscape: return Self.onOff(settings.carouselPrefersLandscape)
        case .carouselFit: return settings.carouselFit.title
        case .prefetch: return Self.onOff(settings.prefetchOriginals)
        case .clearCache:
            let bytes = RemoteImages.shared.loadedBytes
            return bytes == 0 ? "空" : ByteCountFormatter.string(fromByteCount: Int64(bytes),
                                                                 countStyle: .memory)
        case .server: return client.base.absoluteString
        case .account: return account
        case .switchAccount: return serverAddress
        case .signOut: return ""
        case .version:
            return Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        case .build:
            return Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        }
    }

    private static func onOff(_ on: Bool) -> String { on ? "开" : "关" }

    /// 当前服务器 as `host:port`, e.g. `<host>:<port>`.
    ///
    /// 服务器地址 above spells out the whole URL; this row says which server the
    /// screen it opens would leave, in the two fields that screen asks for. No
    /// host to read is answered with nothing rather than with a made-up one.
    private var serverAddress: String {
        guard let host = client.base.host, !host.isEmpty else { return "" }
        guard let port = client.base.port else { return host }
        return "\(host):\(port)"
    }

    /// What 具体对象 says it is set to. 未选择 is an honest state — 场景 selected and
    /// nothing picked yet shows an empty slideshow, not 全部.
    private var pickTitle: String {
        guard let pick = settings.carouselPick, pick.kind == settings.carouselSource else {
            return "未选择"
        }
        return pick.title
    }

    // MARK: - Presses

    private func activate(_ row: Row) {
        switch row {
        case .columns, .blur, .counter, .seek, .carouselSlide, .carouselIdle,
             .carouselSource, .carouselPick, .carouselFit:
            choosing = row
            barBlocked = true
            // Asked for in the pass after the layer exists: a request made in the
            // same update that creates it is dropped by the focus engine. The same
            // race, and the same fix, as the viewer's bar.
            DispatchQueue.main.async { choiceFocus = currentID(row) }

        case .immersive: settings.immersiveBackdrop.toggle()
        case .autoplayVideo: settings.autoplayVideo.toggle()
        case .autoplayLive: settings.autoplayLive.toggle()
        case .carousel: settings.carouselEnabled.toggle()
        case .carouselLandscape: settings.carouselPrefersLandscape.toggle()
        case .prefetch: settings.prefetchOriginals.toggle()

        case .clearCache:
            RemoteImages.shared.clear()
            // The blurred backdrops are made from those pictures, so leaving them
            // behind would be a 清除图片缓存 that did not clear the picture the
            // person is looking at.
            AmbientBlurStore.shared.clear()
            // The row's own value changes with it, so the banner is only saying
            // the press landed.
            show("已清除图片缓存")

        case .switchAccount:
            onSwitchAccount()

        case .signOut:
            onSignOut()

        case .server, .account, .version, .build:
            break
        }
    }

    private func show(_ text: String) {
        notice = text
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if notice == text { notice = nil }
        }
    }

    // MARK: - The choice layer

    private struct Option: Identifiable {
        let id: String
        let title: String
    }

    private func options(_ row: Row) -> [Option] {
        switch row {
        case .columns:
            return AppSettings.columnChoices.map { Option(id: "\($0)", title: "\($0) 张") }
        case .blur:
            return AppSettings.BlurStrength.allCases.map { Option(id: $0.rawValue, title: $0.title) }
        case .counter:
            return AppSettings.CounterMode.allCases.map { Option(id: $0.rawValue, title: $0.title) }
        case .seek:
            return AppSettings.seekChoices.map { Option(id: "\($0)", title: "\($0) 秒") }
        case .carouselSlide:
            return AppSettings.slideChoices.map { Option(id: "\($0)", title: "\($0) 秒") }
        case .carouselIdle:
            return AppSettings.idleChoices.map { Option(id: "\($0)", title: "\($0) 分钟") }
        case .carouselSource:
            return CarouselSourceKind.allCases.map { Option(id: $0.rawValue, title: $0.title) }
        case .carouselFit:
            return AppSettings.CarouselFit.allCases.map { Option(id: $0.rawValue, title: $0.title) }
        default:
            // 具体对象 has no fixed list: 22 scenes, 55 people and 72 albums come
            // from the server, and `pickChoices` draws them.
            return []
        }
    }

    /// Which option the row is currently on, as the same string the options use.
    private func currentID(_ row: Row) -> String {
        switch row {
        case .columns: return "\(settings.columns)"
        case .blur: return settings.blurStrength.rawValue
        case .counter: return settings.counterMode.rawValue
        case .seek: return "\(settings.seekStep)"
        case .carouselSlide: return "\(settings.carouselSlideSeconds)"
        case .carouselIdle: return "\(settings.carouselIdleMinutes)"
        case .carouselSource: return settings.carouselSource.rawValue
        case .carouselPick: return settings.carouselPick?.id ?? ""
        case .carouselFit: return settings.carouselFit.rawValue
        default: return ""
        }
    }

    private func apply(_ row: Row, _ id: String) {
        switch row {
        case .columns: settings.columns = Int(id) ?? settings.columns
        case .blur: settings.blurStrength = AppSettings.BlurStrength(rawValue: id) ?? settings.blurStrength
        case .counter: settings.counterMode = AppSettings.CounterMode(rawValue: id) ?? settings.counterMode
        case .seek: settings.seekStep = Int(id) ?? settings.seekStep
        case .carouselSlide: settings.carouselSlideSeconds = Int(id) ?? settings.carouselSlideSeconds
        case .carouselIdle: settings.carouselIdleMinutes = Int(id) ?? settings.carouselIdleMinutes
        case .carouselSource: switchSource(to: CarouselSourceKind(rawValue: id))
        case .carouselPick: applyPick(id)
        case .carouselFit: settings.carouselFit = AppSettings.CarouselFit(rawValue: id) ?? settings.carouselFit
        default: break
        }
    }

    /// 来源 changed, and two things follow from it.
    ///
    /// A pick of the old kind is not an answer for the new one, so it goes. And a
    /// source that names an object opens that object's list immediately: setting
    /// 场景 and leaving it there would be an empty slideshow with its answer one
    /// row below, which reads as "the carousel is broken".
    private func switchSource(to kind: CarouselSourceKind?) {
        guard let kind else { return }
        settings.carouselSource = kind
        if let pick = settings.carouselPick, pick.kind != kind {
            settings.carouselPick = nil
        }
        if kind.needsPick && settings.carouselPick == nil {
            choosing = .carouselPick
            barBlocked = true
        }
    }

    private func applyPick(_ id: String) {
        guard let pick = picks.first(where: { $0.id == id }) else { return }
        settings.carouselPick = pick
    }

    // MARK: - The object list

    /// Reads the objects the current source kind offers.
    ///
    /// 场景/人物/相册 is the only layer whose contents are a network answer, so it
    /// is the only one that can be slow, empty or refused. All three say so;
    /// none of them pretends the library has no albums.
    @MainActor
    private func loadPicks() async {
        let kind = settings.carouselSource
        guard kind.needsPick else { return }
        pickLoad = .loading
        picks = []
        do {
            let list = try await CarouselPick.options(for: kind, client: client)
            guard !Task.isCancelled else { return }
            picks = list
            pickLoad = .loaded
            focusPick(list)
        } catch {
            guard !Task.isCancelled else { return }
            pickLoad = .failed
            DispatchQueue.main.async { choiceFocus = Self.retryFocus }
        }
    }

    /// The highlight lands on the pick in force, or on the first row when there is
    /// none. Asynchronous for the same reason as every other focus hand-off here:
    /// a request made in the same update that creates the buttons is dropped.
    private func focusPick(_ list: [CarouselPick]) {
        let current = currentID(.carouselPick)
        let target = list.contains(where: { $0.id == current }) ? current : (list.first?.id ?? "")
        guard !target.isEmpty else { return }
        DispatchQueue.main.async { choiceFocus = target }
    }

    // MARK: - The layer

    /// One column of the panel's inside. Fixed, so a two-character mode and a
    /// twelve-character album name open the same sized panel instead of two
    /// differently shaped popovers on the same screen.
    private static let panelWidth: CGFloat = 400

    /// Room for the focus platter on all four sides: `.card` draws it outside the
    /// row's own frame, and a panel padded to the text would have it spill over
    /// the glass edge on the first and last row.
    private static let platterRoom: CGFloat = 40

    /// The panel over the list: a sheet of glass with the row's name on it, not a
    /// dialog. It keeps the same interaction the screen always had — one column,
    /// the current value checked, Menu gets out — but it is drawn the way tvOS
    /// draws a list of answers: heading small and secondary in the corner,
    /// options as full-width rows that light up, and nothing centred, because a
    /// centred heading with centred text under it is a web modal.
    private var choiceLayer: some View {
        ZStack {
            // Eats presses that land beside the panel, so nothing underneath reacts.
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture(perform: closeChoices)

            VStack(alignment: .leading, spacing: 14) {
                if let choosing {
                    Text(choosing.title)
                        .font(TVTheme.small)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 20)

                    if choosing == .carouselPick {
                        pickChoices
                    } else {
                        choiceList(choosing)
                    }
                }
            }
            .frame(width: Self.panelWidth)
            .padding(.horizontal, Self.platterRoom)
            .padding(.vertical, 34)
            .kinoGlass(TVTheme.rWindow)
        }
        .onExitCommand(perform: closeChoices)
    }

    /// The fixed rows: a handful of options, all of them drawn at once.
    private func choiceList(_ row: Row) -> some View {
        VStack(spacing: 6) {
            ForEach(options(row)) { option in
                Button {
                    apply(row, option.id)
                    // 来源 hands the layer on to 具体对象 when the new source names
                    // an object; closing here would take that list away before it
                    // is seen.
                    if self.choosing == .carouselPick { return }
                    closeChoices()
                } label: {
                    choiceLabel(option.title, current: option.id == currentID(row))
                }
                .buttonStyle(.card)
                .focused($choiceFocus, equals: option.id)
            }
        }
    }

    /// One option. The checkmark is always laid out and only drawn on the value in
    /// force, so nothing shifts sideways as the panel opens — and so the eye has
    /// one column of checks to scan instead of hunting for which row has one.
    private func choiceLabel(_ title: String, current: Bool,
                             trailing: String? = nil) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(TVTheme.body.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 12)
            if let trailing {
                Text(trailing)
                    .font(TVTheme.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            Image(systemName: "checkmark")
                .font(.system(size: 20, weight: .semibold))
                .opacity(current ? 1 : 0)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
    }

    /// 具体对象: 22 scenes, 55 people, 72 albums. A scrolling list rather than the
    /// fixed stack, because a panel taller than the screen is not a choice.
    @ViewBuilder
    private var pickChoices: some View {
        switch pickLoad {
        case .idle, .loading:
            VStack(spacing: 16) {
                ProgressView()
                Text("正在读取\(settings.carouselSource.title)…")
                    .font(TVTheme.meta)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 150)

        case .failed:
            VStack(spacing: 18) {
                Text("读取\(settings.carouselSource.title)列表失败")
                    .font(TVTheme.body)
                    .foregroundStyle(.secondary)
                Button {
                    Task { await loadPicks() }
                } label: {
                    Text("重试")
                        .font(TVTheme.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 62)
                }
                .buttonStyle(.card)
                .focused($choiceFocus, equals: Self.retryFocus)
            }
            .frame(maxWidth: .infinity)

        case .loaded:
            if picks.isEmpty {
                VStack(spacing: 14) {
                    Text("这个来源没有可选对象")
                        .font(TVTheme.body)
                        .foregroundStyle(.secondary)
                    Text("服务端返回了空列表")
                        .font(TVTheme.meta)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, minHeight: 170)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(picks) { pick in
                            Button {
                                settings.carouselPick = pick
                                closeChoices()
                            } label: {
                                choiceLabel(pick.title,
                                            current: pick.id == currentID(.carouselPick),
                                            trailing: "\(pick.count) 张")
                            }
                            .buttonStyle(.card)
                            .focused($choiceFocus, equals: pick.id)
                        }
                    }
                    .padding(.vertical, 4)
                }
                // Six rows and a sliver of the seventh: the list has to read as
                // scrollable, and the card style's platter needs the sides.
                .frame(height: 420)
            }
        }
    }

    private func closeChoices() {
        guard let row = choosing else { return }
        choiceFocus = nil
        choosing = nil
        barBlocked = false
        notice = nil
        // The list was disabled while the layer was up, so focus does not come
        // back on its own; without this the highlight is on nothing and the remote
        // looks dead.
        DispatchQueue.main.async { focus = row }
    }
}

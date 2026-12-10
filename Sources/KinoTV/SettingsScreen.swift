import SwiftUI

/// 设置: the handful of decisions this app leaves to its owner.
///
/// A list rather than a grid: a person reads these once, looks for the one they
/// remember, and leaves. Each row states its current value, so the screen answers
/// "what did I set this to" without opening anything. A row whose answer is one of
/// a handful of named things *is* the answer, drawn with the system's own picker;
/// select flips 开/关. There is no 应用 button, because a setting that needs
/// confirming is a form and this is a television.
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
/// The choices are the system's too, and that is the newest half of this screen.
/// The first version drew a glass panel over the list with the options in it, and
/// the panel had to be assembled by hand out of things the focus engine treats as
/// unrelated: the list behind it stayed on screen but had to be disabled, the tab
/// bar above it is a sibling rather than an ancestor and had to be closed by a
/// flag threaded down from `LibraryTabs`, and on the way out the highlight had to
/// be put back on the row — every one of those is a place where the engine's
/// fallback picks 照片, and the screen was observed to land back on the photos tab
/// after a choice. A `Picker` has none of that: the options live on the row, the
/// value is the selection, and nothing leaves the hierarchy, so there is nothing
/// to restore. 具体对象 is the one answer a row cannot hold (72 albums is not a
/// row) and it is a `.sheet`, which the system already focuses and dismisses; the
/// screen no longer owns any of that.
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

    @Environment(AppSettings.self) private var settings

    @FocusState private var focus: Row?
    /// The tab bar's name for this screen's up press. Settings has no focusable
    /// control of its own above the first row, so the band over that row points at
    /// the tab the person is on.
    private let anchors = FocusAnchors.shared
    /// 具体对象 list open. A sheet rather than a layer of this screen's own: the
    /// list is the one answer a row cannot hold, and a `.sheet` is the system's
    /// answer to that — it takes the focus, keeps the rest of the screen out of it,
    /// and gives the highlight back to the row that opened it without this file
    /// touching a `FocusState`. The old hand-built layer had to disable the list
    /// and the tab bar and then put the focus back itself; every one of those
    /// hand-offs is a moment the engine can pick 照片 instead.
    @State private var picking = false
    @State private var notice: String?
    /// Read from the keychain once, on appear: `SessionVault.load` is a SecItem
    /// call, not something to do while drawing a row.
    @State private var account = "—"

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

        /// Drawn as a `Picker` on the row itself: the answer is a short set of
        /// named things, so the row can hold all of them and focus never leaves it.
        ///
        /// 具体对象 is not in here even though it is a choice: 72 albums do not fit
        /// in a row, so it opens a `.sheet`.
        var isPicker: Bool {
            switch self {
            case .columns, .blur, .counter, .seek, .carouselSource, .carouselSlide,
                 .carouselIdle, .carouselFit:
                return true
            default: return false
            }
        }

        /// Select opens something rather than flipping the value. Only two kinds
        /// are left: the sheet of objects, and the sign-in screen.
        var opensScreen: Bool { self == .carouselPick || self == .switchAccount }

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
        // 具体对象. Presented by the system, so the list behind it, the tab bar
        // above it and the highlight on the way out are none of this file's
        // business.
        .sheet(isPresented: $picking) {
            // The list's own reading state lives with the list: it is opened and
            // closed, and nothing else on this screen has a network answer.
            PickSheet(client: client,
                      source: settings.carouselSource,
                      current: settings.carouselPick) { pick in
                settings.carouselPick = pick
                picking = false
            }
        }
        .animation(.easeOut(duration: 0.2), value: notice)
        .task {
            account = SessionVault.load()?.account ?? "—"
        }
        .onChange(of: switching) { _, up in
            // The list is disabled while the sign-in screen is up, so nothing here
            // holds the highlight when it closes and the focus engine starts again
            // at the top of the screen — the tab bar. Fixed here the same way the
            // viewer's and the carousel's hand-backs are: the flag and the focus
            // are set in two different passes.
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
        } else if row.isPicker {
            pickerRow(row)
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

    // MARK: - The rows that are their own answer

    /// A row whose answer is one of a handful of names: the names are on the row.
    ///
    /// This is the whole fix for "I changed a setting and the app went to 照片".
    /// The screen used to open a layer of choices over the list, which meant three
    /// hand-written focus hand-offs — disable the list, close the tab bar, put the
    /// highlight back on the way out — and the engine's fallback when any of them
    /// was one pass out of step is the nearest focusable thing, which is the tab
    /// bar, which is the first tab. A `Picker` removes the layer instead of
    /// managing it: the options are on the row, choosing one is a change of value
    /// and not a change of hierarchy, and the highlight never moves. It is also
    /// the control the system uses for exactly this on tvOS, so ← → stepping
    /// through the choices is the platform's gesture rather than one this file
    /// teaches.
    private func pickerRow(_ row: Row) -> some View {
        HStack(spacing: 22) {
            symbolTile(row)
            Text(row.title)
                .font(TVTheme.body)
                .lineLimit(1)
            Spacer(minLength: 24)
            picker(row)
        }
        .padding(.horizontal, 22)
        .frame(minHeight: 70)
        // The plate every row wears. It stays put: what lights up here is the
        // system's own segment, and a second highlight behind it would be this
        // file guessing at a focus it does not own. 0.11 is the `.card` style's
        // own rest plate, read off a screenshot: at 0.1 the picker rows were a
        // shade darker than the buttons above and below them.
        .background(.white.opacity(0.11), in: .rect(cornerRadius: TVTheme.rCard))
    }

    /// The control itself. Segmented rather than a menu: every set here is two to
    /// seven short names, so a person can see all the answers without leaving the
    /// row — and a menu would be a second layer to open and dismiss, which is the
    /// thing this screen is getting rid of.
    ///
    /// `Picker` rather than a row of buttons: a segmented control is one control
    /// with one value, so ← → step through the choices and the highlight does not
    /// have to be rebuilt between them.
    ///
    /// Each one is bound to `focus` under its row's name. A picker is not a button
    /// and has no `FocusState` of its own, but the binding still follows the
    /// segments — measured — and the band over the first row is enabled by exactly
    /// that name, so the up press out of 每行照片数 still lands on the tab the person
    /// is on instead of the tab that happens to sit above the leftmost segment.
    @ViewBuilder
    private func picker(_ row: Row) -> some View {
        switch row {
        case .columns:
            Picker(row.title, selection: bind({ settings.columns },
                                              { settings.columns = $0 })) {
                ForEach(AppSettings.columnChoices, id: \.self) { n in
                    Text("\(n) 张").tag(n)
                }
            }
            .pickerStyle(.segmented)
            .focused($focus, equals: row)

        case .blur:
            Picker(row.title, selection: bind({ settings.blurStrength },
                                              { settings.blurStrength = $0 })) {
                ForEach(AppSettings.BlurStrength.allCases) { strength in
                    Text(strength.title).tag(strength)
                }
            }
            .pickerStyle(.segmented)
            .focused($focus, equals: row)

        case .counter:
            Picker(row.title, selection: bind({ settings.counterMode },
                                              { settings.counterMode = $0 })) {
                ForEach(AppSettings.CounterMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .focused($focus, equals: row)

        case .seek:
            Picker(row.title, selection: bind({ settings.seekStep },
                                              { settings.seekStep = $0 })) {
                ForEach(AppSettings.seekChoices, id: \.self) { seconds in
                    Text("\(seconds) 秒").tag(seconds)
                }
            }
            .pickerStyle(.segmented)
            .focused($focus, equals: row)

        case .carouselSlide:
            Picker(row.title, selection: bind({ settings.carouselSlideSeconds },
                                              { settings.carouselSlideSeconds = $0 })) {
                ForEach(AppSettings.slideChoices, id: \.self) { seconds in
                    Text("\(seconds) 秒").tag(seconds)
                }
            }
            .pickerStyle(.segmented)
            .focused($focus, equals: row)

        case .carouselIdle:
            Picker(row.title, selection: bind({ settings.carouselIdleMinutes },
                                              { settings.carouselIdleMinutes = $0 })) {
                ForEach(AppSettings.idleChoices, id: \.self) { minutes in
                    Text("\(minutes) 分钟").tag(minutes)
                }
            }
            .pickerStyle(.segmented)
            .focused($focus, equals: row)

        case .carouselSource:
            // The widest set on the screen: seven names, all two characters, which
            // still fit inside a 1040pt row (measured on the 1080p simulator).
            // `switchSource` is where the object list follows from the value.
            Picker(row.title, selection: bind({ settings.carouselSource },
                                              { switchSource(to: $0) })) {
                ForEach(CarouselSourceKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .focused($focus, equals: row)

        case .carouselFit:
            Picker(row.title, selection: bind({ settings.carouselFit },
                                              { settings.carouselFit = $0 })) {
                ForEach(AppSettings.CarouselFit.allCases) { fit in
                    Text(fit.title).tag(fit)
                }
            }
            .pickerStyle(.segmented)
            .focused($focus, equals: row)

        case .immersive, .autoplayVideo, .autoplayLive, .carousel, .carouselPick,
             .carouselLandscape, .prefetch, .clearCache, .server, .account,
             .switchAccount, .signOut, .version, .build:
            EmptyView()
        }
    }

    /// A two-way binding over the settings model, written out because the model is
    /// a class in the environment rather than a `@State`: `@Bindable` would work
    /// too, but it needs a local copy of the environment in `body` and this says
    /// the one thing it does.
    private func bind<T>(_ get: @escaping () -> T,
                         _ set: @escaping (T) -> Void) -> Binding<T> {
        Binding(get: get, set: set)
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

    /// What the row says it is set to, in words.
    ///
    /// The picker rows do not draw this — their answer is on the row already, in
    /// the control that holds it, and a copy beside the title would be the same
    /// fact twice — but they are answered here too rather than left out: a value
    /// this file cannot name is a value it does not know, and that is a worse thing
    /// for the next reader than eight lines of text nothing draws.
    ///
    /// Every value here comes from the model, so the row cannot claim something
    /// the app is not doing.
    private func value(_ row: Row) -> String {
        switch row {
        case .columns: return "\(settings.columns) 张"
        case .blur: return settings.blurStrength.title
        case .counter: return settings.counterMode.title
        case .seek: return "\(settings.seekStep) 秒"
        case .carouselSlide: return "\(settings.carouselSlideSeconds) 秒"
        case .carouselIdle: return "\(settings.carouselIdleMinutes) 分钟"
        case .carouselSource: return settings.carouselSource.title
        case .carouselFit: return settings.carouselFit.title
        case .immersive: return Self.onOff(settings.immersiveBackdrop)
        case .autoplayVideo: return Self.onOff(settings.autoplayVideo)
        case .autoplayLive: return Self.onOff(settings.autoplayLive)
        case .carousel: return Self.onOff(settings.carouselEnabled)
        case .carouselPick: return pickTitle
        case .carouselLandscape: return Self.onOff(settings.carouselPrefersLandscape)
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

    /// The rows that do something rather than hold an answer. The picker rows are
    /// not here: their press is the system's, and the value goes into the model
    /// through the binding.
    private func activate(_ row: Row) {
        switch row {
        case .immersive: settings.immersiveBackdrop.toggle()
        case .autoplayVideo: settings.autoplayVideo.toggle()
        case .autoplayLive: settings.autoplayLive.toggle()
        case .carousel: settings.carouselEnabled.toggle()
        case .carouselLandscape: settings.carouselPrefersLandscape.toggle()
        case .prefetch: settings.prefetchOriginals.toggle()

        case .carouselPick:
            // Read again on every opening rather than once per launch: an album
            // added on another device between two visits is an answer this row can
            // still give.
            picking = true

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

        case .columns, .blur, .counter, .seek, .carouselSource, .carouselSlide,
             .carouselIdle, .carouselFit, .server, .account, .version, .build:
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

    // MARK: - 具体对象

    /// 来源 changed, and two things follow from it.
    ///
    /// A pick of the old kind is not an answer for the new one, so it goes. And a
    /// source that names an object opens that object's list immediately: setting
    /// 场景 and leaving it there would be an empty slideshow with its answer one
    /// row below, which reads as "the carousel is broken".
    ///
    /// Asked for in the next pass: the picker is still settling its own value, and
    /// a sheet presented from inside that update is dropped.
    private func switchSource(to kind: CarouselSourceKind?) {
        guard let kind else { return }
        settings.carouselSource = kind
        if let pick = settings.carouselPick, pick.kind != kind {
            settings.carouselPick = nil
        }
        guard kind.needsPick, settings.carouselPick == nil else { return }
        DispatchQueue.main.async { picking = true }
    }

    // MARK: - The sheet

    /// 具体对象: the one answer a row cannot hold, so it is a list on a sheet.
    ///
    /// A `.sheet` rather than a layer of the settings screen. The system dims what
    /// is behind it, keeps the focus inside it and hands the highlight back to the
    /// row that opened it — three things the old layer had to be told to do by
    /// hand, and the first of them is exactly what used to put the screen back on
    /// 照片.
    ///
    /// It owns its reading state because it is the only thing here that reads the
    /// network: 72 albums and 55 people are fetched once per opening, and a
    /// failure says so and offers 重试 rather than an empty list that reads as "you
    /// have no albums".
    private struct PickSheet: View {
        let client: FnOSClient
        let source: CarouselSourceKind
        /// The pick in force, so the list opens with the highlight on the answer
        /// already given rather than at the top.
        let current: CarouselPick?
        let onPick: (CarouselPick) -> Void

        @State private var picks: [CarouselPick] = []
        @State private var load: Load = .loading
        @FocusState private var focus: String?

        private enum Load: Equatable { case loading, loaded, failed }

        /// The focus id of the retry button. Not a pick id, so it cannot collide
        /// with one.
        private static let retryFocus = "retry"

        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text("具体对象")
                        .font(TVTheme.small)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 20)
                    Text(source.title)
                        .font(TVTheme.small)
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 20)

                switch load {
                case .loading:
                    VStack(spacing: 16) {
                        ProgressView()
                        Text("正在读取\(source.title)…")
                            .font(TVTheme.meta)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 220)

                case .failed:
                    VStack(spacing: 18) {
                        Text("读取\(source.title)列表失败")
                            .font(TVTheme.body)
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await read() }
                        } label: {
                            Text("重试")
                                .font(TVTheme.body.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 62)
                        }
                        .buttonStyle(.card)
                        .focused($focus, equals: Self.retryFocus)
                    }
                    .frame(maxWidth: .infinity, minHeight: 220)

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
                        .frame(maxWidth: .infinity, minHeight: 220)
                    } else {
                        ScrollView {
                            VStack(spacing: 6) {
                                ForEach(picks) { pick in
                                    Button {
                                        onPick(pick)
                                    } label: {
                                        label(pick.title,
                                              current: pick.id == current?.id,
                                              trailing: "\(pick.count) 张")
                                    }
                                    .buttonStyle(.card)
                                    .focused($focus, equals: pick.id)
                                }
                            }
                            .padding(.top, 8)
                            .padding(.bottom, 4)
                            // The card style's platter is drawn outside the row's
                            // own frame; without a margin here the first and last
                            // rows wear it over the sheet's rounded edge and it
                            // gets clipped.
                            .padding(.horizontal, 14)
                        }
                        // Eight rows and a sliver of the ninth: the list has to
                        // read as scrollable. A cap and not a height, so a library
                        // with two albums gets a small panel rather than a page of
                        // empty glass.
                        .frame(maxHeight: 560)
                    }
                }
            }
            // Room for the focus platter on all four sides: `.card` draws it
            // outside the row's own frame, and a sheet padded to the text would
            // have it spill over the glass edge on the first and last row.
            .padding(.horizontal, 40)
            .padding(.vertical, 34)
            .frame(width: 720)
            .task { await read() }
        }

        /// Reads the objects the current source kind offers. One call per opening,
        /// not a cache: an album added on another device between two visits is an
        /// answer this list can still give.
        @MainActor
        private func read() async {
            load = .loading
            picks = []
            do {
                let list = try await CarouselPick.options(for: source, client: client)
                guard !Task.isCancelled else { return }
                picks = list
                focusPick(list)
                load = .loaded
            } catch {
                guard !Task.isCancelled else { return }
                load = .failed
                DispatchQueue.main.async { focus = Self.retryFocus }
            }
        }

        /// The highlight lands on the pick in force, or on the top of the list when
        /// there is none. Asked for a pass after the rows exist: a request made in
        /// the update that creates them is dropped — the same race, and the same
        /// fix, as every other hand-off in this app.
        private func focusPick(_ list: [CarouselPick]) {
            let target = list.contains(where: { $0.id == current?.id })
                ? (current?.id ?? "")
                : (list.first?.id ?? "")
            guard !target.isEmpty else { return }
            DispatchQueue.main.async { focus = target }
        }

        /// One pick. The checkmark is always laid out and only drawn on the value in
        /// force, so nothing shifts sideways as the list fills — and so the eye has
        /// one column of checks to scan instead of hunting for which row has one.
        private func label(_ title: String, current: Bool,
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
    }
}

import SwiftUI

/// What the viewer was opened on. The root keeps this so the viewer can be drawn
/// over the whole screen, tab bar included.
struct ViewerRequest: Identifiable {
    let id = UUID()
    let photos: [Photo]
    let index: Int
    /// `12月7日 周一` for a day, an age for a growth album, nil for a flat list.
    let label: String?
    /// Which grid handed the viewer these photographs. Closing has to put the
    /// highlight back on the tile the person opened, and the timeline has a grid
    /// per day, so "the grid behind" is not answerable without this.
    var origin: String = ""
    /// Set when the run has neighbours to walk into: the timeline and a growth
    /// album do, a search result or a person's photographs do not.
    var extend: ViewerExtend?
    /// Opened from 回收站. The viewer's two actions become 还原 and 删除, both of
    /// which act on a photograph the library can no longer show: restoring it
    /// puts it back where it came from, deleting it is the second half of what
    /// 删除 in the library only ever means the first half of.
    var trash: Bool = false

    init(photos: [Photo], index: Int, label: String?, origin: String = "",
         extend: ViewerExtend? = nil, trash: Bool = false) {
        self.photos = photos
        self.index = index
        self.label = label
        self.origin = origin
        self.extend = extend
        self.trash = trash
    }
}

/// One drilled-in screen: an album, a person, one AI category, one media type.
///
/// The route is owned by the tab bar rather than by the tab that opened it, and
/// that is the whole fix for "I cannot get back out". Menu is answered by the
/// tab bar whenever nothing nearer claims it — and when the focus has been left
/// on the tab bar itself, which is exactly what happens after a push, the tab
/// bar is the *only* thing that can answer. A route kept inside the tab could
/// never be closed from there.
enum TVRoute: Equatable {
    case album(Album)
    case person(Person)
    case scene(SmartCategory)
    case mediaCategory(MediaCategory)

    /// The card or chip that opened it, named the same way the wall names its
    /// buttons, so closing can hand the highlight back to it.
    var originKey: String {
        switch self {
        case let .album(album): return "album\(album.albumId)"
        case let .person(person): return "person\(person.id)"
        case let .scene(scene): return "scene\(scene.id)"
        case let .mediaCategory(category): return "media\(category.id)"
        }
    }
}

/// The six places an Apple TV app is allowed to have. Everything the Mac has
/// in a sidebar is either one of these or a row inside one of them.
///
/// 搜索 was the seventh and it is gone again: a search box is a utility, not a
/// place in the library, so it is a button on the bar that slides a glass field
/// over whatever is on screen (`SearchOverlay`). A section of its own spent a
/// tab of muscle memory on something a person uses for ten seconds.
enum TVTab: String, CaseIterable, Identifiable {
    case photos, albums, people, categories, trash, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photos: return "照片"
        case .albums: return "相册"
        case .people: return "人物"
        case .categories: return "分类"
        case .trash: return "回收站"
        case .settings: return "设置"
        }
    }

    var symbol: String {
        switch self {
        case .photos: return "photo.on.rectangle.angled"
        case .albums: return "rectangle.stack"
        case .people: return "person.crop.circle"
        case .categories: return "square.grid.2x2"
        case .trash: return "trash"
        case .settings: return "gearshape"
        }
    }
}

/// The tab bar. One window, six sections, a search button at the end of the row,
/// and the viewer on top of all of it.
struct LibraryTabs: View {
    let client: FnOSClient
    let months: [MonthSection]
    let dayCount: Int
    /// True while a photograph is open over the tabs, so the slideshow does not
    /// start on top of someone who is looking at something.
    let viewerOpen: Bool
    let onOpen: (ViewerRequest) -> Void
    /// 设置 → 账户 → 退出登录. Owned by `RootView`, which is the only view that can
    /// take the library away and put the sign-in screen in its place.
    let onSignOut: () -> Void
    /// 设置 → 账户 → 切换账号 / 服务器, and whether that screen is up. Also owned by
    /// `RootView`: the sign-in screen covers the whole window, tab bar included,
    /// so it cannot live inside the tab that opens it.
    let switchingAccount: Bool
    let onSwitchAccount: () -> Void

    @Environment(TimelineStore.self) private var store
    @Environment(FocusRelay.self) private var relay
    @Environment(AppSettings.self) private var settings
    @Environment(FocusAmbience.self) private var ambience
    @State private var selection: TVTab = Self.startingTab
    @FocusState private var barFocus: TVTab?
    /// 搜索浮层开着没有. It is not a section: the bar keeps whatever section was
    /// on screen behind it, and closing the layer puts the person back there.
    @State private var searchOpen = Self.startsSearching
    /// The button's own focus. Separate from `barFocus` on purpose — nothing on
    /// the bar selects while the highlight is out here.
    @FocusState private var searchFocused: Bool
    /// Whether the search button is where the highlight last stood. The focus
    /// engine moves the highlight first and delivers the move command after, so
    /// by the time anything can ask `searchFocused` it is already false; this is
    /// the only record of where the press started. See `onChange(of: barFocus)`.
    @State private var leftFromSearch = false
    /// 这一屏上有没有一个浮层正在等人回答（设置的选择面板、回收站的提问）。
    ///
    /// 浮层开着的时候标签栏也要关掉，这是焦点那条老规矩的另一半：浮层原来只
    /// 关掉自己背后的内容，可它背后还不是整屏——标签栏是兄弟，照样能聚焦。于是
    /// 被关掉的那一行把焦点丢给焦点引擎，引擎就近挑中的是标签栏的第一个分区，
    /// 分区跟着换，表现就是"选完一项，背后的页面自己跳回照片"（模拟器实测）。
    /// 标签栏关掉之后，"浮层在时能聚焦的只有浮层"这句话才真的成立。
    @State private var barBlocked = false
    @State private var carousel = false
    /// Last time a remote button was seen. The slideshow enters after five
    /// minutes of it not moving.
    @State private var lastInput = Date()
    /// The one pushed screen. Owned here, not by the tab that opened it, so Menu
    /// can close it from anywhere on the screen — including from the tab bar,
    /// which is where the focus is left after a push. See `TVRoute`.
    @State private var route: TVRoute?

    /// The tab the app opens on. A verification aid, not a preference: a headless
    /// simulator run cannot steer a remote to the tab it wants to photograph, and
    /// `KINO_TAB=trash KINO_IDLE=100000` is what makes that deterministic.
    /// Debug builds only, like the `KINO_*` hooks on the Mac.
    private static var startingTab: TVTab {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if let raw = env["KINO_TAB"],
           let tab = TVTab(rawValue: raw) { return tab }
        #endif
        return .photos
    }

    /// 搜索浮层是不是一启动就开着.
    ///
    /// `KINO_SEARCH=婚礼` used to mean "start on the 搜索 tab": the tab is gone,
    /// so the same hook now means "start with the layer up", with the field
    /// prefilled by the layer itself. Debug builds only, the same idea as
    /// `KINO_TAB` — a headless run cannot steer a remote to the button.
    private static var startsSearching: Bool {
        #if DEBUG
        if let prefill = ProcessInfo.processInfo.environment["KINO_SEARCH"],
           !prefill.isEmpty { return true }
        #endif
        return false
    }

    /// How long the app waits before showing the slideshow: 设置 → 轮播 → 闲置进入.
    ///
    /// `KINO_IDLE` still wins, because that is a verification aid rather than a
    /// preference: `KINO_IDLE=100000` keeps the slideshow out of the way of a
    /// scripted run, and a small value makes the idle path testable without
    /// waiting five minutes.
    private var idleSeconds: TimeInterval {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["KINO_IDLE"],
           let seconds = TimeInterval(raw) { return seconds }
        #endif
        return TimeInterval(settings.carouselIdleMinutes * 60)
    }

    /// The bar the remote actually moves along.
    ///
    /// `TabView` looked native and cost a full-screen snapshot on every switch
    /// (see the comment on the content below). This is the same capsule, the
    /// same icons and labels, and the same rule that focusing a section switches
    /// to it; the only thing missing is the snapshot.
    ///
    /// 搜索 是这一行末尾的第七个停靠点，不是第七个分区：胶囊左对齐到内容边距
    /// （和它下面的网格同一列），按钮贴在右缘，两者都在同一条上边线里——所以
    /// 它读起来是"标签栏旁边的一个按钮"，而不是一个被拉长了的标签栏。
    private var tabBar: some View {
        // The sections are the page's title bar, so they sit on the window's
        // centre line the way the system apps put theirs; the search button
        // keeps the trailing corner and is layered rather than spaced, so it
        // cannot pull the title off centre.
        ZStack {
            sectionCapsule
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                searchButton
            }
        }
        // 见 `barBlocked`：浮层在的时候标签栏不能接焦点，否则被关掉的内容会把
        // 焦点甩给它，分区跟着换。
        .disabled(barBlocked)
        .padding(.horizontal, TVTheme.gutter)
        .padding(.top, 26)
        .padding(.bottom, 10)
    }

    /// The focus anchor of one tab. Content that has no focusable control of its
    /// own names the tab it belongs to, so "up" out of its first row lands on the
    /// tab the person is already in.
    static func tabKey(_ tab: TVTab) -> String { "tab:\(tab.rawValue)" }

    private var sectionCapsule: some View {
        HStack(spacing: 6) {
            ForEach(TVTab.allCases) { tab in
                // Hosted, so a focus guide can name the tab: a guide points at
                // views, and a SwiftUI button has none. The button keeps its own
                // focus, its selection and its scale.
                FocusAnchor(key: Self.tabKey(tab), size: nil, anchors: .shared) {
                    Button {
                        selection = tab
                    } label: {
                        Label(tab.title, systemImage: tab.symbol)
                            .font(.system(size: 21, weight: .medium))
                            .fixedSize()
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .foregroundStyle(selection == tab ? Color.black : Color.white.opacity(0.92))
                            .background(selection == tab ? Color.white : Color.clear, in: .capsule)
                            .scaleEffect(barFocus == tab ? 1.04 : 1)
                    }
                    .buttonStyle(.plain)
                    .focused($barFocus, equals: tab)
                    .accessibilityAddTraits(selection == tab ? [.isSelected] : [])
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(8)
        .kinoGlassCapsule()
        .animation(.easeOut(duration: 0.16), value: selection)
    }

    /// 搜索按钮：胶囊末尾的一枚玻璃圆钮。
    ///
    /// 它不参与选中态（白底黑字永远留在分区胶囊里），聚焦只放大一点、亮一层
    /// 薄白——按确认键不换分区，只把浮层滑出来。`.buttonStyle(.plain)` 不画
    /// 焦点板，所以这两样就是全部提示。
    private var searchButton: some View {
        Button {
            lastInput = Date()
            // 上一屏留下的焦点请求属于上一屏：浮层打开后不该被它拽走。
            relay.pending = nil
            searchOpen = true
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 23, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
                .frame(width: 44, height: 44)
                .background(searchFocused ? Color.white.opacity(0.22) : Color.clear,
                            in: .circle)
                .padding(9)
                .kinoGlassCapsule()
                .scaleEffect(searchFocused ? 1.06 : 1)
        }
        .buttonStyle(.plain)
        .focused($searchFocused)
        .animation(.easeOut(duration: 0.16), value: searchFocused)
        .accessibilityLabel(Text("搜索"))
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                tabBar
                // The six sections stay mounted so their scroll position, loaded
                // photos and focus history survive a switch. Only the selected one
                // is visible and interactive. This is deliberately not a `TabView`:
                // tvOS animates that by snapshotting the outgoing screen
                // (`_UITabBarTVTransitioner` + `CARenderServerSnapshot`), which cost
                // 200-240 ms per switch here and scales with the screen on a 4K
                // television. A plain crossfade does not snapshot anything.
                ZStack {
                    PhotosTab(client: client, months: months, dayCount: dayCount,
                              onOpen: onOpen,
                              showsCarousel: settings.carouselEnabled,
                              onCarousel: { carousel = true })
                        .tabPage(.photos, selection: selection)

                    AlbumsTab(client: client, route: $route, pop: pop, onOpen: onOpen)
                        .tabPage(.albums, selection: selection)

                    PeopleTab(client: client, route: $route, pop: pop, onOpen: onOpen)
                        .tabPage(.people, selection: selection)

                    CategoriesTab(client: client, route: $route, pop: pop, onOpen: onOpen)
                        .tabPage(.categories, selection: selection)

                    TrashTab(client: client, onOpen: onOpen, barBlocked: $barBlocked)
                        .tabPage(.trash, selection: selection)

                    // 设置 owns no layer any more: its answers are on the rows, and
                    // the one list (具体对象) is a sheet, which the system keeps the
                    // tab bar out of. The `barBlocked` flag below is 回收站's.
                    SettingsScreen(client: client, onSignOut: onSignOut,
                                   switching: switchingAccount,
                                   onSwitchAccount: onSwitchAccount)
                        .tabPage(.settings, selection: selection)

                }
            }
            // 浮层开着的时候整条标签栏和整个分区都不接按键. The layer draws the
            // field and the rows over what is already on screen, it does not
            // replace it, so anything left focusable underneath is invisible
            // focus: a press would land on a tab or a tile the person cannot see
            // — the same reason RootView disables this whole view under the
            // viewer.
            .disabled(searchOpen)
            .accessibilityHidden(searchOpen)

            if searchOpen {
                SearchOverlay(client: client,
                              onOpen: onOpen,
                              onClose: closeSearch)
                    // 盖住标签栏和内容，但留在查看器下面：查看器是 RootView 的
                    // 一层（zIndex 10），从结果里打开的照片在它上面，关掉照片
                    // 还得回到结果列表。
                    .zIndex(5)
            }
        }
        // A focused section is the selected section, the way the system bar
        // behaves. Select also switches, for a press that lands before focus.
        .onChange(of: barFocus) { _, tab in
            guard let tab else { return }
            // 从搜索按钮上下来：焦点引擎按几何距离挑中的是「设置」，但搜索不是
            // 第七个分区，路过它不该把屏幕换掉。所以焦点还给这一轮之前就已经
            // 在显示的那个分区——赋值放在下一轮，因为焦点引擎刚改过它。
            if leftFromSearch {
                leftFromSearch = false
                DispatchQueue.main.async { barFocus = selection }
                return
            }
            // 高亮走到哪个分区，就换到哪个分区——这就是系统标签栏的手感。
            // 被动焦点（内容被关掉时引擎就近抓到的第一个可聚焦物）不会走到这里：
            // 那种时候标签栏本身是关掉的，见 `barBlocked`。
            guard tab != selection else { return }
            selection = tab
        }
        .onChange(of: searchFocused) { _, focused in
            // 记下"焦点最后一站是搜索按钮"。焦点引擎先挪焦点、再派发命令，所以
            // 已经没有任何一处能在离开的那一刻还看见 `searchFocused == true`；
            // 这一笔就是唯一能说明来路的记录。
            if focused { leftFromSearch = true }
        }
        .onAppear {
            FocusAnchors.shared.currentTab = Self.tabKey(selection)
            // The remote has to start somewhere, and on a TV that is the bar —
            // unless the app opened straight into the search layer
            // (`KINO_SEARCH`), whose field takes the highlight instead.
            guard !searchOpen else { return }
            DispatchQueue.main.async { barFocus = selection }
        }
        .onChange(of: selection) { _, now in
            // The screens below land on this tab when they press up out of their
            // first row, so it has to follow the person between tabs.
            FocusAnchors.shared.currentTab = Self.tabKey(now)
        }
        // Any button counts as someone being there. These handlers do not
        // consume the press; the focus engine has already dealt with it.
        .onMoveCommand { _ in
            lastInput = Date()
            // A direction press means the person is steering. A focus request
            // nobody has taken yet belongs to the screen they just left, and
            // must not pull the highlight away later.
            relay.pending = nil
        }
        .onPlayPauseCommand { lastInput = Date() }
        .onExitCommand {
            lastInput = Date()
            // The one place Menu is answered for navigation, and it now answers
            // for two layers.
            //
            // 浮层：收起它、清掉输入（输入活在浮层里，浮层没了就没了），焦点交给
            // 打开它的那个按钮。它自己的 Menu 不另接一个处理器——这一层已经是它
            // 的祖先，两处都接会让一次按键既收浮层又顺手 pop 掉底下的详情页。
            //
            // 详情页：when the focus is inside a pushed screen its own handler
            // has already run and this is a no-op; when the focus was left on the
            // tab bar — which is what happens after a push — this is the only
            // handler that still sees the press. Before this existed, that press
            // was swallowed here and the screen looked frozen.
            if searchOpen {
                closeSearch()
            } else {
                pop()
            }
        }
        .onChange(of: selection, initial: true) { _, tab in
            // Changing sections is leaving the drill-down, not carrying it into
            // the next tab.
            route = nil
            // 设置 is the one tab a person reads instead of looking at pictures,
            // so the backdrop goes neutral there and back to the focused
            // photograph on every other tab. `initial` because the tab the app
            // launches on can already be 设置 (`KINO_TAB=settings`).
            ambience.suppressed = tab == .settings
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                // 搜索浮层开着也算有人在用电视：手离开遥控器五分钟时浮层不能
                // 被轮播顶掉，那会把正在输入的查询一起带走。
                guard !carousel, !viewerOpen, route == nil, !searchOpen,
                      settings.carouselEnabled else {
                    continue
                }
                if Date().timeIntervalSince(lastInput) > idleSeconds {
                    carousel = true
                }
            }
        }
        .fullScreenCover(isPresented: $carousel) {
            CarouselScreen(deck: CarouselDeck(store: store,
                                              source: settings.carouselSource,
                                              prefersLandscape: settings.carouselPrefersLandscape),
                           client: client) {
                carousel = false
                lastInput = Date()
                // The slideshow can be entered by the idle timer rather than by
                // a press, so the only honest place to hand the focus back to is
                // the control that starts it.
                relay.focus(.control("shortcut:carousel"))
            }
        }
    }

    /// Closes the pushed screen and puts the highlight back on the card or chip
    /// that opened it.
    private func pop() {
        guard let route else { return }
        relay.focus(.control(route.originKey))
        self.route = nil
    }

    /// Menu 在搜索浮层上：收起它，焦点交回打开它的那枚按钮.
    ///
    /// 查询不用在这里清：输入活在 `SearchOverlay` 的 `@State` 里，浮层从屏幕上
    /// 拿掉，下一次打开就是从提示语开始的一张白纸。`KINO_SEARCH` 的预填也还只
    /// 跑一次——那个标记在浮层里，浮层被销毁、标记不会。
    private func closeSearch() {
        guard searchOpen else { return }
        searchOpen = false
        // 下一轮再给焦点：浮层连同它的键盘在这一轮消失，同一轮里赋值会被焦点
        // 引擎丢掉，落点变成"最上面第一个可聚焦的东西"。
        DispatchQueue.main.async { searchFocused = true }
    }
}

// MARK: - 照片

/// The timeline, and one control in its header.
///
/// This tab used to open with a row of six shortcuts — 轮播, 收藏, 视频, 实况,
/// RAW, 截图 — between the title and the first photograph. They cost a third of
/// the screen before a single picture appeared, and the tab bar plus the 分类 tab
/// already reach nearly all of them. The row is gone: 轮播 stays here as an icon
/// in the header's corner (it is the one of the six with no other home), and the
/// rest are the filter rail's business.
private struct PhotosTab: View {
    let client: FnOSClient
    let months: [MonthSection]
    let dayCount: Int
    let onOpen: (ViewerRequest) -> Void
    /// False while 设置 → 轮播 → 轮播 is off: no idle entry, no header entry.
    let showsCarousel: Bool
    let onCarousel: () -> Void

    @Environment(TimelineStore.self) private var store

    var body: some View {
        TimelineScreen(
            months: months,
            client: client,
            dayCount: dayCount,
            trailing: showsCarousel
                ? AnyView(HeaderButton(symbol: "play.rectangle.on.rectangle", label: "轮播",
                                       key: "shortcut:carousel", action: onCarousel))
                : nil,
            onOpen: { photos, index, day in
                // A walker, not a captured day: the viewer slides from one
                // day into the next and has to remember where it is.
                let walker = DayWalker(day: day, store: store)
                onOpen(ViewerRequest(photos: photos, index: index, label: day.title,
                                     origin: TimelineScreen.group(for: day),
                                     extend: { direction in await walker.step(direction) }))
            },
            onOpenRun: { photos, index in
                // A narrowed run has no day to walk into: every day it holds
                // came back in one request, so the run is its own page list
                // and the viewer slides through all of it.
                onOpen(ViewerRequest(photos: photos, index: index, label: nil,
                                     origin: TimelineScreen.narrowedGroup))
            }
        )
    }
}

// MARK: - 相册

private struct AlbumsTab: View {
    let client: FnOSClient
    /// The pushed screen, owned by the tab bar.
    @Binding var route: TVRoute?
    let pop: () -> Void
    let onOpen: (ViewerRequest) -> Void

    @State private var own: [Album] = []
    @State private var shared: [Album] = []
    @State private var loaded = false

    private var opened: Album? {
        if case let .album(album) = route { return album }
        return nil
    }

    var body: some View {
        ScreenDeck(isShowingDetail: opened != nil, onBack: pop) {
            ScrollView {
                VStack(alignment: .leading, spacing: TVTheme.sectionGap) {
                    SectionHeader(title: "相册", subtitle: own.isEmpty ? nil : "\(own.count) 个")
                        .padding(.top, 28)

                    // Shared albums get a row of their own at the top instead of a
                    // sixth tab: they are albums, just not mine.
                    if !shared.isEmpty {
                        VStack(alignment: .leading, spacing: 18) {
                            Text("收到的共享")
                                .font(TVTheme.title)
                                .foregroundStyle(.secondary)
                            CoverWall(items: shared, keyPrefix: "album",
                                      action: { route = .album($0) }) { album, width in
                                CoverCard(coverPath: album.posterUrl, client: client,
                                          title: album.name,
                                          subtitle: album.ownerName.map { "来自 \($0)" }
                                              ?? "\(album.count) 项",
                                          placeholderSymbol: "photo.on.rectangle",
                                          size: width)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 18) {
                        if !shared.isEmpty {
                            Text("我的相册").font(TVTheme.title).foregroundStyle(.secondary)
                        }
                        if own.isEmpty && loaded {
                            Text("还没有相册").font(TVTheme.body).foregroundStyle(.tertiary)
                        }
                        CoverWall(items: own, keyPrefix: "album",
                                  action: { route = .album($0) }) { album, width in
                            CoverCard(coverPath: album.posterUrl, client: client,
                                      title: album.name,
                                      subtitle: "\(album.count) 项",
                                      placeholderSymbol: "photo.on.rectangle",
                                      size: width)
                                .overlay(alignment: .topLeading) {
                                    if album.isBabyAlbum {
                                        Text("成长")
                                            .font(TVTheme.meta)
                                            .padding(.horizontal, 10).padding(.vertical, 5)
                                            .background(.black.opacity(0.5), in: .capsule)
                                            .padding(10)
                                    }
                                }
                        }
                    }
                }
                .padding(.horizontal, TVTheme.gutter)
                .padding(.bottom, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } detail: {
            if let album = opened {
                AlbumScreen(album: album, client: client, onOpen: onOpen, onBack: pop)
            }
        }
        .task {
            if let page = try? await client.albums() { own = page.list ?? [] }
            if let grants = try? await client.grants() { shared = grants.list ?? [] }
            loaded = true
            #if DEBUG
            // Verification aid: open one album by name at launch, so a pushed
            // screen can be looked at without steering a remote through the
            // wall. Debug builds only, the same idea as KINO_SECTION on the Mac.
            if let wanted = ProcessInfo.processInfo.environment["KINO_ALBUM"],
               let match = (own + shared).first(where: { $0.name == wanted }) {
                route = .album(match)
            }
            #endif
        }
    }
}

private struct AlbumScreen: View {
    let album: Album
    let client: FnOSClient
    let onOpen: (ViewerRequest) -> Void
    var onBack: (() -> Void)?
    @State private var photos: [Photo] = []
    @State private var loaded = false

    @Environment(TimelineStore.self) private var store

    var body: some View {
        Group {
            if album.isBabyAlbum {
                // A growth album is the only album with a timeline of its own,
                // and the only one whose days carry an age.
                GrowthAlbumScreen(album: album, client: client, onOpen: onOpen, onBack: onBack)
            } else {
                PhotoListScreen(
                    title: album.name,
                    subtitle: photos.isEmpty ? nil : "\(photos.count) 项",
                    photos: photos,
                    client: client,
                    group: "album:\(album.albumId)",
                    onOpen: { list, index in
                        onOpen(ViewerRequest(photos: list, index: index, label: nil,
                                             origin: "album:\(album.albumId)"))
                    },
                    loading: !loaded,
                    onBack: onBack
                )
                .task(id: store.generation) {
                    // `gallery/getList?album_id` would return the whole library
                    // for someone else's album; this one really scopes.
                    if let page = try? await client.albumPhotos(albumId: album.albumId) {
                        photos = page.list ?? []
                    }
                    loaded = true
                }
            }
        }
    }
}

// MARK: - 人物

private struct PeopleTab: View {
    let client: FnOSClient
    /// The pushed screen, owned by the tab bar.
    @Binding var route: TVRoute?
    let pop: () -> Void
    let onOpen: (ViewerRequest) -> Void

    @State private var people: [Person] = []
    @State private var loaded = false

    private var opened: Person? {
        if case let .person(person) = route { return person }
        return nil
    }

    var body: some View {
        ScreenDeck(isShowingDetail: opened != nil, onBack: pop) {
            ScrollView {
                VStack(alignment: .leading, spacing: TVTheme.sectionGap) {
                    SectionHeader(title: "人物", subtitle: people.isEmpty ? nil : "\(people.count) 人")
                        .padding(.top, 28)

                    if people.isEmpty && loaded {
                        Text("还没有识别出人物").font(TVTheme.body).foregroundStyle(.tertiary)
                    }

                    CoverWall(items: people, keyPrefix: "person",
                              action: { route = .person($0) }) { person, width in
                        CoverCard(coverPath: person.coverPath, client: client,
                                  title: person.displayName,
                                  subtitle: "\(person.count) 张",
                                  placeholderSymbol: "person.crop.square",
                                  size: width)
                    }
                }
                .padding(.horizontal, TVTheme.gutter)
                .padding(.bottom, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } detail: {
            if let person = opened {
                PersonScreen(person: person, client: client, onOpen: onOpen, onBack: pop)
            }
        }
        .task {
            if let page = try? await client.people() { people = page.list ?? [] }
            loaded = true
        }
    }
}

private struct PersonScreen: View {
    let person: Person
    let client: FnOSClient
    let onOpen: (ViewerRequest) -> Void
    var onBack: (() -> Void)?
    @State private var photos: [Photo] = []
    @State private var loaded = false

    @Environment(TimelineStore.self) private var store

    var body: some View {
        PhotoListScreen(
            title: person.displayName,
            subtitle: photos.isEmpty ? nil : "\(photos.count) 张",
            photos: photos,
            client: client,
            group: "person:\(person.id)",
            onOpen: { list, index in
                onOpen(ViewerRequest(photos: list, index: index, label: nil,
                                     origin: "person:\(person.id)"))
            },
            loading: !loaded,
            onBack: onBack
        )
        .task(id: store.generation) {
            if let page = try? await client.personPhotos(personId: person.id) {
                photos = page.list ?? []
            }
            loaded = true
        }
    }
}

// MARK: - 分类

/// Two tiers, the way the server has them: scenes and records are AI categories
/// (a name that gets searched as a keyword), media types are real filters.
private struct CategoriesTab: View {
    let client: FnOSClient
    /// The pushed screen, owned by the tab bar.
    @Binding var route: TVRoute?
    let pop: () -> Void
    let onOpen: (ViewerRequest) -> Void

    @State private var scenes: [SmartCategory] = []
    @State private var infos: [SmartCategory] = []
    @State private var media: [MediaCategory] = []

    /// What the 媒体类型 row is showing. Loading, empty and failed are three
    /// different screens and only one of them can be true, so they are one value
    /// rather than three flags that can disagree.
    private enum MediaPhase: Equatable {
        /// The request has not answered yet.
        case loading
        /// The server answered with rows.
        case ready
        /// The server answered with nothing.
        case empty
        /// The request threw.
        case failed
    }

    @State private var mediaPhase: MediaPhase = .loading

    private var openedScene: SmartCategory? {
        if case let .scene(scene) = route { return scene }
        return nil
    }

    private var openedMedia: MediaCategory? {
        if case let .mediaCategory(category) = route { return category }
        return nil
    }

    var body: some View {
        ScreenDeck(isShowingDetail: openedScene != nil || openedMedia != nil,
                   onBack: pop) {
            ScrollView {
                VStack(alignment: .leading, spacing: TVTheme.sectionGap) {
                    SectionHeader(title: "分类").padding(.top, 28)

                    VStack(alignment: .leading, spacing: 18) {
                        Text("智能分类").font(TVTheme.title).foregroundStyle(.secondary)
                        CoverWall(items: scenes, keyPrefix: "scene",
                                  action: { route = .scene($0) }) { scene, width in
                            CoverCard(coverPath: scene.coverPath, client: client,
                                      title: scene.displayName,
                                      subtitle: "\(scene.count) 张",
                                      placeholderSymbol: "square.grid.2x2",
                                      size: width)
                        }
                        CoverWall(items: infos, keyPrefix: "scene",
                                  action: { route = .scene($0) }) { info, width in
                            CoverCard(coverPath: info.coverPath, client: client,
                                      title: info.displayName,
                                      subtitle: "\(info.count) 张",
                                      placeholderSymbol: "square.grid.2x2",
                                      size: width)
                        }
                    }

                    // The heading stays in every phase, and the row under it
                    // always paints something. It used to be a heading over a
                    // wall of zero cards whenever the fetch came back empty —
                    // no card, nothing focusable, no way to ask again — and from
                    // the remote the row was simply gone. Verified: with the list
                    // forced empty, down from the last 智能分类 card moved
                    // nowhere and the accessibility tree held 媒体类型 with no
                    // media button under it.
                    VStack(alignment: .leading, spacing: 18) {
                        Text("媒体类型").font(TVTheme.title).foregroundStyle(.secondary)
                        switch mediaPhase {
                        case .ready:
                            CoverWall(items: media, keyPrefix: "media",
                                      action: { route = .mediaCategory($0) }) { category, width in
                                CategoryNameCard(title: category.displayName,
                                                 subtitle: "\(category.count) 张",
                                                 size: width)
                            }
                        case .loading:
                            HStack(spacing: 14) {
                                ProgressView()
                                Text("正在读取媒体类型…")
                                    .font(TVTheme.meta)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(minHeight: 52)
                        case .empty, .failed:
                            HStack(spacing: 18) {
                                Text(mediaPhase == .failed ? "媒体类型读取失败" : "服务器没有返回媒体类型")
                                    .font(TVTheme.meta)
                                    .foregroundStyle(.secondary)
                                // A focusable way to ask again. Without it the
                                // row is a dead end for the remote even once it
                                // has something to say.
                                Button {
                                    Task { await loadMedia() }
                                } label: {
                                    Label("重试", systemImage: "arrow.clockwise")
                                        .font(TVTheme.meta)
                                        .padding(.horizontal, 6)
                                        .frame(minWidth: 132, minHeight: 52)
                                }
                                .buttonStyle(.card)
                                .accessibilityLabel(Text("重新读取媒体类型"))
                            }
                        }
                    }
                }
                .padding(.horizontal, TVTheme.gutter)
                .padding(.bottom, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } detail: {
            if let scene = openedScene {
                SceneScreen(scene: scene, client: client, onOpen: onOpen, onBack: pop)
            } else if let category = openedMedia {
                MediaScreen(category: category, client: client, onOpen: onOpen, onBack: pop)
            }
        }
        // One task per request rather than one chain. The three used to be
        // awaited in sequence with the media row last, so the row could not fill
        // in until both AI category lists had arrived; a request that is slow,
        // cancelled or failing on its own is now only its own row's problem.
        .task { await loadMedia() }
        .task {
            if let page = try? await client.smartCategories("scene") { scenes = page.list ?? [] }
        }
        .task {
            if let page = try? await client.smartCategories("information") { infos = page.list ?? [] }
        }
    }

    private func loadMedia() async {
        mediaPhase = .loading
        do {
            let list = try await client.mediaCategories()
            media = list
            mediaPhase = list.isEmpty ? .empty : .ready
        } catch {
            media = []
            mediaPhase = .failed
        }
    }
}

/// A media type has no cover photograph on the server, so the card carries the
/// name instead of an image.
private struct CategoryNameCard: View {
    let title: String
    let subtitle: String
    /// The column's width, handed down by the wall, so these cards line up with
    /// the album and people walls beside them.
    var size: CGFloat = TVTheme.tile

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: TVTheme.rTile)
                    .fill(.quaternary.opacity(0.18))
                Text(title).font(TVTheme.title)
            }
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: TVTheme.rTile))

            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(TVTheme.body.weight(.medium))
                Text(subtitle).font(TVTheme.meta).foregroundStyle(.secondary)
            }
            .frame(width: size, alignment: .leading)
        }
        .padding(.bottom, 8)
    }
}

private struct SceneScreen: View {
    let scene: SmartCategory
    let client: FnOSClient
    let onOpen: (ViewerRequest) -> Void
    var onBack: (() -> Void)?
    @State private var photos: [Photo] = []
    @State private var loaded = false

    @Environment(TimelineStore.self) private var store

    var body: some View {
        PhotoListScreen(
            title: scene.displayName,
            subtitle: photos.isEmpty ? "AI 搜索" : "\(photos.count) 张",
            photos: photos,
            client: client,
            group: "scene:\(scene.id)",
            onOpen: { list, index in
                onOpen(ViewerRequest(photos: list, index: index, label: nil,
                                     origin: "scene:\(scene.id)"))
            },
            loading: !loaded,
            onBack: onBack
        )
        .task(id: store.generation) {
            // A scene is not a filter: the web app throws the category name at
            // the AI search endpoint as a keyword, and so do we.
            if let page = try? await client.magicSearch(scene.displayName) {
                photos = page.list ?? []
            }
            loaded = true
        }
    }
}

private struct MediaScreen: View {
    let category: MediaCategory
    let client: FnOSClient
    let onOpen: (ViewerRequest) -> Void
    var onBack: (() -> Void)?

    var body: some View {
        MediaTypeScreen(title: category.displayName,
                        token: category.fileTypeToken,
                        client: client,
                        group: "category:\(category.id)",
                        onOpen: { list, index in
                            onOpen(ViewerRequest(photos: list, index: index, label: nil,
                                                 origin: "category:\(category.id)"))
                        },
                        onBack: onBack)
    }
}

private extension View {
    /// One section of the custom tab container: mounted, but only the selected
    /// one is visible, interactive and exposed to accessibility.
    func tabPage(_ tab: TVTab, selection: TVTab) -> some View {
        self
            .opacity(selection == tab ? 1 : 0)
            .allowsHitTesting(selection == tab)
            .disabled(selection != tab)
            .accessibilityHidden(selection != tab)
    }
}

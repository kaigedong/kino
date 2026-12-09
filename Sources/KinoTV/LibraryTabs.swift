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

    init(photos: [Photo], index: Int, label: String?, origin: String = "",
         extend: ViewerExtend? = nil) {
        self.photos = photos
        self.index = index
        self.label = label
        self.origin = origin
        self.extend = extend
    }
}

/// One drilled-in screen: an album, a person, one AI category, one media type,
/// or the favourites.
///
/// The route is owned by the tab bar rather than by the tab that opened it, and
/// that is the whole fix for "I cannot get back out". Menu is answered by the
/// tab bar whenever nothing nearer claims it — and when the focus has been left
/// on the tab bar itself, which is exactly what happens after a push, the tab
/// bar is the *only* thing that can answer. A route kept inside the tab could
/// never be closed from there.
enum TVRoute: Equatable {
    case favorites
    case mediaType(token: String, title: String)
    case album(Album)
    case person(Person)
    case scene(SmartCategory)
    case mediaCategory(MediaCategory)

    /// The card or chip that opened it, named the same way the wall names its
    /// buttons, so closing can hand the highlight back to it.
    var originKey: String {
        switch self {
        case .favorites: return "shortcut:favorites"
        case let .mediaType(token, _): return "shortcut:\(token)"
        case let .album(album): return "album\(album.albumId)"
        case let .person(person): return "person\(person.id)"
        case let .scene(scene): return "scene\(scene.id)"
        case let .mediaCategory(category): return "media\(category.id)"
        }
    }
}

/// The seven places an Apple TV app is allowed to have. Everything the Mac has
/// in a sidebar is either one of these or a row inside one of them.
///
/// 设置 was last while there were six. 搜索 joins it at the end: a search box is
/// a utility rather than a place in the library, and appending it keeps every
/// existing section where the remote already expects it — six tabs in the bar
/// were muscle memory before this one existed.
enum TVTab: String, CaseIterable, Identifiable {
    case photos, albums, people, categories, trash, settings, search

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photos: return "照片"
        case .albums: return "相册"
        case .people: return "人物"
        case .categories: return "分类"
        case .trash: return "回收站"
        case .settings: return "设置"
        case .search: return "搜索"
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
        case .search: return "magnifyingglass"
        }
    }
}

/// The tab bar. One window, seven sections, and the viewer on top of all of it.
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
        // A prefilled search is only useful on the search tab, so asking for one
        // is also asking for the tab. Verified: `KINO_SEARCH=婚礼` alone lands on
        // 搜索 with the query running.
        if let prefilled = env["KINO_SEARCH"], !prefilled.isEmpty { return .search }
        #endif
        return .photos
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

    var body: some View {
        TabView(selection: $selection) {
            PhotosTab(client: client, months: months, dayCount: dayCount,
                      route: $route, pop: pop, onOpen: onOpen,
                      // 轮播 开/关. Off takes the entry away as well as the idle
                      // entry: the blue 轮播 chip row is a shortcut to a switched
                      // off feature, and a control that opens something the person
                      // just turned off is a dead control.
                      showsCarousel: settings.carouselEnabled,
                      onCarousel: { carousel = true })
                .tabItem { Label(TVTab.photos.title, systemImage: TVTab.photos.symbol) }
                .tag(TVTab.photos)

            AlbumsTab(client: client, route: $route, pop: pop, onOpen: onOpen)
                .tabItem { Label(TVTab.albums.title, systemImage: TVTab.albums.symbol) }
                .tag(TVTab.albums)

            PeopleTab(client: client, route: $route, pop: pop, onOpen: onOpen)
                .tabItem { Label(TVTab.people.title, systemImage: TVTab.people.symbol) }
                .tag(TVTab.people)

            CategoriesTab(client: client, route: $route, pop: pop, onOpen: onOpen)
                .tabItem { Label(TVTab.categories.title, systemImage: TVTab.categories.symbol) }
                .tag(TVTab.categories)

            TrashTab(client: client, onOpen: onOpen)
                .tabItem { Label(TVTab.trash.title, systemImage: TVTab.trash.symbol) }
                .tag(TVTab.trash)

            SettingsScreen(client: client, onSignOut: onSignOut,
                           switching: switchingAccount,
                           onSwitchAccount: onSwitchAccount)
                .tabItem { Label(TVTab.settings.title, systemImage: TVTab.settings.symbol) }
                .tag(TVTab.settings)

            SearchScreen(client: client,
                         onOpen: onOpen,
                         // Menu on the 搜索 tab. The screen clears the field and
                         // asks for this; the section belongs to the tab bar, so
                         // this is the only place that can move it.
                         onExit: { selection = .photos })
                .tabItem { Label(TVTab.search.title, systemImage: TVTab.search.symbol) }
                .tag(TVTab.search)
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
            // The one place Menu is answered for navigation. When the focus is
            // inside a pushed screen its own handler has already run and this is
            // a no-op; when the focus was left on the tab bar — which is what
            // happens after a push — this is the only handler that still sees
            // the press. Before this existed, that press was swallowed here and
            // the screen looked frozen.
            pop()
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
                guard !carousel, !viewerOpen, route == nil, settings.carouselEnabled else {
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
    /// The pushed screen, owned by the tab bar.
    @Binding var route: TVRoute?
    let pop: () -> Void
    let onOpen: (ViewerRequest) -> Void
    /// False while 设置 → 轮播 → 轮播 is off: no idle entry, no header entry.
    let showsCarousel: Bool
    let onCarousel: () -> Void

    @Environment(TimelineStore.self) private var store

    /// Only this tab's routes are this tab's business; a route pushed by another
    /// tab leaves the timeline on screen.
    private var showingDetail: Bool {
        switch route {
        case .favorites, .mediaType: return true
        default: return false
        }
    }

    var body: some View {
        ScreenDeck(isShowingDetail: showingDetail, onBack: pop) {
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
        } detail: {
            switch route {
            case .favorites:
                FavoritesScreen(client: client, pop: pop, onOpen: onOpen)
            case let .mediaType(token, title):
                MediaTypeScreen(title: title, token: token, client: client,
                                group: "media:\(token)",
                                onOpen: { list, index in
                                    onOpen(ViewerRequest(photos: list, index: index, label: nil,
                                                         origin: "media:\(token)"))
                                },
                                onBack: pop)
            default:
                EmptyView()
            }
        }
    }
}

private struct FavoritesScreen: View {
    let client: FnOSClient
    let pop: () -> Void
    let onOpen: (ViewerRequest) -> Void
    @State private var photos: [Photo] = []
    @State private var loaded = false

    /// A write in the viewer refreshes the library instead of reloading it, so
    /// this list has to notice the refresh: without `generation` in the id, a
    /// photograph taken out of 收藏 in the viewer stayed in the list behind it.
    @Environment(TimelineStore.self) private var store

    private static let group = "favorites"

    var body: some View {
        PhotoListScreen(
            title: "收藏",
            subtitle: photos.isEmpty ? nil : "\(photos.count) 张",
            photos: photos,
            client: client,
            group: Self.group,
            onOpen: { list, index in
                onOpen(ViewerRequest(photos: list, index: index, label: nil,
                                     origin: Self.group))
            },
            loading: !loaded,
            emptyText: "还没有收藏的照片",
            onBack: pop
        )
        .task(id: store.generation) {
            if let page = try? await client.gallery(limit: 500, favoritesOnly: true) {
                photos = page.list ?? []
            }
            loaded = true
        }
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

// MARK: - 回收站

private struct TrashTab: View {
    let client: FnOSClient
    let onOpen: (ViewerRequest) -> Void

    @Environment(AppSettings.self) private var settings

    @State private var photos: [Photo] = []
    @State private var gridWidth: CGFloat = 0
    @State private var question: ConfirmLayer.Question?
    @State private var pendingAction: (() -> Void)?
    @State private var notice: String?
    /// True from the press on 清空 until the bin has actually drained. The server
    /// deletes in the background, so this lasts a few seconds: the screen has to
    /// say so, or a press that worked looks like a press that was ignored.
    @State private var clearing = false
    /// Where the question came from, so dismissing it puts the highlight back on
    /// the thing that asked. Nothing behind the question stays focusable (it is
    /// disabled while the question is up), so focus has to be handed back by
    /// hand, the same way the viewer hands it back to its delete button.
    private enum FocusTarget: Hashable {
        case clear
        case photo(Int)
    }
    @FocusState private var focus: FocusTarget?
    @State private var returnFocus: FocusTarget?

    /// The trash is a photograph grid too: same column count and the same
    /// arithmetic as `PhotoGrid`, so a restored tile does not jump size when it
    /// goes back to its album.
    private var trashTile: CGFloat {
        guard gridWidth > 0 else { return TVTheme.tile }
        let gaps = TVTheme.tileGap * CGFloat(settings.columns - 1)
        return (gridWidth - gaps) / CGFloat(settings.columns)
    }

    private static let clearQuestion = ConfirmLayer.Question(
        title: "清空回收站？",
        message: "里面的照片会被彻底删除，无法恢复。",
        confirmLabel: "清空",
        symbol: "trash.slash"
    )

    var body: some View {
        ZStack {
            ScreenDeck(isShowingDetail: false, onBack: {}) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        SectionHeader(title: "回收站",
                                      subtitle: photos.isEmpty ? nil : "\(photos.count) 项")
                            .padding(.top, 28)

                        // Where the clear action lives has been wrong twice. As a
                        // chip beside the title it was unreachable: a chip at the
                        // right edge has no row above it to come down from, so the
                        // remote never landed on it. As the last cell of the grid
                        // the focus path worked, but it only appeared after
                        // scrolling past every photograph — which on a bin with a
                        // few dozen items is the same as not having it.
                        //
                        // A chip row is a single line of focus directly under the
                        // tab bar (the row the 照片 tab uses for its shortcuts):
                        // pressing down from the tab bar lands on it, select asks
                        // the question, and it never scrolls out of view. It is
                        // muted and the question opens on 取消, so the press that
                        // lands here by accident still costs nothing. Verified on
                        // the simulator with remote events: down → 清空回收站
                        // focused, select → 取消 focused, Menu → focus back on the
                        // chip.
                        if !photos.isEmpty {
                            HStack(spacing: 16) {
                                Button {
                                    ask(Self.clearQuestion) { Task { await clearAll() } }
                                } label: {
                                    Label("清空回收站", systemImage: "trash.slash")
                                        .font(TVTheme.meta)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .frame(minWidth: 132, minHeight: 52)
                                }
                                .buttonStyle(.card)
                                .focused($focus, equals: .clear)
                                Spacer(minLength: 0)
                            }
                        }

                        if photos.isEmpty {
                            Text("回收站是空的").font(TVTheme.body).foregroundStyle(.tertiary)
                                .padding(.top, 60)
                        } else {
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(trashTile),
                                                                          spacing: TVTheme.tileGap),
                                                      count: settings.columns),
                                      alignment: .leading, spacing: TVTheme.tileGap) {
                                ForEach(photos) { photo in
                                    Button {
                                        ask(ConfirmLayer.Question(
                                            title: "恢复这张照片？",
                                            message: "会放回原来的位置。",
                                            confirmLabel: "恢复",
                                            symbol: "arrow.uturn.backward")) {
                                            Task { await restore(photo) }
                                        }
                                    } label: {
                                        PhotoTile(photo: photo, client: client, size: trashTile)
                                    }
                                    .buttonStyle(.card)
                                    .focused($focus, equals: .photo(photo.id))
                                }
                            }
                            .onGeometryChange(for: CGFloat.self) { $0.size.width }
                                              action: { gridWidth = $0 }
                        }
                    }
                    .padding(.horizontal, TVTheme.gutter)
                    .padding(.bottom, 60)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } detail: {
                EmptyView()
            }
            // Nothing behind the question or the progress may take focus. A
            // highlight left on a grid cell keeps the remote's presses, so the
            // press meant for 清空 would re-ask the question instead of answering
            // it — that is exactly the "confirmation does nothing" case.
            .disabled(question != nil || clearing)

            if let question {
                ConfirmLayer(question: question,
                             onConfirm: { confirmPending() },
                             onCancel: { dismissQuestion() })
            }

            if clearing {
                HStack(spacing: 14) {
                    ProgressView()
                    Text("正在清空…").font(TVTheme.meta)
                }
                .padding(.horizontal, 22).padding(.vertical, 13)
                .background(.black.opacity(0.6), in: .capsule)
            } else if let notice {
                Text(notice)
                    .font(TVTheme.meta)
                    .padding(.horizontal, 20).padding(.vertical, 11)
                    .background(.black.opacity(0.6), in: .capsule)
            }
        }
        .task { await reload() }
    }

    private func ask(_ q: ConfirmLayer.Question, action: @escaping () -> Void) {
        // Remembered before the question goes up: once the content behind it is
        // disabled the engine drops the highlight, so this is the last moment
        // the answer is known.
        returnFocus = focus
        pendingAction = action
        question = q
    }

    private func confirmPending() {
        let action = pendingAction
        dismissQuestion()
        action?()
    }

    private func dismissQuestion() {
        let back = returnFocus
        returnFocus = nil
        question = nil
        pendingAction = nil
        // The content was disabled while the question was up, so focus does not
        // come back on its own; without this the highlight is on nothing and the
        // remote looks dead. A confirmed clear has already removed the chip, in
        // which case the assignment simply finds nothing to focus.
        DispatchQueue.main.async { focus = back }
    }

    private func reload() async {
        if let page = try? await client.recycleBin() { photos = page.list ?? [] }
    }

    private func restore(_ photo: Photo) async {
        do {
            try await client.restoreFromTrash([photo.id])
        } catch {
            show("恢复失败：\(Self.message(error))")
            return
        }
        await reload()
    }

    private func clearAll() async {
        clearing = true
        notice = nil
        defer { clearing = false }
        do {
            let drained = try await client.cleanTrash()
            await reload()
            // The task may still be running server-side. Say that instead of
            // claiming the bin is empty while the grid still shows photographs.
            show(drained ? "已清空" : "还在后台删除，稍后刷新看看")
        } catch {
            show("清空失败：\(Self.message(error))")
        }
    }

    private static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func show(_ text: String) {
        notice = text
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if notice == text { notice = nil }
        }
    }
}

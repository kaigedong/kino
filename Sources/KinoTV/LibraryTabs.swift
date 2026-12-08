import SwiftUI

/// What the viewer was opened on. The root keeps this so the viewer can be drawn
/// over the whole screen, tab bar included.
struct ViewerRequest: Identifiable {
    let id = UUID()
    let photos: [Photo]
    let index: Int
    /// `12月7日 周一` for a day, an age for a growth album, nil for a flat list.
    let label: String?
    /// Set when the run has neighbours to walk into: the timeline and a growth
    /// album do, a search result or a person's photographs do not.
    var extend: ViewerExtend?

    init(photos: [Photo], index: Int, label: String?, extend: ViewerExtend? = nil) {
        self.photos = photos
        self.index = index
        self.label = label
        self.extend = extend
    }
}

/// The five places an Apple TV app is allowed to have. Everything the Mac has in
/// a sidebar is either one of these or a row inside one of them.
enum TVTab: String, CaseIterable, Identifiable {
    case photos, albums, people, categories, trash

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photos: return "照片"
        case .albums: return "相册"
        case .people: return "人物"
        case .categories: return "分类"
        case .trash: return "回收站"
        }
    }

    var symbol: String {
        switch self {
        case .photos: return "photo.on.rectangle.angled"
        case .albums: return "rectangle.stack"
        case .people: return "person.crop.circle"
        case .categories: return "square.grid.2x2"
        case .trash: return "trash"
        }
    }
}

/// The tab bar. One window, five sections, and the viewer on top of all of it.
struct LibraryTabs: View {
    let client: FnOSClient
    let months: [MonthSection]
    let dayCount: Int
    /// True while a photograph is open over the tabs, so the slideshow does not
    /// start on top of someone who is looking at something.
    let viewerOpen: Bool
    let onOpen: (ViewerRequest) -> Void

    @Environment(TimelineStore.self) private var store
    @State private var selection = TVTab.photos
    @State private var carousel = false
    /// Last time a remote button was seen. The slideshow enters after five
    /// minutes of it not moving.
    @State private var lastInput = Date()

    private static let idleSeconds: TimeInterval = 300

    var body: some View {
        TabView(selection: $selection) {
            PhotosTab(client: client, months: months, dayCount: dayCount,
                      onOpen: onOpen, onCarousel: { carousel = true })
                .tabItem { Label(TVTab.photos.title, systemImage: TVTab.photos.symbol) }
                .tag(TVTab.photos)

            AlbumsTab(client: client, onOpen: onOpen)
                .tabItem { Label(TVTab.albums.title, systemImage: TVTab.albums.symbol) }
                .tag(TVTab.albums)

            PeopleTab(client: client, onOpen: onOpen)
                .tabItem { Label(TVTab.people.title, systemImage: TVTab.people.symbol) }
                .tag(TVTab.people)

            CategoriesTab(client: client, onOpen: onOpen)
                .tabItem { Label(TVTab.categories.title, systemImage: TVTab.categories.symbol) }
                .tag(TVTab.categories)

            TrashTab(client: client, onOpen: onOpen)
                .tabItem { Label(TVTab.trash.title, systemImage: TVTab.trash.symbol) }
                .tag(TVTab.trash)
        }
        // Any button counts as someone being there. These handlers do not
        // consume the press; the focus engine has already dealt with it.
        .onMoveCommand { _ in lastInput = Date() }
        .onPlayPauseCommand { lastInput = Date() }
        .onExitCommand { lastInput = Date() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !carousel, !viewerOpen else { continue }
                if Date().timeIntervalSince(lastInput) > Self.idleSeconds {
                    carousel = true
                }
            }
        }
        .fullScreenCover(isPresented: $carousel) {
            CarouselScreen(deck: CarouselDeck(store: store), client: client) {
                carousel = false
                lastInput = Date()
            }
        }
    }
}

// MARK: - 照片

/// The timeline, plus the one shortcut a person actually reaches for: their
/// favourites. The media-type shortcuts live on the 分类 tab instead of being
/// duplicated here.
private struct PhotosTab: View {
    let client: FnOSClient
    let months: [MonthSection]
    let dayCount: Int
    let onOpen: (ViewerRequest) -> Void
    let onCarousel: () -> Void

    @Environment(TimelineStore.self) private var store

    /// Where a shortcut leads. Favourites is a flag on the library; the media
    /// types are a filter on the search endpoint.
    private enum Route: Hashable, Identifiable {
        case favorites
        case media(token: String, title: String)

        var id: String {
            switch self {
            case .favorites: return "favorites"
            case let .media(token, _): return "media:\(token)"
            }
        }
    }

    private static let shortcuts = [
        ShortcutRow.Shortcut(id: "carousel", title: "轮播", symbol: "play.rectangle.on.rectangle"),
        ShortcutRow.Shortcut(id: "favorites", title: "收藏", symbol: "heart"),
        ShortcutRow.Shortcut(id: "video", title: "视频", symbol: "video"),
        ShortcutRow.Shortcut(id: "live_photo", title: "实况", symbol: "livephoto"),
        ShortcutRow.Shortcut(id: "raw", title: "RAW", symbol: "camera.raw"),
        ShortcutRow.Shortcut(id: "screenshot", title: "截图", symbol: "squareshape.split.2x2"),
    ]

    @State private var route: Route?

    var body: some View {
        NavigationStack {
            TimelineScreen(
                months: months,
                client: client,
                serverLabel: client.base.host ?? "",
                dayCount: dayCount,
                chips: AnyView(
                    ShortcutRow(shortcuts: Self.shortcuts) { shortcut in
                        if shortcut.id == "carousel" {
                            onCarousel()
                        } else if shortcut.id == "favorites" {
                            route = .favorites
                        } else {
                            route = .media(token: shortcut.id, title: shortcut.title)
                        }
                    }
                ),
                onOpen: { photos, index, day in
                    // A walker, not a captured day: the viewer slides from one
                    // day into the next and has to remember where it is.
                    let walker = DayWalker(day: day, store: store)
                    onOpen(ViewerRequest(photos: photos, index: index, label: day.title,
                                         extend: { direction in await walker.step(direction) }))
                }
            )
            .navigationDestination(item: $route) { route in
                switch route {
                case .favorites:
                    FavoritesScreen(client: client, onOpen: onOpen)
                case let .media(token, title):
                    MediaTypeScreen(title: title, token: token, client: client) { list, index in
                        onOpen(ViewerRequest(photos: list, index: index, label: nil))
                    }
                }
            }
        }
    }
}

private struct FavoritesScreen: View {
    let client: FnOSClient
    let onOpen: (ViewerRequest) -> Void
    @State private var photos: [Photo] = []
    @State private var loaded = false

    var body: some View {
        PhotoListScreen(
            title: "收藏",
            subtitle: photos.isEmpty ? nil : "\(photos.count) 张",
            photos: photos,
            client: client,
            onOpen: { list, index in
                onOpen(ViewerRequest(photos: list, index: index, label: nil))
            },
            loading: !loaded,
            emptyText: "还没有收藏的照片"
        )
        .task {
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
    let onOpen: (ViewerRequest) -> Void

    @State private var own: [Album] = []
    @State private var shared: [Album] = []
    @State private var loaded = false
    @State private var opened: Album?

    var body: some View {
        NavigationStack {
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
                            CoverWall(items: shared) { album in
                                Button {
                                    opened = album
                                } label: {
                                    CoverCard(coverPath: album.posterUrl, client: client,
                                              title: album.name,
                                              subtitle: album.ownerName.map { "来自 \($0)" }
                                                  ?? "\(album.count) 项")
                                }
                                .buttonStyle(.card)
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
                        CoverWall(items: own) { album in
                            Button {
                                opened = album
                            } label: {
                                CoverCard(coverPath: album.posterUrl, client: client,
                                          title: album.name,
                                          subtitle: "\(album.count) 项")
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
                            .buttonStyle(.card)
                        }
                    }
                }
                .padding(.horizontal, TVTheme.gutter)
                .padding(.bottom, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationDestination(item: $opened) { album in
                AlbumScreen(album: album, client: client, onOpen: onOpen)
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
                opened = match
            }
            #endif
        }
    }
}

private struct AlbumScreen: View {
    let album: Album
    let client: FnOSClient
    let onOpen: (ViewerRequest) -> Void
    @State private var photos: [Photo] = []
    @State private var loaded = false

    var body: some View {
        Group {
            if album.isBabyAlbum {
                // A growth album is the only album with a timeline of its own,
                // and the only one whose days carry an age.
                GrowthAlbumScreen(album: album, client: client, onOpen: onOpen)
            } else {
                PhotoListScreen(
                    title: album.name,
                    subtitle: photos.isEmpty ? nil : "\(photos.count) 项",
                    photos: photos,
                    client: client,
                    onOpen: { list, index in
                        onOpen(ViewerRequest(photos: list, index: index, label: nil))
                    },
                    loading: !loaded
                )
                .task {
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
    let onOpen: (ViewerRequest) -> Void

    @State private var people: [Person] = []
    @State private var loaded = false
    @State private var opened: Person?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: TVTheme.sectionGap) {
                    SectionHeader(title: "人物", subtitle: people.isEmpty ? nil : "\(people.count) 人")
                        .padding(.top, 28)

                    if people.isEmpty && loaded {
                        Text("还没有识别出人物").font(TVTheme.body).foregroundStyle(.tertiary)
                    }

                    CoverWall(items: people) { person in
                        Button {
                            opened = person
                        } label: {
                            CoverCard(coverPath: person.coverPath, client: client,
                                      title: person.displayName,
                                      subtitle: "\(person.count) 张")
                        }
                        .buttonStyle(.card)
                    }
                }
                .padding(.horizontal, TVTheme.gutter)
                .padding(.bottom, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationDestination(item: $opened) { person in
                PersonScreen(person: person, client: client, onOpen: onOpen)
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
    @State private var photos: [Photo] = []
    @State private var loaded = false

    var body: some View {
        PhotoListScreen(
            title: person.displayName,
            subtitle: photos.isEmpty ? nil : "\(photos.count) 张",
            photos: photos,
            client: client,
            onOpen: { list, index in
                onOpen(ViewerRequest(photos: list, index: index, label: nil))
            },
            loading: !loaded
        )
        .task {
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
    let onOpen: (ViewerRequest) -> Void

    @State private var scenes: [SmartCategory] = []
    @State private var infos: [SmartCategory] = []
    @State private var media: [MediaCategory] = []
    @State private var openedScene: SmartCategory?
    @State private var openedMedia: MediaCategory?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: TVTheme.sectionGap) {
                    SectionHeader(title: "分类").padding(.top, 28)

                    VStack(alignment: .leading, spacing: 18) {
                        Text("智能分类").font(TVTheme.title).foregroundStyle(.secondary)
                        CoverWall(items: scenes) { scene in
                            Button { openedScene = scene } label: {
                                CoverCard(coverPath: scene.coverPath, client: client,
                                          title: scene.displayName,
                                          subtitle: "\(scene.count) 张")
                            }
                            .buttonStyle(.card)
                        }
                        CoverWall(items: infos) { info in
                            Button { openedScene = info } label: {
                                CoverCard(coverPath: info.coverPath, client: client,
                                          title: info.displayName,
                                          subtitle: "\(info.count) 张")
                            }
                            .buttonStyle(.card)
                        }
                    }

                    VStack(alignment: .leading, spacing: 18) {
                        Text("媒体类型").font(TVTheme.title).foregroundStyle(.secondary)
                        CoverWall(items: media) { category in
                            Button { openedMedia = category } label: {
                                CategoryNameCard(title: category.displayName,
                                                 subtitle: "\(category.count) 张")
                            }
                            .buttonStyle(.card)
                        }
                    }
                }
                .padding(.horizontal, TVTheme.gutter)
                .padding(.bottom, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationDestination(item: $openedScene) { scene in
                SceneScreen(scene: scene, client: client, onOpen: onOpen)
            }
            .navigationDestination(item: $openedMedia) { category in
                MediaScreen(category: category, client: client, onOpen: onOpen)
            }
        }
        .task {
            if let page = try? await client.smartCategories("scene") { scenes = page.list ?? [] }
            if let page = try? await client.smartCategories("information") { infos = page.list ?? [] }
            if let list = try? await client.mediaCategories() { media = list }
        }
    }
}

/// A media type has no cover photograph on the server, so the card carries the
/// name instead of an image.
private struct CategoryNameCard: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: TVTheme.rTile)
                    .fill(.quaternary.opacity(0.18))
                Text(title).font(TVTheme.title)
            }
            .frame(width: TVTheme.tile, height: TVTheme.tile)
            .clipShape(.rect(cornerRadius: TVTheme.rTile))

            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(TVTheme.body.weight(.medium))
                Text(subtitle).font(TVTheme.meta).foregroundStyle(.secondary)
            }
            .frame(width: TVTheme.tile, alignment: .leading)
        }
        .padding(.bottom, 8)
    }
}

private struct SceneScreen: View {
    let scene: SmartCategory
    let client: FnOSClient
    let onOpen: (ViewerRequest) -> Void
    @State private var photos: [Photo] = []
    @State private var loaded = false

    var body: some View {
        PhotoListScreen(
            title: scene.displayName,
            subtitle: photos.isEmpty ? "AI 搜索" : "\(photos.count) 张",
            photos: photos,
            client: client,
            onOpen: { list, index in
                onOpen(ViewerRequest(photos: list, index: index, label: nil))
            },
            loading: !loaded
        )
        .task {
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

    var body: some View {
        MediaTypeScreen(title: category.displayName,
                        token: category.fileTypeToken,
                        client: client) { list, index in
            onOpen(ViewerRequest(photos: list, index: index, label: nil))
        }
    }
}

// MARK: - 回收站

private struct TrashTab: View {
    let client: FnOSClient
    let onOpen: (ViewerRequest) -> Void

    @State private var photos: [Photo] = []
    @State private var question: ConfirmLayer.Question?
    @State private var pendingAction: (() -> Void)?
    @State private var notice: String?

    private static let clearQuestion = ConfirmLayer.Question(
        title: "清空回收站？",
        message: "里面的照片会被彻底删除，无法恢复。",
        confirmLabel: "清空",
        symbol: "trash.slash"
    )

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    SectionHeader(
                        title: "回收站",
                        subtitle: photos.isEmpty ? nil : "\(photos.count) 项",
                        trailing: AnyView(
                            Button {
                                ask(Self.clearQuestion) { Task { await clearAll() } }
                            } label: {
                                Label("清空回收站", systemImage: "trash.slash")
                                    .font(TVTheme.meta)
                            }
                            .buttonStyle(.card)
                            .disabled(photos.isEmpty)
                        )
                    )
                    .padding(.top, 28)

                    if photos.isEmpty {
                        Text("回收站是空的").font(TVTheme.body).foregroundStyle(.tertiary)
                            .padding(.top, 60)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: TVTheme.tile,
                                                              maximum: TVTheme.tile),
                                                     spacing: TVTheme.tileGap)],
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
                                    PhotoTile(photo: photo, client: client)
                                }
                                .buttonStyle(.card)
                            }
                        }
                    }
                }
                .padding(.horizontal, TVTheme.gutter)
                .padding(.bottom, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay(alignment: .center) {
                if let question {
                    ConfirmLayer(question: question,
                                 onConfirm: { confirmPending() },
                                 onCancel: { dismissQuestion() })
                }
                if let notice {
                    Text(notice)
                        .font(TVTheme.meta)
                        .padding(.horizontal, 20).padding(.vertical, 11)
                        .background(.black.opacity(0.6), in: .capsule)
                }
            }
        }
        .task { await reload() }
    }

    private func ask(_ q: ConfirmLayer.Question, action: @escaping () -> Void) {
        pendingAction = action
        question = q
    }

    private func confirmPending() {
        let action = pendingAction
        dismissQuestion()
        action?()
    }

    private func dismissQuestion() {
        question = nil
        pendingAction = nil
    }

    private func reload() async {
        if let page = try? await client.recycleBin() { photos = page.list ?? [] }
    }

    private func restore(_ photo: Photo) async {
        do {
            try await client.restoreFromTrash([photo.id])
        } catch {
            show("恢复失败")
            return
        }
        await reload()
    }

    private func clearAll() async {
        do {
            try await client.cleanTrash()
        } catch {
            show("清空失败")
            return
        }
        await reload()
    }

    private func show(_ text: String) {
        notice = text
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if notice == text { notice = nil }
        }
    }
}

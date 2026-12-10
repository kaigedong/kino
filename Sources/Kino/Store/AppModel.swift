import Foundation
import SwiftUI

enum LibrarySection: String, CaseIterable, Identifiable {
    case photos, albums, people, scenes, mediaTypes, tags, places, shared, favorites, search, trash
    var id: String { rawValue }

    var title: String {
        switch self {
        case .photos: return "照片"
        case .albums: return "相册"
        case .people: return "人物"
        case .scenes: return "智能分类"
        case .mediaTypes: return "媒体类型"
        case .tags: return "标签"
        case .places: return "地点"
        case .shared: return "分享给我"
        case .favorites: return "收藏"
        case .search: return "搜索"
        case .trash: return "回收站"
        }
    }

    var symbol: String {
        switch self {
        case .photos: return "photo.on.rectangle.angled"
        case .albums: return "rectangle.stack"
        case .people: return "person.crop.square"
        case .scenes: return "sparkles"
        case .mediaTypes: return "square.grid.2x2"
        case .tags: return "tag"
        case .places: return "mappin.and.ellipse"
        case .shared: return "person.2"
        case .favorites: return "heart"
        case .search: return "magnifyingglass"
        case .trash: return "trash"
        }
    }
}

@MainActor
@Observable
final class AppModel {

    enum Phase: Equatable {
        case connect
        case ready
    }

    var phase: Phase = .connect
    var section: LibrarySection = .photos

    #if DEBUG
    /// Lets a verification run open a specific section without clicking:
    ///     KINO_SECTION=people ./build/Kino.app/Contents/MacOS/Kino
    /// Debug builds only.
    init() {
        if let raw = ProcessInfo.processInfo.environment["KINO_SECTION"],
           let s = LibrarySection(rawValue: raw) {
            section = s
        }
    }
    #endif

    var client: FnOSClient?
    var serverLabel: String = ""
    var accountName: String = ""

    var timeline: [TimelineDay] = []
    var photosByDay: [String: [Photo]] = [:]
    var albums: [Album] = []
    var people: [Person] = []
    var tags: [Tag] = []
    var places: [Place] = []
    var scenes: [SmartCategory] = []
    var infos: [SmartCategory] = []
    var mediaCategories: [MediaCategory] = []
    var favorites: [Photo] = []
    var trash: [Photo] = []
    var searchResults: [Photo] = []
    var searchQuery: String = ""
    var shareLinks: [ShareLink] = []
    var aiResults: [Photo] = []
    var aiQuery: String = ""
    var toast: String?

    /// What the viewer is looking at, so it can offer the right actions: the
    /// same photograph needs 移到回收站 in the library and 恢复 in the bin.
    enum ViewerContext { case library, trash }
    var viewerContext: ViewerContext = .library

    var isBusy = false
    var errorText: String?
    var statusLine: String = ""

    var openAlbum: Album?
    var playingVideo: Photo?

    // MARK: - Selection
    //
    // Selection is a mode, not a set of checkboxes that are always live: a
    // grid where one click both selects and opens is ambiguous, so the mode is
    // explicit and cleared when it ends.

    var isSelecting = false
    var selectedIds: Set<Int> = []
    /// Favourite state captured at selection time, so the bar can offer the
    /// inverse action without every list republishing its contents to the model.
    private var selectionFavoriteFlags: [Int: Bool] = [:]

    func beginSelecting() {
        isSelecting = true
        selectedIds = []
    }

    func endSelecting() {
        isSelecting = false
        selectedIds = []
        selectionFavoriteFlags = [:]
    }

    func toggleSelection(_ photo: Photo) {
        if selectedIds.contains(photo.id) {
            selectedIds.remove(photo.id)
            selectionFavoriteFlags[photo.id] = nil
        } else {
            selectedIds.insert(photo.id)
            selectionFavoriteFlags[photo.id] = photo.isFavorite
        }
    }

    var allSelectedAreFavorites: Bool {
        !selectedIds.isEmpty && selectedIds.allSatisfy { selectionFavoriteFlags[$0] == true }
    }

    // MARK: - Batch writes

    func favoriteSelection(_ on: Bool) async {
        guard let client, !selectedIds.isEmpty else { return }
        let ids = Array(selectedIds)
        do {
            try await client.setFavorite(ids, on: on)
            endSelecting()
            await afterWrite(on ? "已收藏 \(ids.count) 张" : "已取消收藏 \(ids.count) 张")
        } catch {
            toast = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    func trashSelection() async {
        guard let client, !selectedIds.isEmpty else { return }
        let ids = Array(selectedIds)
        do {
            try await client.moveToTrash(ids)
            endSelecting()
            await afterWrite("已把 \(ids.count) 张移到回收站")
        } catch {
            toast = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    func createAlbumFromSelection(name: String) async {
        guard let client else { return }
        let ids = Array(selectedIds)
        do {
            try await client.createAlbum(name: name, ids: ids)
            endSelecting()
            await afterWrite("已创建相册「\(name)」")
            await load(.albums)
        } catch {
            toast = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    func addSelection(to album: Album) async {
        guard let client, !selectedIds.isEmpty else { return }
        let ids = Array(selectedIds)
        do {
            try await client.addToAlbum(ids: ids, albumId: album.albumId, albumName: album.name)
            endSelecting()
            await afterWrite("已加入「\(album.name)」")
        } catch {
            toast = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    // MARK: - Who is on screen

    enum Destination: Equatable {
        case album(Album)
        case person(Person)
        /// Anything else that resolves to a pile of photographs: an AI scene, a
        /// document category, a media type. They differ only in which call
        /// produced the photos, so the destination carries just a title.
        case collection(String)
    }
    var destination: Destination?
    var destinationPhotos: [Photo]?
    var personPhotosCache: [Int: [Photo]] = [:]
    /// Re-fetches whatever `destination` is showing, so a write can refresh the
    /// page it was made from without the view knowing which call produced it.
    @ObservationIgnored private var destinationReload: (() async -> Void)?

    func openPerson(_ person: Person) async {
        destination = .person(person)
        destinationReload = { [weak self] in await self?.loadPerson(person) }
        await loadPerson(person)
    }

    private func loadPerson(_ person: Person) async {
        if let cached = personPhotosCache[person.id] {
            destinationPhotos = cached
            return
        }
        destinationPhotos = nil
        guard let client else { return }
        do {
            let page = try await client.personPhotos(personId: person.id)
            let list = page.list ?? []
            personPhotosCache[person.id] = list
            destinationPhotos = list
        } catch {
            destinationPhotos = []
            toast = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    func closeDestination() {
        destination = nil
        destinationPhotos = nil
        destinationReload = nil
    }

    // MARK: - Collections

    /// An AI scene or a document category. The web app does not filter these: it
    /// sends the category name to the AI search as a keyword, which is why no
    /// filter parameter for scenes exists anywhere in the API.
    func openSmartCategory(_ category: SmartCategory) async {
        destination = .collection(category.displayName)
        destinationReload = { [weak self] in await self?.loadSmartCategory(category) }
        await loadSmartCategory(category)
    }

    private func loadSmartCategory(_ category: SmartCategory) async {
        destinationPhotos = nil
        guard let client else { return }
        do {
            let page = try await client.magicSearch(category.displayName)
            destinationPhotos = page.list ?? []
        } catch {
            destinationPhotos = []
            toast = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    /// A media type is a real filter, but only on the search endpoint; the same
    /// parameter on the gallery listing is accepted and ignored.
    func openMediaCategory(_ category: MediaCategory) async {
        destination = .collection(category.displayName)
        destinationReload = { [weak self] in await self?.loadMediaCategory(category) }
        await loadMediaCategory(category)
    }

    private func loadMediaCategory(_ category: MediaCategory) async {
        destinationPhotos = nil
        guard let client else { return }
        do {
            let page = try await client.search(
                filters: [.init(name: "file_type", value: category.fileTypeToken)])
            destinationPhotos = page.list ?? []
        } catch {
            destinationPhotos = []
            toast = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    var viewerPhotos: [Photo] = []
    var viewerIndex: Int?

    // MARK: - Connect

    func connect(baseText: String, cookie: String) async {
        errorText = nil
        guard let url = URL(string: baseText.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme != nil, url.host != nil else {
            errorText = "地址要形如 https://192.168.x.x:5667"
            return
        }
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { errorText = "还没有拿到登录会话"; return }

        isBusy = true
        let candidate = FnOSClient(base: url, cookie: trimmed)

        do {
            let me: AccountInfo = try await candidate.userInfo()
            accountName = me.name ?? ""
            statusLine = "已连接"
            client = candidate
            serverLabel = url.host ?? baseText
            phase = .ready
        } catch {
            // A signer failure and an identity failure read very differently to
            // the person, so the raw message is shown rather than a generic one.
            errorText = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            isBusy = false
            return
        }

        // Cleared before the first load: `load` guards on `isBusy`, so calling it
        // while the connect is still in flight does nothing and the library
        // renders empty even though the connection worked.
        isBusy = false
        // The sidebar selection is loaded, not always the timeline: a debug run
        // may have started on another section, and the selection is what the
        // person is looking at.
        await load(section)
    }

    func disconnect() {
        client = nil
        phase = .connect
        // Everything below is per-server content, so a reconnect to another NAS
        // must not be able to render the previous one's library.
        timeline = []; photosByDay = [:]; albums = []; people = []
        tags = []; places = []; scenes = []
        infos = []; mediaCategories = []; shareLinks = []
        favorites = []; trash = []; searchResults = []
        aiResults = []; aiQuery = ""; searchQuery = ""
        destination = nil; destinationPhotos = nil; personPhotosCache = [:]
        destinationReload = nil
        isSelecting = false; selectedIds = []; selectionFavoriteFlags = [:]
        viewerPhotos = []; viewerIndex = nil; viewerContext = .library
        openAlbum = nil; playingVideo = nil
        accountName = ""; serverLabel = ""; toast = nil
        pendingSection = nil
        errorText = nil; statusLine = ""
    }

    // MARK: - Loading

    /// The section asked for while `isBusy`, run once the current load ends: a
    /// dropped request leaves that section empty for good.
    private var pendingSection: LibrarySection?

    func load(_ s: LibrarySection) async {
        guard let client else { return }
        guard !isBusy else {
            pendingSection = s   // only the last one matters
            return
        }
        isBusy = true
        errorText = nil
        defer {
            isBusy = false
            if let next = pendingSection {
                // Cleared first so the rerun cannot queue a copy of itself.
                pendingSection = nil
                Task { await load(next) }
            }
        }
        do {
            switch s {
            case .photos:
                let page: TimelinePage = try await client.galleryTimeline()
                timeline = page.list ?? []
                #if DEBUG
                // Verification aid: opens the newest day's first photo so the
                // viewer can be inspected without clicking. Debug builds only.
                if let env = ProcessInfo.processInfo.environment["KINO_OPEN"],
                   let day = timeline.first, let date = day.date {
                    let first = try await client.gallery(
                        from: FnOSDate.startOfDay(date), to: FnOSDate.endOfDay(date))
                    if let list = first.list, !list.isEmpty {
                        if env == "video" {
                            // Smallest video in the newest few days: the point is
                            // to reach the player quickly, not to watch.
                            var pool: [Photo] = []
                            for day in timeline.prefix(6) {
                                guard let d = day.date else { continue }
                                let page = try await client.gallery(
                                    from: FnOSDate.startOfDay(d), to: FnOSDate.endOfDay(d))
                                pool.append(contentsOf: (page.list ?? []).filter { $0.isVideo })
                            }
                            if let smallest = pool.min(by: { ($0.fileSize ?? .max) < ($1.fileSize ?? .max) }) {
                                playingVideo = smallest
                            }
                        } else if env == "1" {
                            open(list, at: 0)
                        } else if let n = Int(env) {
                            // KINO_OPEN=<n> starts in selection mode with the
                            // first n photos chosen.
                            beginSelecting()
                            for p in list.prefix(n) { toggleSelection(p) }
                        }
                    }
                }
                #endif
            case .albums:
                let page: AlbumListPage = try await client.albums()
                albums = page.list ?? []
            case .people:
                let page: PersonPage = try await client.people()
                people = page.list ?? []
            case .scenes:
                let scenePage: SmartCategoryPage = try await client.smartCategories("scene")
                scenes = scenePage.list ?? []
                let infoPage: SmartCategoryPage = try await client.smartCategories("information")
                infos = infoPage.list ?? []
            case .tags:
                let page: TagPage = try await client.tags()
                tags = page.list ?? []
            case .places:
                let page: PlacePage = try await client.places()
                places = page.list ?? []
            case .shared:
                let page: AlbumListPage = try await client.grants()
                albums = page.list ?? []
            case .favorites:
                let page = try await client.gallery(limit: 500, favoritesOnly: true)
                favorites = page.list ?? []
            case .trash:
                let page = try await client.recycleBin()
                trash = page.list ?? []
            case .mediaTypes:
                // Throwing rather than `try?`: the section draws a real error
                // state with a retry when `errorText` is set, and swallowing the
                // failure made that path unreachable — a failed fetch looked
                // like an account with no media types.
                mediaCategories = try await client.mediaCategories()
            case .search:
                break   // driven by the query, not by opening the section
            }
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    /// Natural-language search: the web app calls it AI 搜索 and it is a POST,
    /// unlike the keyword search which is the same gallery endpoint as
    /// everything else.
    func runAISearch() async {
        guard let client else { return }
        let q = aiQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { aiResults = []; return }
        isBusy = true
        errorText = nil
        defer { isBusy = false }
        do {
            let page = try await client.magicSearch(q)
            aiResults = page.list ?? []
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    /// Keyword search has to go to the v2 search endpoint. The same parameter on
    /// `gallery/getList` is accepted and ignored, which makes a naive client look
    /// like it is searching while it returns the whole library.
    func runSearch() async {
        guard let client else { return }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { searchResults = []; return }
        isBusy = true
        errorText = nil
        defer { isBusy = false }
        do {
            let page = try await client.search(keyword: q)
            searchResults = page.list ?? []
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    /// Every album, including one shared by another account, lists its photos
    /// through the album endpoint. `gallery/getList?album_id=` is not an option:
    /// it drops the parameter for a foreign album and returns the whole library.
    func albumPhotos(_ album: Album) async -> [Photo] {
        guard let client else { return [] }
        do {
            let page = try await client.albumPhotos(albumId: album.albumId)
            return page.list ?? []
        } catch {
            return []
        }
    }

    func loadShareLinks() async {
        guard let client else { return }
        do {
            let page = try await client.shareLinks()
            shareLinks = page.list ?? []
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    func photos(for day: TimelineDay) async -> [Photo] {
        if let cached = photosByDay[day.id] { return cached }
        guard let client else { return [] }
        guard let date = day.date else { return [] }
        do {
            let path = "/p/api/v1/gallery/getList"
            let page: GalleryPage = try await client.get(path, [
                ("startTime", FnOSDate.startOfDay(date)),
                ("endTime", FnOSDate.endOfDay(date)),
                ("sort_by", "date_time"), ("sort_direction", "desc"),
                ("offset", "0"), ("limit", "500"), ("lan", "zh-CN"),
            ])
            let list = page.list ?? []
            photosByDay[day.id] = list
            return list
        } catch {
            return []
        }
    }

    // MARK: - Viewer

    func open(_ photos: [Photo], at index: Int, context: ViewerContext = .library) {
        // The overlay subscripts the list with this index, so neither an empty
        // list nor an out-of-range index may reach it.
        guard !photos.isEmpty, photos.indices.contains(index) else { return }
        // A video is not something to look at in a still viewer; hand it to the
        // player instead of opening a frame of it.
        if photos[index].isVideo {
            playingVideo = photos[index]
            return
        }
        viewerContext = context
        viewerPhotos = photos
        viewerIndex = index
    }

    // MARK: - Writes

    /// Bumped after every successful write. Album, person and collection photos
    /// live in the views, out of `load(section)`'s reach; this is their signal.
    private(set) var contentRevision = 0

    /// Every write refreshes the section that is on screen. Without that the
    /// photograph stays where it was after being trashed, which reads as the
    /// action having failed.
    private func afterWrite(_ note: String) async {
        toast = note
        // Not rebuilt by `load(section)`: left alone, the cache puts a deleted
        // photograph back on screen.
        destinationPhotos = nil
        personPhotosCache = [:]
        contentRevision += 1
        await load(section)
        if section == .photos { photosByDay = [:] }
        // After the section reload, so the page a write was made from refills
        // instead of sitting on CollectionDetailView's loading row.
        await destinationReload?()
    }

    func toggleFavorite(_ photo: Photo) async {
        guard let client else { return }
        let turnOn = !photo.isFavorite
        do {
            try await client.setFavorite([photo.id], on: turnOn)
            await afterWrite(turnOn ? "已收藏" : "已取消收藏")
            if viewerIndex != nil {
                // Re-read the list the viewer is stepping through so the heart
                // reflects the server instead of a local guess.
                if let i = viewerIndex, viewerPhotos.indices.contains(i) {
                    let same = viewerPhotos[i].id == photo.id
                    if same { viewerPhotos[i] = photo.withFavorite(turnOn) }
                }
            }
        } catch {
            toast = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    func moveToTrash(_ photo: Photo) async {
        guard let client else { return }
        do {
            try await client.moveToTrash([photo.id])
            closeViewer()
            await afterWrite("已移到回收站")
        } catch {
            toast = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    func restore(_ photo: Photo) async {
        guard let client else { return }
        do {
            try await client.restoreFromTrash([photo.id])
            closeViewer()
            await afterWrite("已恢复")
        } catch {
            toast = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    func deleteForever(_ photo: Photo) async {
        guard let client else { return }
        do {
            try await client.deleteForever([photo.id])
            closeViewer()
            await afterWrite("已彻底删除")
        } catch {
            toast = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    func cleanTrash() async {
        guard let client else { return }
        do {
            try await client.cleanTrash()
            await afterWrite("回收站已清空")
        } catch {
            toast = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    /// Also drops the list, which a closed viewer would otherwise pin in memory.
    func closeViewer() { viewerIndex = nil; viewerPhotos = [] }

    func step(_ delta: Int) {
        guard let i = viewerIndex else { return }
        let next = i + delta
        guard viewerPhotos.indices.contains(next) else { return }
        viewerIndex = next
    }
}

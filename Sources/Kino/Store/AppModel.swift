import Foundation
import SwiftUI

enum LibrarySection: String, CaseIterable, Identifiable {
    case photos, albums, people, scenes, tags, places, shared
    var id: String { rawValue }

    var title: String {
        switch self {
        case .photos: return "照片"
        case .albums: return "相册"
        case .people: return "人物"
        case .scenes: return "场景"
        case .tags: return "标签"
        case .places: return "地点"
        case .shared: return "分享给我"
        }
    }

    var symbol: String {
        switch self {
        case .photos: return "photo.on.rectangle.angled"
        case .albums: return "rectangle.stack"
        case .people: return "person.crop.square"
        case .scenes: return "sparkles"
        case .tags: return "tag"
        case .places: return "mappin.and.ellipse"
        case .shared: return "person.2"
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

    var isBusy = false
    var errorText: String?
    var statusLine: String = ""

    var openAlbum: Album?
    var playingVideo: Photo?

    var viewerPhotos: [Photo] = []
    var viewerIndex: Int?

    // MARK: - Connect

    func connect(baseText: String, token: String) async {
        errorText = nil
        guard let url = URL(string: baseText.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme != nil, url.host != nil else {
            errorText = "地址要形如 https://192.168.x.x:5667"
            return
        }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { errorText = "还没有拿到登录令牌"; return }

        isBusy = true
        defer { isBusy = false }

        let candidate = FnOSClient(base: url, token: trimmed)
        do {
            statusLine = try await candidate.probe()
            client = candidate
            serverLabel = url.host ?? baseText
            phase = .ready
            await load(.photos)
        } catch {
            // A signer failure and an identity failure read very differently to
            // the person, so the raw message is shown rather than a generic one.
            errorText = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    func disconnect() {
        client = nil
        phase = .connect
        timeline = []; photosByDay = [:]; albums = []; people = []
        tags = []; places = []; scenes = []
        viewerPhotos = []; viewerIndex = nil; openAlbum = nil; playingVideo = nil
        errorText = nil; statusLine = ""
    }

    // MARK: - Loading

    func load(_ s: LibrarySection) async {
        guard let client, !isBusy else { return }
        isBusy = true
        errorText = nil
        defer { isBusy = false }
        do {
            switch s {
            case .photos:
                let page: TimelinePage = try await client.galleryTimeline()
                timeline = page.list ?? []
            case .albums:
                let page: AlbumListPage = try await client.albums()
                albums = page.list ?? []
            case .people:
                let page: PersonPage = try await client.people()
                people = page.list ?? []
            case .scenes:
                let page: SmartCategoryPage = try await client.smartCategories("scene")
                scenes = page.list ?? []
            case .tags:
                let page: TagPage = try await client.tags()
                tags = page.list ?? []
            case .places:
                let page: PlacePage = try await client.places()
                places = page.list ?? []
            case .shared:
                // Reuses the album list shape; the server returns what other
                // people granted to this account.
                let page: AlbumListPage = try await client.albums()
                albums = page.list ?? []
            }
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

    func open(_ photos: [Photo], at index: Int) {
        // A video is not something to look at in a still viewer; hand it to the
        // player instead of opening a frame of it.
        if photos.indices.contains(index), photos[index].isVideo {
            playingVideo = photos[index]
            return
        }
        viewerPhotos = photos
        viewerIndex = index
    }

    func closeViewer() { viewerIndex = nil }

    func step(_ delta: Int) {
        guard let i = viewerIndex else { return }
        let next = i + delta
        guard viewerPhotos.indices.contains(next) else { return }
        viewerIndex = next
    }
}

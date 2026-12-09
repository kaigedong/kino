import Foundation

/// Every fnOS response is `{ code, msg, data }`, and `code != 0` is an error
/// even when the HTTP status is 200.
struct Envelope<T: Decodable>: Decodable {
    let code: Int
    let msg: String?
    let data: T?
}

// MARK: - Thumbnails
//
// The server hands back ready-made stream URLs per photo. Using them instead of
// composing paths by hand is what keeps the account and share modes working
// without a second code path: a share mounts the whole photo app under
// `/s/<id>/busapi/p`, so a path built here would be wrong in one of the two.

struct ThumbSet: Decodable, Hashable {
    let mUrl: String?
    let sUrl: String?
    let xsUrl: String?
    let xxsUrl: String?
    let videoUrl: String?
    let originalUrl: String?
}

struct PhotoAdditional: Decodable, Hashable {
    let thumbnail: ThumbSet?
    let tags: [String]?
}

// MARK: - Photo

struct Photo: Decodable, Identifiable, Hashable {
    let id: Int
    let photoUUID: String?
    let dateTime: String?
    let photoDateTime: String?
    let fileType: String?
    let category: String?
    let fileName: String?
    let fileSize: Int64?
    let filePath: String?
    let width: Int?
    let height: Int?
    let isRaw: Bool?
    /// The server's own Live Photo flag, and the only one a shared album's photo
    /// carries: a granted album's listing drops the whole `additional` block, so
    /// `videoUrl` is absent there. Measured 2026-12-09 — the account library says
    /// 2 or 3 on its 231 live photos, each of which has `videoUrl` too, and 0 on
    /// everything else; shared album UU's 2000-row page has no `additional` at all
    /// and 1480 photos at `isLive: 1`, whose `/stream/v/<id>` answers a QuickTime
    /// clip, while every still there without the field is a 404 on that route. So
    /// 1 is the shared-album marker, and the library never sends it.
    let isLive: Int?
    let isCanPreview: Int?
    let ownerName: String?
    let isCollect: Int?
    let geo: String?
    let mediaDuration: Int?
    let rotation: Int?
    let additional: PhotoAdditional?

    var isVideo: Bool {
        if category?.lowercased() == "video" { return true }
        let ext = (fileName as NSString?)?.pathExtension.lowercased() ?? ""
        return ["mp4", "mov", "m4v", "mkv", "avi", "webm"].contains(ext)
    }

    var isFavorite: Bool { isCollect == 1 }

    /// A Live Photo. Two markers, because two mounts answer differently: the
    /// shipped `videoUrl` in the `additional` block, and `isLive == 1` for a
    /// shared album, which sends no `additional` at all (see `isLive`). Either
    /// one means `/stream/v/<id>` will hand back the motion clip.
    var isLivePhoto: Bool {
        guard !isVideo else { return false }
        return additional?.thumbnail?.videoUrl?.isEmpty == false || isLive == 1
    }

    /// Width over height, guarded: the layout needs a number, never a crash.
    var aspect: CGFloat {
        let w = width ?? 0, h = height ?? 0
        guard w > 0, h > 0 else { return 1 }
        // A portrait shot with rotation metadata is displayed the other way up,
        // and the grid has to agree with what the viewer shows.
        let rotated = (rotation ?? 0) % 180 != 0
        return rotated ? CGFloat(h) / CGFloat(w) : CGFloat(w) / CGFloat(h)
    }

    /// `yyyy:MM:dd HH:mm:ss`. The same colon-separated format the query
    /// parameters use, which is why the default date decoder does not apply.
    var capturedAt: Date? { FnOSDate.parse(photoDateTime ?? dateTime) }

    var durationLabel: String? {
        guard let s = mediaDuration, s > 0 else { return nil }
        let total = s % 3600
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Timeline

struct TimelineDay: Decodable, Identifiable, Hashable {
    let year: Int
    let month: Int
    let day: Int
    let itemCount: Int?
    // Present only on a growth album's timeline.
    let babyYear: Int?
    let babyMonth: Int?
    let babyDay: Int?

    var id: String { "\(year)-\(month)-\(day)" }

    var date: Date? {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day))
    }

    /// The age label a growth album is organised around. Years, months and days
    /// all matter: the difference between "2 岁" and "2 岁 17 天" is the whole
    /// point, and the web app prints "2岁19天" for exactly this reason.
    var ageLabel: String? {
        guard let y = babyYear else { return nil }
        let m = babyMonth ?? 0, d = babyDay ?? 0
        var parts: [String] = []
        if y > 0 { parts.append("\(y) 岁") }
        if m > 0 { parts.append("\(m) 个月") }
        if d > 0 { parts.append("\(d) 天") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

struct TimelinePage: Decodable {
    let list: [TimelineDay]?
    let nasDate: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let w = try? c.decode(Wrapper.self)
        list = w?.list ?? (try? c.decode([TimelineDay].self))
        nasDate = w?.nasDate
    }
    private struct Wrapper: Decodable { let list: [TimelineDay]?; let nasDate: String? }
}

// MARK: - Album

struct Album: Decodable, Identifiable, Hashable {
    let albumId: Int
    let albumName: String?
    let photoCount: Int?
    let videoCount: Int?
    let posterUrl: String?
    let posterImgUrl: String?
    let startDateTime: String?
    let endDateTime: String?
    let ownerName: String?
    let category: Int?
    let shared: Int?
    let birthday: String?
    let displayType: Int?
    let grantPermission: String?

    var id: Int { albumId }
    var name: String { albumName ?? "未命名相册" }
    var count: Int { (photoCount ?? 0) + (videoCount ?? 0) }
    /// A growth album is the only kind that carries ages, and the server marks
    /// it with `category == 1` plus a real birthday. Testing `birthday != nil`
    /// instead was wrong: every ordinary album sends `birthday: ""`, which is
    /// non-nil, so the test was true for all 72 albums.
    var isBabyAlbum: Bool { category == 1 || (birthday?.isEmpty == false) }
}

struct AlbumListPage: Decodable {
    let list: [Album]?
    init(from decoder: Decoder) throws { list = try ListPayload.decode(Album.self, from: decoder) }
}

struct AlbumItemPage: Decodable {
    let albumId: Int?
    let albumName: String?
    let photoCount: Int?
    let videoCount: Int?
    let posterUrl: String?
    let birthday: String?
    let ownerName: String?
    let category: Int?
    let startDateTime: String?
    let endDateTime: String?
}

// MARK: - Gallery

struct GalleryPage: Decodable {
    let list: [Photo]?
    let count: Int?
    let hasNext: Bool?

    init(from decoder: Decoder) throws {
        let w = try? Pages.Wrapper<Photo>(from: decoder)
        list = w?.list
        count = w?.count
        hasNext = w?.hasNext
    }
}

private enum Pages {
    struct Wrapper<T: Decodable>: Decodable {
        let list: [T]?
        let count: Int?
        let hasNext: Bool?
    }
}

// MARK: - People
//
// A person carries a `faceId`, not a photo. The cover is the face stream, which
// is why the naive "coverUrl" field does not exist here.

struct Person: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String?
    let faceId: Int?
    let itemCount: Int?
    let birthday: String?
    let isHide: Bool?
    let updatedAt: Int?

    var displayName: String { (name?.isEmpty == false) ? name! : "未命名" }
    var count: Int { itemCount ?? 0 }
    var coverPath: String? {
        guard let faceId else { return nil }
        return "/p/api/v1/stream/face/\(faceId)"
    }
}

struct PersonPage: Decodable {
    let list: [Person]?
    init(from decoder: Decoder) throws { list = try ListPayload.decode(Person.self, from: decoder) }
}

// MARK: - Smart categories
//
// `{ name, itemCount, poster: { photoId, uuid } }` — the cover is a composite of
// the two poster fields, and there is no id at all, so the name is the identity.

struct SmartCategory: Decodable, Identifiable, Hashable {
    let name: String?
    let itemCount: Int?
    let poster: Poster?

    struct Poster: Decodable, Hashable {
        let photoId: Int?
        let uuid: String?
    }

    var id: String { name ?? "?" }
    var displayName: String { name ?? "未命名" }
    var count: Int { itemCount ?? 0 }
    var coverPath: String? {
        guard let photoId = poster?.photoId, let uuid = poster?.uuid else { return nil }
        return "/p/api/v1/stream/p/t/\(photoId)/s/\(uuid)"
    }
}

struct SmartCategoryPage: Decodable {
    let list: [SmartCategory]?
    init(from decoder: Decoder) throws { list = try ListPayload.decode(SmartCategory.self, from: decoder) }
}

// MARK: - Tags and places

struct Tag: Decodable, Identifiable, Hashable {
    let id: Int?
    let name: String?
    let itemCount: Int?
    var identity: String { "\(id ?? 0)-\(name ?? "")" }
    var count: Int { itemCount ?? 0 }
}

struct TagPage: Decodable {
    let list: [Tag]?
    init(from decoder: Decoder) throws { list = try ListPayload.decode(Tag.self, from: decoder) }
}

/// A place is a country and a city, plus the count it holds — not a named
/// collection with an id.
struct Place: Decodable, Identifiable, Hashable {
    let country: String?
    let city: String?
    let itemCount: Int?
    let posterUrl: String?

    var id: String { "\(country ?? "")-\(city ?? "")" }
    var displayName: String {
        [country, city].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var count: Int { itemCount ?? 0 }
}

struct PlacePage: Decodable {
    let list: [Place]?
    init(from decoder: Decoder) throws { list = try ListPayload.decode(Place.self, from: decoder) }
}

/// Marks a response whose `data` is not interesting — the code is the answer.
struct Empty: Decodable {}

// MARK: - Media types

/// `media_category/list` returns a numeric category and a count, with no name.
/// The numbers come from the web app's own map: 1 photo, 2 video, 3 live photo,
/// 4 gif, 5 raw, 6 360, 7 panorama, 8 screenshot.
struct MediaCategory: Decodable, Identifiable, Hashable {
    let category: Int
    let count: Int
    let uuid: String?

    /// The type is what identifies a media category, not the `id` the server
    /// sends with it: that id is a file's, and two types can come back sharing
    /// it. Measured 2026-12-09, 照片 (category 1) and 实况照片 (category 3) both
    /// came back as id 14438 with the same uuid, so a `ForEach` keyed on it drew
    /// five cards where six belong and left a hole in the sixth column.
    /// `category` is the number from the map below, and it is one per type.
    var id: Int { category }

    var displayName: String {
        switch category {
        case 1: return "照片"
        case 2: return "视频"
        case 3: return "实况照片"
        case 4: return "GIF"
        case 5: return "RAW"
        case 6: return "全景"
        case 7: return "360"
        case 8: return "截图"
        default: return "类型 \(category)"
        }
    }

    /// The `file_type` value the search endpoint expects.
    var fileTypeToken: String {
        switch category {
        case 1: return "photo"
        case 2: return "video"
        case 3: return "live_photo"
        case 4: return "gif"
        case 5: return "raw"
        case 8: return "screenshot"
        default: return "photo"
        }
    }
}

struct MediaCategoryPage: Decodable {
    let list: [MediaCategory]?
    init(from decoder: Decoder) throws { list = try ListPayload.decode(MediaCategory.self, from: decoder) }
}

// MARK: - Search filters

struct SearchFilter: Decodable, Identifiable, Hashable {
    let filterName: String?
    let filterValues: [String]?

    var id: String { filterName ?? UUID().uuidString }
}

struct SearchFilterPage: Decodable {
    let list: [SearchFilter]?
    init(from decoder: Decoder) throws { list = try ListPayload.decode(SearchFilter.self, from: decoder) }
}

// MARK: - Shares and account

struct ShareLink: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String?
    let albumId: Int?
    let url: String?
    let photoCount: Int?
    let videoCount: Int?
    let validTo: Int?
    let coverId: Int?
    let coverUUID: String?

    var count: Int { (photoCount ?? 0) + (videoCount ?? 0) }
    var coverPath: String? {
        guard let coverId, let coverUUID else { return nil }
        return "/p/api/v1/stream/p/t/\(coverId)/s/\(coverUUID)"
    }
}

struct ShareLinkPage: Decodable {
    let list: [ShareLink]?
    init(from decoder: Decoder) throws { list = try ListPayload.decode(ShareLink.self, from: decoder) }
}

struct AccountInfo: Decodable {
    let id: Int?
    let name: String?
    let isAdmin: Bool?
    let nasUid: Int?
}

// MARK: - Dates

enum FnOSDate {
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let dayFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy:MM:dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func parse(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        return fmt.date(from: s) ?? dayFmt.date(from: s)
    }

    static func dayString(_ d: Date) -> String { dayFmt.string(from: d) }
    static func startOfDay(_ d: Date) -> String { dayFmt.string(from: d) + " 00:00:00" }
    static func endOfDay(_ d: Date) -> String { dayFmt.string(from: d) + " 23:59:59" }
}

/// Endpoints here are inconsistent about whether a list arrives wrapped or as a
/// bare array. The wrapped form has to be decoded as a struct: `[String: [T]]`
/// fails the moment the object carries a scalar key like `count`.
enum ListPayload {
    private struct Wrapper<T: Decodable>: Decodable { let list: [T]? }

    static func decode<T: Decodable>(_ type: T.Type, from decoder: Decoder) throws -> [T]? {
        if let wrapped = try? Wrapper<T>(from: decoder) { return wrapped.list }
        let c = try decoder.singleValueContainer()
        return try? c.decode([T].self)
    }
}


extension Photo {
    /// A copy with the favourite flag flipped, so the viewer can show the state
    /// the server just accepted without a second round trip.
    func withFavorite(_ on: Bool) -> Photo {
        Photo(id: id, photoUUID: photoUUID, dateTime: dateTime, photoDateTime: photoDateTime,
              fileType: fileType, category: category, fileName: fileName, fileSize: fileSize,
              filePath: filePath, width: width, height: height, isRaw: isRaw,
              isLive: isLive, isCanPreview: isCanPreview, ownerName: ownerName,
              isCollect: on ? 1 : 0,
              geo: geo, mediaDuration: mediaDuration, rotation: rotation,
              additional: additional)
    }

    /// The server ships ready-made stream URLs per photo. They already carry the
    /// right mount point for whichever mode this client is in, so they are
    /// preferred over anything composed here.
    func thumbPath(_ size: FnOSClient.ThumbSize, _ client: FnOSClient) -> String? {
        if let t = additional?.thumbnail {
            let shipped: String? = switch size {
            case .m: t.mUrl
            case .s: t.sUrl
            case .xs: t.xsUrl ?? t.xxsUrl
            case .o: t.originalUrl
            }
            if let shipped, !shipped.isEmpty { return shipped }
        }
        return client.thumbPath(self, size)
    }

    func originalPath(_ client: FnOSClient) -> String {
        if let u = additional?.thumbnail?.originalUrl, !u.isEmpty { return u }
        return client.originalPath(self)
    }

    func videoPath(_ client: FnOSClient) -> String {
        if let u = additional?.thumbnail?.videoUrl, !u.isEmpty { return u }
        return client.originalPath(self)
    }
}

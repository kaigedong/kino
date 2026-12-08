import Foundation

/// Every fnOS response is `{ code, msg, data }`, and `code != 0` is an error
/// even when the HTTP status is 200.
struct Envelope<T: Decodable>: Decodable {
    let code: Int
    let msg: String?
    let data: T?
}

// MARK: - Photo

struct Photo: Decodable, Identifiable, Hashable {
    let id: Int
    let photoUUID: String?
    let dateTime: String?
    let fileType: String?
    let category: String?
    let fileName: String?
    let fileSize: Int64?
    let filePath: String?
    let width: Int?
    let height: Int?
    let isRaw: Bool?
    let isCanPreview: Int?
    let ownerName: String?

    var isVideo: Bool {
        if category?.lowercased() == "video" { return true }
        let ext = (fileName as NSString?)?.pathExtension.lowercased() ?? ""
        return ["mp4", "mov", "m4v", "mkv", "avi", "webm"].contains(ext)
    }

    /// Width over height, guarded: the layout needs a number, never a crash.
    var aspect: CGFloat {
        guard let w = width, let h = height, w > 0, h > 0 else { return 1 }
        return CGFloat(w) / CGFloat(h)
    }

    /// `yyyy:MM:dd HH:mm:ss` — the same colon-separated format the query
    /// parameters use, which is why the default date decoder does not apply.
    var capturedAt: Date? { FnOSDate.parse(dateTime) }
}

// MARK: - Timeline

struct TimelineDay: Decodable, Identifiable, Hashable {
    let year: Int
    let month: Int
    let day: Int
    let babyYear: Int?
    let babyMonth: Int?
    let babyDay: Int?
    let itemCount: Int?

    var id: String { "\(year)-\(month)-\(day)" }

    var date: Date? {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day))
    }

    /// The age label the album is organised around, when the server supplies
    /// one. Falls back to nil for ordinary albums.
    var ageLabel: String? {
        guard let y = babyYear else { return nil }
        let m = babyMonth ?? 0, d = babyDay ?? 0
        // Years, months and days all matter: the difference between "2 岁" and
        // "2 岁 17 天" is the whole point of a growth album, and the web app
        // prints "2岁19天" and "1岁11个月28天" for exactly this reason.
        var parts: [String] = []
        if y > 0 { parts.append("\(y) 岁") }
        if m > 0 { parts.append("\(m) 个月") }
        if d > 0 { parts.append("\(d) 天") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

struct TimelinePage: Decodable {
    let list: [TimelineDay]?
    init(from decoder: Decoder) throws { list = try ListPayload.decode(TimelineDay.self, from: decoder) }
}

// MARK: - Album

struct Album: Decodable, Identifiable, Hashable {
    let albumId: Int
    let albumName: String?
    let photoCount: Int?
    let videoCount: Int?
    let posterUrl: String?
    let startDateTime: String?
    let endDateTime: String?
    let ownerName: String?
    let category: Int?
    let shared: Int?
    let birthday: String?
    let displayType: Int?

    var id: Int { albumId }
    var name: String { albumName ?? "未命名相册" }
    var count: Int { (photoCount ?? 0) + (videoCount ?? 0) }
    var isBabyAlbum: Bool { birthday != nil || category == 1 }
}

struct AlbumListPage: Decodable {
    let list: [Album]?
    init(from decoder: Decoder) throws { list = try ListPayload.decode(Album.self, from: decoder) }
}

struct AlbumItemPage: Decodable {
    let photoCount: Int?
    let videoCount: Int?
    let posterUrl: String?
    let albumName: String?
    let birthday: String?
    let ownerName: String?
}

// MARK: - Gallery

struct GalleryPage: Decodable {
    let list: [Photo]?
    init(from decoder: Decoder) throws { list = try ListPayload.decode(Photo.self, from: decoder) }
}

// MARK: - People

struct Person: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String?
    let photoCount: Int?
    let coverUrl: String?
    let faceCount: Int?

    var displayName: String { (name?.isEmpty == false) ? name! : "未命名" }
}

struct PersonPage: Decodable {
    let list: [Person]?
}

// MARK: - Smart categories / tags / places

struct SmartCategory: Decodable, Identifiable, Hashable {
    let id: Int?
    let name: String?
    let count: Int?
    let coverUrl: String?
    let category: String?

    var identity: String { "\(id ?? 0)-\(name ?? "")" }
}

struct SmartCategoryPage: Decodable {
    let list: [SmartCategory]?
}

struct Tag: Decodable, Identifiable, Hashable {
    let id: Int?
    let name: String?
    let count: Int?

    var identity: String { "\(id ?? 0)-\(name ?? "")" }
}

struct TagPage: Decodable { let list: [Tag]? }

struct Place: Decodable, Identifiable, Hashable {
    let id: Int?
    let name: String?
    let count: Int?
    let coverUrl: String?

    var identity: String { "\(id ?? 0)-\(name ?? "")" }
}

struct PlacePage: Decodable { let list: [Place]? }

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


/// Endpoints here are not consistent about whether a list arrives wrapped as
/// `{ list: […], total: n }` or as a bare array. Decoding only the wrapped form
/// silently yields nothing for the other, which shows up as an empty screen
/// rather than an error — so both are tried, and the wrapper is decoded as a
/// struct (not as `[String: [T]]`, which fails the moment the object carries a
/// scalar key like `total`).
enum ListPayload {
    private struct Wrapper<T: Decodable>: Decodable { let list: [T]? }

    static func decode<T: Decodable>(_ type: T.Type, from decoder: Decoder) throws -> [T]? {
        if let wrapped = try? Wrapper<T>(from: decoder) { return wrapped.list }
        let c = try decoder.singleValueContainer()
        return try? c.decode([T].self)
    }
}

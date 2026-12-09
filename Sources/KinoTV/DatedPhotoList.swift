import SwiftUI

/// What a filtered list can be narrowed to. `title` and `matches` are the only
/// truth: a chip's label and the photographs behind it both come from here, so
/// adding a type is one case and no second place to remember.
enum PhotoTypeFilter: String, CaseIterable, Identifiable {
    case all, photo, video, live, raw

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .photo: return "照片"
        case .video: return "视频"
        case .live: return "实况"
        case .raw: return "RAW"
        }
    }

    func matches(_ photo: Photo) -> Bool {
        switch self {
        case .all: return true
        // A live photo is a still as well as a clip, and the server lists it
        // with the photographs, so it belongs under 照片 too.
        case .photo: return !photo.isVideo
        case .video: return photo.isVideo
        case .live: return photo.isLivePhoto
        case .raw: return photo.isRaw == true
        }
    }
}

/// One day of a filtered list, already cut and numbered.
struct PhotoDaySection: Identifiable {
    /// `yyyy-MM-dd`, or `unknown` for the photographs the server dated nothing.
    let id: String
    /// Nil for the unknown-date section: there is no day to head it with.
    let day: Date?
    let title: String
    let photos: [Photo]
    /// Where this day starts in the list the viewer steps through. The grid
    /// opens `startIndex + position`, so a tile opens the whole filtered list at
    /// the right photograph and the viewer can slide on into the next day.
    let startIndex: Int
}

enum PhotoTimeline {
    /// Newest day first, unknown dates last, newest photograph first inside a
    /// day.
    ///
    /// The server's own order is not trusted: `search/results` is the only
    /// endpoint that really filters, and what it returns is exactly the flat
    /// run of videos these screens exist to stop showing.
    static func sections(from photos: [Photo]) -> [PhotoDaySection] {
        var buckets: [String: [Photo]] = [:]
        var days: [String: Date] = [:]
        var unknown: [Photo] = []
        for photo in photos {
            guard let captured = photo.capturedAt else {
                unknown.append(photo)
                continue
            }
            let key = dayKey.string(from: captured)
            buckets[key, default: []].append(photo)
            days[key] = Calendar.current.startOfDay(for: captured)
        }

        var sections: [PhotoDaySection] = []
        var offset = 0
        let ordered = buckets.keys
            .compactMap { key in days[key].map { (key: key, day: $0) } }
            .sorted { $0.day > $1.day }
        for entry in ordered {
            let list = (buckets[entry.key] ?? []).sorted(by: newestFirst)
            sections.append(PhotoDaySection(id: entry.key, day: entry.day,
                                            title: DayLabel.text(entry.day, withMonth: true),
                                            photos: list, startIndex: offset))
            offset += list.count
        }
        if !unknown.isEmpty {
            let list = unknown.sorted(by: newestFirst)
            sections.append(PhotoDaySection(id: "unknown", day: nil, title: "未知日期",
                                            photos: list, startIndex: offset))
            offset += list.count
        }
        return sections
    }

    /// Descending by the moment it was taken, with the id breaking ties so two
    /// runs over the same list put the tiles in the same order.
    private static func newestFirst(_ a: Photo, _ b: Photo) -> Bool {
        switch (a.capturedAt, b.capturedAt) {
        case let (x?, y?): return x == y ? a.id > b.id : x > y
        case (nil, _?): return false
        case (_?, nil): return true
        default: return a.id > b.id
        }
    }

    /// `2026-12-06`: the section id, and the key two photographs share when they
    /// were taken on the same day.
    private static let dayKey: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

}

/// `12月6日 周日`, and `6日 周日` once the month has already been read.
///
/// A day used to sit under a 56pt month heading of its own, so every day cost
/// two lines before a photograph appeared. The month is a prefix on the first
/// day of that month now, and the day it belongs to carries it. Two screens read
/// days (the timeline and every filtered list), so the wording lives in one
/// place.
enum DayLabel {
    /// `12月6日 周日` for a day that starts a month, `6日 周日` for the rest.
    static func text(_ date: Date, withMonth: Bool) -> String {
        (withMonth ? full : short).string(from: date)
    }

    /// The timeline's day, which may have come from the server without a date.
    static func text(_ day: TimelineDay, withMonth: Bool) -> String {
        if let date = day.date { return text(date, withMonth: withMonth) }
        // No date, only the numbers the server did send.
        return withMonth ? "\(day.month)月\(day.day)日" : "\(day.day)日"
    }

    static func text(_ group: DayGroup, withMonth: Bool) -> String {
        text(group.day, withMonth: withMonth)
    }

    private static let full: DateFormatter = formatter("M月d日 EEE")
    private static let short: DateFormatter = formatter("d日 EEE")

    /// The library is read in Chinese everywhere else in this app, so the
    /// weekday comes from the same locale rather than the device's.
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = format
        return f
    }
}

/// A filtered list, month over day.
///
/// Every pushed screen that can hold more than one kind of thing uses this: the
/// favourites, an album, a person, a scene, a media type. Videos used to be laid
/// out flat among the photographs, which is unreadable on a TV and worse on a
/// screen that is all videos; a day is the unit a person remembers, so it is the
/// unit the list is built from.
///
/// The narrowing is the caller's: `filter` arrives from the rail the screen
/// draws over this list, and the same value decides how many days are left. The
/// row of type chips that used to sit above the first day is gone — it cost a
/// line of grid and a press to reach — and the rail behind the funnel says the
/// same thing without standing in the list.
struct DatedPhotoList: View {
    let photos: [Photo]
    let client: FnOSClient
    /// The focus-relay name shared by every day's grid and by the viewer's trip
    /// back. The days are told apart by their ranges, not by their names.
    var group: String = ""
    /// The type the rail above this list is set to. 全部 is no narrowing at all.
    var filter: PhotoTypeFilter = .all
    var emptyText = "没有符合筛选的照片"
    /// The focus anchor of the screen's own top control. The first day's up
    /// press lands there; a later day's lands on the day above it, which the
    /// grid finds by position.
    var navTarget: String?
    let onOpen: ([Photo], Int) -> Void

    /// What the list derives from its photographs: the days, and the flat run the
    /// viewer steps through.
    ///
    /// Both are a pass over up to 2,000 photographs with a sort inside each day,
    /// and they used to be worked out in `body`: every state change of the rail,
    /// the focus and the backdrop redid the whole sort. They are computed when the
    /// photographs or the narrowing change instead, and `body` only reads them.
    private struct Layout {
        var sections: [PhotoDaySection] = []
        var pageList: [Photo] = []
    }

    @State private var layout = Layout()

    var body: some View {
        VStack(alignment: .leading, spacing: TVTheme.sectionGap) {
            if layout.sections.isEmpty {
                Text(emptyText)
                    .font(TVTheme.body)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 40)
            }
            ForEach(Array(layout.sections.enumerated()), id: \.element.id) { index, section in
                VStack(alignment: .leading, spacing: TVTheme.dayGap) {
                    Text(heading(at: index, in: layout.sections))
                        .font(TVTheme.dayHeader)
                        .foregroundStyle(.secondary)
                    PhotoGrid(photos: section.photos, client: client, group: group,
                              indexOffset: section.startIndex, pageList: layout.pageList,
                              navTarget: navTarget, onOpen: onOpen)
                }
            }
        }
        // `initial` because the first day has to be on screen when the list
        // appears: without it an empty `layout` would draw the empty text over a
        // list that has rows.
        .onChange(of: photos, initial: true) { _, _ in rebuild() }
        .onChange(of: filter) { _, _ in rebuild() }
    }

    private func rebuild() {
        let filtered = filter == .all ? photos : photos.filter { filter.matches($0) }
        let sections = PhotoTimeline.sections(from: filtered)
        // The viewer walks the whole filtered list, not one day: opening a
        // photograph and pressing right steps on into the next day, the same
        // way it does from the timeline.
        layout = Layout(sections: sections, pageList: sections.flatMap(\.photos))
    }

    /// `12月6日 周日`, and `6日 周日` under it, so a day costs one line and still
    /// says which month it is in. The unknown-date section has no month, so it
    /// is headed by its own title.
    private func heading(at index: Int, in sections: [PhotoDaySection]) -> String {
        guard let day = sections[index].day else { return sections[index].title }
        return DayLabel.text(day, withMonth: startsMonth(at: index, in: sections))
    }

    /// True when this day opens a month: the first day of the list, or the
    /// first day whose month differs from the day above it.
    ///
    /// Compared by year and month: December 2025 followed by December 2024 are
    /// the same month number and both have to say so.
    private func startsMonth(at index: Int, in sections: [PhotoDaySection]) -> Bool {
        guard let day = sections[index].day else { return false }
        guard index > 0, let previous = sections[index - 1].day else { return true }
        let parts = Calendar.current.dateComponents([.year, .month], from: day)
        let before = Calendar.current.dateComponents([.year, .month], from: previous)
        return parts.year != before.year || parts.month != before.month
    }
}

import Foundation
import Observation

/// One day on the timeline, ready to be headed by its own title.
struct DayGroup: Identifiable {
    let day: TimelineDay
    let id: String
    let title: String

    init(_ day: TimelineDay) {
        self.day = day
        self.id = day.id
        self.title = day.date.map(Self.header.string(from:)) ?? "\(day.month)月\(day.day)日"
    }

    /// `12月6日 周日`. The library is read in Chinese everywhere else in this
    /// app, so the weekday comes from the same locale rather than the device's.
    private static let header: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEE"
        return f
    }()
}

/// A month and the days inside it. The server hands back a flat list of days;
/// the header a person reads is a month, so the hierarchy is built once here
/// instead of being re-derived while scrolling.
struct MonthSection: Identifiable {
    let id: String
    let title: String
    let days: [DayGroup]
}

/// The library, month over day.
@MainActor
@Observable
final class TimelineStore {

    enum Phase: Equatable {
        case signedOut
        case loading
        case ready
        case failed(String)
    }

    private(set) var phase: Phase = .signedOut
    private(set) var months: [MonthSection] = []
    private(set) var client: FnOSClient?
    private(set) var serverLabel = ""
    private(set) var dayCount = 0

    /// A day's photographs are fetched when that day scrolls into view, not up
    /// front: the server reports years of days, and asking for all of them at
    /// once would be a thousand requests before the first picture appears.
    private var photosByDay: [String: [Photo]] = [:]

    /// The one entry point the app calls at launch. It is the debug scaffold
    /// today and becomes "restore the session" once login exists.
    func start() async {
        guard let injected = DebugSession.injected else { return }
        await adopt(injected)
    }

    func adopt(_ client: FnOSClient) async {
        self.client = client
        serverLabel = client.base.host ?? client.base.absoluteString
        await reload()
    }

    func reload() async {
        guard let client else { return }
        phase = .loading
        photosByDay = [:]
        do {
            let page = try await client.galleryTimeline()
            let days = page.list ?? []
            months = Self.months(from: days)
            dayCount = days.count
            phase = .ready
        } catch {
            phase = .failed(Self.message(error))
        }
    }

    /// `start_time` / `end_time` with underscores and `mode=index` are what this
    /// endpoint accepts; the camelCase the album endpoints use is rejected as
    /// `code 400 invalid params`.
    func photos(for day: DayGroup) async -> [Photo] {
        if let cached = photosByDay[day.id] { return cached }
        guard let client, let date = day.day.date else { return [] }
        do {
            let page = try await client.gallery(
                from: FnOSDate.startOfDay(date),
                to: FnOSDate.endOfDay(date),
                limit: 500
            )
            let list = page.list ?? []
            photosByDay[day.id] = list
            return list
        } catch {
            return []
        }
    }

    /// The day before or after `day`, so the viewer can slide out of one day
    /// and into the next instead of stopping at midnight. Timeline order is
    /// newest first, so offset +1 walks towards older photographs.
    func day(offsetBy offset: Int, from day: DayGroup) -> DayGroup? {
        let flat = months.flatMap(\.days)
        guard let i = flat.firstIndex(where: { $0.id == day.id }) else { return nil }
        let j = i + offset
        return flat.indices.contains(j) ? flat[j] : nil
    }

    /// Newest first, as the server returns them, so a month is contiguous and
    /// only the boundary needs comparing. Ages never appear here: they belong to
    /// a growth album, which is not part of this screen.
    private static func months(from days: [TimelineDay]) -> [MonthSection] {
        var out: [MonthSection] = []
        var open: (id: String, title: String, days: [DayGroup])?
        for day in days {
            let id = String(format: "%04d-%02d", day.year, day.month)
            if var current = open, current.id == id {
                current.days.append(DayGroup(day))
                open = current
            } else {
                if let current = open {
                    out.append(MonthSection(id: current.id, title: current.title, days: current.days))
                }
                open = (id, "\(day.month)月", [DayGroup(day)])
            }
        }
        if let current = open {
            out.append(MonthSection(id: current.id, title: current.title, days: current.days))
        }
        return out
    }

    /// A network failure arrives as a bare `URLError`, and `String(describing:)`
    /// on one is a paragraph no one reads on a TV. `localizedDescription` is the
    /// one short sentence the system already has for it.
    private static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    #if DEBUG
    /// Verification aid for the simulator build only.
    /// The whole newest day, so a verification run can open the viewer with a
    /// list behind it and exercise stepping.
    func newestDay() async -> DayGroup? {
        months.first?.days.first
    }

    func newestPhoto() async -> Photo? {
        guard let day = months.first?.days.first else { return nil }
        return await photos(for: day).first
    }
    #endif
}

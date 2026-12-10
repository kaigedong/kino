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
        // The same words a day heading uses, from the one place that has them:
        // the viewer's own line says `12月6日 周日` because the heading does.
        self.title = DayLabel.text(day, withMonth: true)
    }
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
    private(set) var dayCount = 0
    /// Bumped on every reload and every refresh. A day that is already on screen
    /// watches it and re-fetches, which is how a deleted photograph actually
    /// disappears from the grid instead of waiting for the app to be relaunched.
    private(set) var generation = 0

    /// A day's photographs are fetched when that day scrolls into view, not up
    /// front: the server reports years of days, and asking for all of them at
    /// once would be a thousand requests before the first picture appears.
    private var photosByDay: [String: [Photo]] = [:]

    /// Runs fetched for the rail, keyed by scope, type and generation.
    private var narrowedRuns: [String: [Photo]] = [:]

    /// The types the library holds, from the server's own media counts.
    ///
    /// A type the library has none of is a row that can only come back empty, so
    /// the rail must not draw it — and the only count the app has without asking
    /// for each list one by one is `media_category/list`, which the 分类 tab
    /// already reads. A failed lookup offers every type rather than none: losing
    /// the control is worse than a row that turns out to be empty.
    private var knownTypes: [PhotoTypeFilter]?

    func availableTypes() async -> [PhotoTypeFilter] {
        if let knownTypes { return knownTypes }
        guard let client else { return PhotoTypeFilter.allCases }
        let categories = (try? await client.mediaCategories()) ?? []
        guard !categories.isEmpty else { return PhotoTypeFilter.allCases }
        // The numbers are the web app's own map: 1 photo, 2 video, 3 live photo,
        // 5 raw. The rest (gif, panorama, screenshot) have no row in the rail.
        let typeOf: [Int: PhotoTypeFilter] = [1: .photo, 2: .video, 3: .live, 5: .raw]
        let present = categories.compactMap { category -> PhotoTypeFilter? in
            guard category.count > 0, let type = typeOf[category.category] else { return nil }
            return type
        }
        let types = PhotoTypeFilter.allCases.filter { $0 == .all || present.contains($0) }
        // Same rule as the narrowed runs: a lookup that was cancelled has not
        // learned what this library holds, and caching the answer would leave
        // the rail wrong for the rest of the session.
        guard !Task.isCancelled else { return types }
        knownTypes = types
        return types
    }

    /// The timeline narrowed by the rail.
    ///
    /// This is a fetch, not a filter over what the timeline already holds. Every
    /// filter parameter on `gallery/getList` is accepted and ignored — a `视频`
    /// row answered from the days already loaded would show the videos of four
    /// days and call it the library. `search/results` is the only endpoint that
    /// really narrows, and it is the one the 媒体类型 screen already uses.
    ///
    /// 收藏 is the exception: it arrives whole in one request, so narrowing it in
    /// memory is complete rather than partial.
    func narrowedPhotos(scope: PhotoScope, type: PhotoTypeFilter) async -> [Photo] {
        guard let client else { return [] }
        let key = "\(scope.rawValue)|\(type.rawValue)|\(generation)"
        if let cached = narrowedRuns[key] { return cached }

        var list: [Photo] = []
        if scope == .favorites {
            // The same call the 收藏 screen made, so the two agree on what is in
            // there. The server caps the page, and 收藏 is small.
            list = ((try? await client.gallery(limit: 500, favoritesOnly: true))?.list) ?? []
            if type != .all { list = list.filter { type.matches($0) } }
        } else if let token = type.fileTypeToken {
            list = ((try? await client.search(
                filters: [.init(name: "file_type", value: token)]))?.list) ?? []
        }
        // `try?` turns a cancelled request into the same `nil` a failed one
        // gives, and the rail changes its key the moment the type does — so this
        // task is cancelled routinely, not exceptionally. An empty list written
        // under the key would be permanent: 视频 would say the library has none
        // until a write in the viewer moved `generation`. A cancelled fetch has
        // learned nothing, so it remembers nothing.
        guard !Task.isCancelled else { return narrowedRuns[key] ?? [] }
        narrowedRuns[key] = list
        return list
    }

    /// The one entry point the app calls at launch.
    ///
    /// A saved sign-in is restored here, before the sign-in screen is drawn, so
    /// a build someone sideloaded over another one opens on the library instead
    /// of a form. The password is only kept in the keychain (`SessionVault`);
    /// nothing about it reaches the screen.
    func start() async {
        if let injected = DebugSession.injected {
            await adopt(injected)
            return
        }
        guard let saved = SessionVault.load() else { return }
        guard let url = URL(string: saved.base), url.host != nil else {
            SessionVault.clear()
            return
        }

        // The screen says "正在读取时间轴…" while the handshake runs, which is
        // the honest thing to say: this is slower than reading a cookie, and a
        // person watching should not think the app forgot who they are.
        phase = .loading
        do {
            let session = try await NativeLogin.signIn(
                base: url, account: saved.account, password: saved.password)
            await adopt(FnOSClient(base: url, cookie: session.cookie))
        } catch {
            // Falling back to the form is right for a changed password as well
            // as for a server that is simply off; the fields are prefilled from
            // the same record, so the address is never retyped.
            phase = .signedOut
        }
    }

    /// Takes over a client that already carries a session. The launch restore,
    /// the sign-in screen and 设置 → 账户 → 切换账号 / 服务器 all arrive here.
    ///
    /// `keepingScreen` is the difference between arriving and switching. At
    /// launch there is no library on screen worth saving, so `reload()` runs and
    /// its `.loading` is what draws the spinner. A switch happens over a live
    /// library: raising `.loading` there would have `RootView` swap the whole tab
    /// bar for that spinner and take the section, the pushed screen and the
    /// highlight with it — the mistake `refresh()` was written to avoid. So the
    /// library is re-read the same way: same cache reset, same `generation` bump
    /// so mounted lists fetch the new account's photographs, `phase` left alone.
    func adopt(_ client: FnOSClient, keepingScreen: Bool = false) async {
        self.client = client
        // The media types the last server reported are not this one's, and the
        // filter rail must not offer a row the new library has none of.
        knownTypes = nil
        if keepingScreen {
            await refresh()
        } else {
            await reload()
        }
    }

    func reload() async {
        guard let client else { return }
        phase = .loading
        photosByDay = [:]
        narrowedRuns = [:]
        generation += 1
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

    /// Re-reads the library without taking the screen away.
    ///
    /// Every write in the viewer comes through here, and `reload()` cannot do
    /// it: that one sets `.loading`, `RootView` swaps the whole tab bar out for
    /// the spinner, and the section, the pushed screen, the highlight and the
    /// open photograph all go with it — a press on 收藏 put the person back at
    /// the top of 照片. `phase` stays `.ready`, so nothing behind the viewer is
    /// rebuilt, and the two things a write really changed are fetched again:
    /// the days (`months`, `dayCount`) here, and each mounted day's
    /// photographs, which re-fetch because `generation` moved.
    ///
    /// A failed re-read leaves the old list alone. Emptying a screen someone is
    /// looking at says "your library is gone" when the truth is one request.
    func refresh() async {
        guard let client else { return }
        photosByDay = [:]
        narrowedRuns = [:]
        generation += 1
        do {
            let page = try await client.galleryTimeline()
            let days = page.list ?? []
            months = Self.months(from: days)
            dayCount = days.count
            phase = .ready
        } catch {
            // Keep what is on screen; the next write, or a launch, tries again.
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
            // The failure path already writes nothing; this covers the other
            // half of the same rule, so no cache in this store is ever written
            // by a task that was cancelled while it waited.
            guard !Task.isCancelled else { return list }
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

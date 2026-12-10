import SwiftUI

/// Whether the viewer can walk past the end of the run it was opened on.
///
/// It has to be able to answer more than once — sliding from 12月7日 into 12月6日
/// and then into 12月5日 — so the thing behind it is an object with a position,
/// not a closure over a captured value.
///
/// The `origin` it answers with is the grid of the day it landed on, not the one
/// the viewer was opened from: after crossing midnight the person is looking at
/// another day's grid, and closing has to return the highlight there.
typealias ViewerExtend = (_ direction: Int) async -> (photos: [Photo], index: Int, label: String?, origin: String)?

/// Walks the library's days for the viewer: the timeline itself has no fixed
/// list of photographs to hand over, only days that each fetch their own.
@MainActor
@Observable
final class DayWalker {
    private let store: TimelineStore
    private var day: DayGroup

    init(day: DayGroup, store: TimelineStore) {
        self.day = day
        self.store = store
    }

    func step(_ direction: Int) async -> (photos: [Photo], index: Int, label: String?, origin: String)? {
        guard let next = store.day(offsetBy: direction, from: day) else { return nil }
        let photos = await store.photos(for: next)
        guard !photos.isEmpty else { return nil }
        day = next
        return (photos, direction > 0 ? 0 : photos.count - 1, next.title,
                TimelineScreen.group(for: next))
    }
}

/// The same walk inside one album: its days are scoped to the album, so they
/// cannot come from the library's timeline.
@MainActor
@Observable
final class AlbumDayWalker {
    private let client: FnOSClient
    private let albumId: Int
    private let days: [TimelineDay]
    private var position: Int

    init(client: FnOSClient, albumId: Int, days: [TimelineDay], position: Int) {
        self.client = client
        self.albumId = albumId
        self.days = days
        self.position = position
    }

    func step(_ direction: Int) async -> (photos: [Photo], index: Int, label: String?, origin: String)? {
        let next = position + direction
        guard days.indices.contains(next) else { return nil }
        let day = days[next]
        guard let date = day.date else { return nil }
        guard let page = try? await client.albumDay(
            albumId: albumId,
            from: FnOSDate.startOfDay(date),
            to: FnOSDate.endOfDay(date)
        ), let photos = page.list, !photos.isEmpty else { return nil }
        position = next
        // The day's own grid in this album, named exactly as `GrowthDayBlock`
        // names it when it opens the viewer.
        return (photos, direction > 0 ? 0 : photos.count - 1,
                GrowthAlbumScreen.dayLabel(day),
                GrowthAlbumScreen.group(albumId: albumId, day: day.id))
    }
}

/// A growth album, month over day: the age in years is the section header and
/// each day carries the exact age beside its date.
///
/// This is the one screen where the library is not grouped by calendar month.
/// A child's first three years are the interesting part of the album, and "2 岁
/// 17 天" says something that "12月7日" cannot.
struct GrowthAlbumScreen: View {
    let album: Album
    let client: FnOSClient
    let onOpen: (ViewerRequest) -> Void
    var onBack: (() -> Void)?

    @State private var years: [AgeSection] = []
    @State private var flatDays: [TimelineDay] = []
    @State private var loaded = false

    @Environment(FocusRelay.self) private var relay

    /// The focus identity of one day's grid inside this album. The viewer
    /// reports it back so closing returns to the day that was opened; every day
    /// of the album is its own grid and they are all on screen at once, so a
    /// bare index would be claimed by whichever grid came first.
    static func group(albumId: Int, day: String) -> String { "growth:\(albumId):\(day)" }

    struct AgeSection: Identifiable {
        let year: Int
        let days: [TimelineDay]
        var id: Int { year }
        var title: String { "\(year) 岁" }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TVTheme.sectionGap) {
                HStack(alignment: .center, spacing: 22) {
                    if let onBack {
                        // Hosted so an up press out of the first day's grid names
                        // this screen's own top control.
                        FocusAnchor(key: Self.navKey, size: nil, anchors: .shared) {
                            BackChip(action: onBack)
                        }
                    }
                    SectionHeader(title: album.name, subtitle: subtitle, compact: true)
                    Spacer(minLength: 0)
                }
                .padding(.top, TVTheme.topPadding)

                if loaded && years.isEmpty {
                    Text("这个相册还没有照片")
                        .font(TVTheme.body).foregroundStyle(.tertiary)
                        .padding(.top, 40)
                }

                ForEach(years) { section in
                    VStack(alignment: .leading, spacing: TVTheme.sectionGap) {
                        // An age is not a month: it does not merge into the day
                        // below it, so it keeps a heading of its own — one step
                        // down from a tab root's, because the days under it are
                        // the screen.
                        Text(section.title).font(TVTheme.title)
                        ForEach(section.days) { day in
                            GrowthDayBlock(
                                day: day,
                                position: flatDays.firstIndex(where: { $0.id == day.id }) ?? 0,
                                albumId: album.albumId,
                                days: flatDays,
                                client: client,
                                navTarget: Self.navKey,
                                onOpen: onOpen
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, TVTheme.gutter)
            .padding(.bottom, 60)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onExitCommand {
            if let onBack { onBack() }
        }
        .task {
            guard let page = await client.albumTimeline(albumId: album.albumId) else {
                loaded = true
                return
            }
            let days = page.list ?? []
            flatDays = days
            years = Self.sections(from: days)
            loaded = true
            // The highlight belongs on the first photograph of the first day,
            // not on the tab bar the screen was pushed from. The grid claims
            // this when its own day finishes loading.
            if let first = days.first {
                relay.focus(.cell(group: Self.group(albumId: album.albumId,
                                                    day: first.id), index: 0))
            }
        }
    }

    private var subtitle: String? {
        guard let birthday = album.birthday, !birthday.isEmpty else { return nil }
        return "生日 \(birthday)"
    }

    /// The focus anchor of 返回, for the first day's grid.
    static let navKey = "nav:growth"

    /// Newest day first, exactly as the server returns it, so a year only has to
    /// be compared with the one before it.
    private static func sections(from days: [TimelineDay]) -> [AgeSection] {
        var out: [AgeSection] = []
        var open: (year: Int, days: [TimelineDay])?
        for day in days {
            let year = day.babyYear ?? 0
            if var current = open, current.year == year {
                current.days.append(day)
                open = current
            } else {
                if let current = open {
                    out.append(AgeSection(year: current.year, days: current.days))
                }
                open = (year, [day])
            }
        }
        if let current = open {
            out.append(AgeSection(year: current.year, days: current.days))
        }
        return out
    }

    /// `2 岁 17 天 · 12月6日 周日`
    static func dayLabel(_ day: TimelineDay) -> String {
        let date = day.date.map(Self.header.string(from:)) ?? "\(day.month)月\(day.day)日"
        guard let age = day.ageLabel else { return date }
        return "\(age) · \(date)"
    }

    private static let header: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEE"
        return f
    }()
}

private struct GrowthDayBlock: View {
    let day: TimelineDay
    let position: Int
    let albumId: Int
    let days: [TimelineDay]
    let client: FnOSClient
    /// Where an up press out of this day's first row lands. The first day names
    /// 返回; a later day finds the day above it by position.
    let navTarget: String
    let onOpen: (ViewerRequest) -> Void

    @State private var photos: [Photo] = []

    var body: some View {
        VStack(alignment: .leading, spacing: TVTheme.dayGap) {
            Text(GrowthAlbumScreen.dayLabel(day))
                .font(TVTheme.dayHeader)
                .foregroundStyle(.secondary)

            if photos.isEmpty {
                ProgressView()
            } else {
                PhotoGrid(photos: photos, client: client,
                          group: GrowthAlbumScreen.group(albumId: albumId, day: day.id),
                          navTarget: navTarget) { list, index in
                    let walker = AlbumDayWalker(client: client, albumId: albumId,
                                                days: days, position: position)
                    onOpen(ViewerRequest(photos: list, index: index,
                                         label: GrowthAlbumScreen.dayLabel(day),
                                         origin: GrowthAlbumScreen.group(albumId: albumId,
                                                                         day: day.id),
                                         extend: { direction in await walker.step(direction) }))
                }
            }
        }
        .task(id: day.id) {
            guard let date = day.date else { return }
            if let page = try? await client.albumDay(
                albumId: albumId,
                from: FnOSDate.startOfDay(date),
                to: FnOSDate.endOfDay(date)
            ) {
                photos = page.list ?? []
            }
        }
    }
}

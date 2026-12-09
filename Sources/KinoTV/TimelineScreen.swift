import SwiftUI

/// 照片, grouped month then day, with the filter rail over it.
///
/// The focus engine does the navigation: every photograph is a `Button` in a
/// grid, so the system's own spatial movement and focus animation apply. Nothing
/// here computes a neighbour.
///
/// The header is one line, and that is the point of it. A 40pt title, a row of
/// six shortcuts, a 56pt month and a 27pt day between them used to hold the
/// first photograph 330pt down the screen — a third of a TV showing nothing.
/// The shortcut row is gone, the month moved into the day it belongs to, and
/// what is left is a title that names the tab it is already in plus the two
/// icons that open things: the filter rail and the slideshow.
///
/// The rail is the one place 范围 lives (全部 or 收藏). 收藏 used to be a shortcut
/// chip that pushed a screen of its own; it is now a row that narrows this
/// timeline, so the photographs stay in the same grid and the viewer keeps
/// working across them.
struct TimelineScreen: View {
    let months: [MonthSection]
    let client: FnOSClient
    let dayCount: Int
    /// A control for the header's trailing corner.
    var trailing: AnyView?
    let onOpen: ([Photo], Int, DayGroup) -> Void
    /// Opening a tile of a narrowed run. There is no day to walk into: the whole
    /// run arrived in one request, so it is its own page list.
    let onOpenRun: ([Photo], Int) -> Void

    @Environment(TimelineStore.self) private var store

    /// What the rail is set to. Kept here rather than in the tab bar so closing
    /// the rail does not lose it, and so another tab's list is unaffected.
    @State private var scope: PhotoScope = .all
    @State private var type: PhotoTypeFilter = .all
    @State private var railOpen = false
    /// What the rail can offer, from the server's own media counts.
    @State private var types: [PhotoTypeFilter] = PhotoTypeFilter.allCases
    /// The narrowed run, once it has been fetched.
    @State private var narrowed: [Photo] = []
    @State private var loading = false

    /// One focus-relay name for the narrowed run: it is one list, not one per day.
    static let narrowedGroup = "timeline:narrowed"
    private static let funnelKey = "rail:timeline"

    /// True when the rail asks for something the per-day timeline cannot answer,
    /// which is every case except 全部 over 全部.
    private var narrowedOn: Bool { scope != .all || type != .all }

    /// Refetching hangs on this: the narrowing, or a write in the viewer.
    private var fetchKey: String {
        "\(scope.rawValue)|\(type.rawValue)|\(store.generation)"
    }

    private var countLabel: String {
        narrowedOn ? "\(narrowed.count) 张" : "\(dayCount) 天"
    }

    var body: some View {
        FilterRailLayer(open: $railOpen, scope: .all,
                        chosenScope: $scope, chosenType: $type,
                        types: types, funnelKey: Self.funnelKey,
                        gridTarget: gridTarget) {
            ScrollView {
                // The header sits above the lazy stack instead of inside it:
                // the focus engine links a control to the grid when they are
                // siblings in one container, and inside a LazyVStack the header
                // button was skipped and "up" went to the tab bar. The months
                // stay lazy, so a thousand days still do not mount.
                VStack(alignment: .leading, spacing: TVTheme.sectionGap) {
                    header
                    if narrowedOn {
                        narrowedList
                    } else {
                        LazyVStack(alignment: .leading, spacing: TVTheme.sectionGap) {
                            ForEach(months) { month in
                                MonthBlock(month: month, client: client, onOpen: onOpen)
                            }
                        }
                    }
                }
                .padding(.horizontal, TVTheme.gutter)
                .padding(.top, TVTheme.topPadding)
                .padding(.bottom, 40)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .task {
            types = await store.availableTypes()
        }
        // `search/results` is the only endpoint that honours a type, so a
        // narrowing is a fetch, not a filter over the days already loaded. The
        // id carries the generation so a write in the viewer re-reads the run.
        .task(id: fetchKey) {
            guard narrowedOn else {
                narrowed = []
                return
            }
            loading = true
            narrowed = await store.narrowedPhotos(scope: scope, type: type)
            loading = false
        }
    }

    /// The focus identity of one day's grid. The viewer reports this back when
    /// it closes, so the highlight returns to the day the person was looking at
    /// rather than to the first grid the focus engine can find.
    static func group(for day: DayGroup) -> String { "timeline:\(day.id)" }

    /// Where a right press out of the rail puts the highlight: the first tile of
    /// whatever the timeline is showing. A narrowing that came back with nothing
    /// has no tile to take it, and a request nobody can consume leaves the screen
    /// with no highlight at all, so the funnel takes it back instead.
    private var gridTarget: FocusRelay.Target {
        if narrowedOn {
            return narrowed.isEmpty
                ? .control(Self.funnelKey)
                : .cell(group: Self.narrowedGroup, index: 0)
        }
        if let day = months.first?.days.first { return .cell(group: Self.group(for: day), index: 0) }
        return .control(Self.funnelKey)
    }

    /// `照片 1,522 天`, the funnel, and the slideshow.
    ///
    /// The title is quiet rather than gone: the tab bar says 照片 too, but a
    /// screen with no title at all reads as a mistake, and the count beside it
    /// is the only place the size of the library is stated.
    private var header: some View {
        HStack(spacing: 14) {
            // A filter lives behind Play/Pause. The hint is a label, not a
            // button: a focusable control in this header was never in the focus
            // graph (up from the first tile went to the tab bar), and a visible
            // control the remote cannot land on is a fake entry.
            Image(systemName: FilterRail.symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text("照片").font(TVTheme.listTitle)
            Text(countLabel)
                .font(TVTheme.small)
                .foregroundStyle(.tertiary)
            Text("播放键筛选")
                .font(TVTheme.small)
                .foregroundStyle(.quaternary)
            Spacer(minLength: 0)
        }
        .overlay(alignment: .trailing) {
            if let trailing { trailing }
        }
    }

    /// The narrowed run, day by day. `DatedPhotoList` draws the month and day
    /// headings, so a filtered timeline reads exactly like an unfiltered one.
    @ViewBuilder
    private var narrowedList: some View {
        if loading && narrowed.isEmpty {
            ProgressView().padding(.top, 60)
        } else if narrowed.isEmpty {
            Text(emptyText)
                .font(TVTheme.body)
                .foregroundStyle(.tertiary)
                .padding(.top, 40)
        } else {
            DatedPhotoList(photos: narrowed, client: client, group: Self.narrowedGroup,
                           onOpen: onOpenRun)
        }
    }

    private var emptyText: String {
        if scope == .favorites {
            return type == .all ? "还没有收藏的照片" : "收藏里没有\(type.title)"
        }
        return "没有\(type.title)"
    }
}

/// One month, as the days in it. The month has no heading of its own any more:
/// its first day is headed `12月6日 周日` and the rest of the month is just the
/// date, so the calendar is still readable while scrolling without a 56pt line
/// standing between two days' photographs.
private struct MonthBlock: View {
    let month: MonthSection
    let client: FnOSClient
    let onOpen: ([Photo], Int, DayGroup) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: TVTheme.sectionGap) {
            ForEach(Array(month.days.enumerated()), id: \.element.id) { position, day in
                DayBlock(day: day,
                         // The month is said once, on the day it starts.
                         withMonth: position == 0,
                         client: client,
                         onOpen: onOpen)
            }
        }
    }
}

private struct DayBlock: View {
    let day: DayGroup
    let withMonth: Bool
    let client: FnOSClient
    let onOpen: ([Photo], Int, DayGroup) -> Void

    @Environment(TimelineStore.self) private var store
    @State private var photos: [Photo] = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: TVTheme.dayGap) {
            Text(DayLabel.text(day, withMonth: withMonth))
                .font(TVTheme.dayHeader)
                .foregroundStyle(.secondary)

            // The same grid the pushed screens use, so a day keeps its
            // highlight when the viewer closes and a video's badge looks the
            // same here as it does inside an album.
            if photos.isEmpty {
                if loaded {
                    Text("这一天没有可显示的照片")
                        .font(TVTheme.meta)
                        .foregroundStyle(.tertiary)
                }
            } else {
                PhotoGrid(photos: photos, client: client,
                          group: TimelineScreen.group(for: day)) { list, index in
                    onOpen(list, index, day)
                }
            }
        }
        // The id carries the refresh counter as well as the day: a day that is
        // already on screen has to fetch again after a write in the viewer, or
        // a deleted photograph stays in its grid until the app is relaunched.
        // The day is part of it because these views are the same type in a
        // `ForEach` and must not be confused for one another.
        .task(id: "\(day.id)#\(store.generation)") {
            photos = await store.photos(for: day)
            loaded = true
        }
    }
}

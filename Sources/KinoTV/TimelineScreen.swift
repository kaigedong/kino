import SwiftUI

/// 照片, grouped month then day.
///
/// The focus engine does the navigation: every photograph is a `Button` in a
/// grid, so the system's own spatial movement and focus animation apply. Nothing
/// here computes a neighbour.
///
/// The header is one line, and that is the point of it. A 40pt title, a row of
/// six shortcuts, a 56pt month and a 27pt day between them used to hold the
/// first photograph 330pt down the screen — a third of a TV showing nothing.
/// The shortcut row is gone (its entries belong to the filter rail), the month
/// moved into the day it belongs to, and what is left is a title that names the
/// tab it is already in.
struct TimelineScreen: View {
    let months: [MonthSection]
    let client: FnOSClient
    let dayCount: Int
    /// A control for the header's trailing corner.
    var trailing: AnyView?
    let onOpen: ([Photo], Int, DayGroup) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: TVTheme.sectionGap) {
                header
                ForEach(months) { month in
                    MonthBlock(month: month, client: client, onOpen: onOpen)
                }

            }
            .padding(.horizontal, TVTheme.gutter)
            .padding(.top, TVTheme.topPadding)
            .padding(.bottom, 40)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    /// The focus identity of one day's grid. The viewer reports this back when
    /// it closes, so the highlight returns to the day the person was looking at
    /// rather than to the first grid the focus engine can find.
    static func group(for day: DayGroup) -> String { "timeline:\(day.id)" }

    /// `照片 1,522 天`, and the one control the tab still needs.
    ///
    /// The title is quiet rather than gone: the tab bar says 照片 too, but a
    /// screen with no title at all reads as a mistake, and the count beside it
    /// is the only place the size of the library is stated.
    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            Text("照片").font(TVTheme.listTitle)
            Text("\(dayCount) 天")
                .font(TVTheme.small)
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        // Hanging on the line rather than standing in it: a focusable button is
        // 48pt tall and would hold the whole row at 48, which is one row of
        // photographs' worth of screen for a single control.
        .overlay(alignment: .trailing) {
            if let trailing { trailing }
        }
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

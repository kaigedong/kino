import SwiftUI

/// 照片, grouped month then day.
///
/// The focus engine does the navigation: every photograph is a `Button` in a
/// grid, so the system's own spatial movement and focus animation apply. Nothing
/// here computes a neighbour.
struct TimelineScreen: View {
    let months: [MonthSection]
    let client: FnOSClient
    let serverLabel: String
    let dayCount: Int
    /// A control for the header's trailing corner.
    var trailing: AnyView?
    /// The shortcut row under the header: 收藏 and the media types.
    var chips: AnyView?
    let onOpen: ([Photo], Int, DayGroup) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: TVTheme.sectionGap) {
                header
                if let chips {
                    chips
                }
                ForEach(months) { month in
                    MonthBlock(month: month, client: client, onOpen: onOpen)
                }

            }
            .padding(.horizontal, TVTheme.gutter)
            .padding(.vertical, 40)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    /// The focus identity of one day's grid. The viewer reports this back when
    /// it closes, so the highlight returns to the day the person was looking at
    /// rather than to the first grid the focus engine can find.
    static func group(for day: DayGroup) -> String { "timeline:\(day.id)" }

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            Text("照片").font(TVTheme.display)
            Text("\(dayCount) 天").font(TVTheme.meta).foregroundStyle(.tertiary)
            Spacer(minLength: 0)
            if let trailing { trailing }
            Text(serverLabel)
                .font(TVTheme.meta)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .kinoGlassCapsule()
        }
    }
}

private struct MonthBlock: View {
    let month: MonthSection
    let client: FnOSClient
    let onOpen: ([Photo], Int, DayGroup) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(month.title).font(TVTheme.monthHeader)
            ForEach(month.days) { day in
                DayBlock(day: day, client: client, onOpen: onOpen)
            }
        }
    }
}

private struct DayBlock: View {
    let day: DayGroup
    let client: FnOSClient
    let onOpen: ([Photo], Int, DayGroup) -> Void

    @Environment(TimelineStore.self) private var store
    @State private var photos: [Photo] = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(day.title).font(TVTheme.dayHeader).foregroundStyle(.secondary)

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

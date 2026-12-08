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

    // The column is exactly one tile wide. Padding inside the button would make
    // the button wider than its column, and the cells would overlap each other —
    // that is what pushed the focus platter onto the neighbours. The room the
    // focused card needs to grow is the gap between the columns instead.
    private static let columns = [
        GridItem(.adaptive(minimum: TVTheme.tile, maximum: TVTheme.tile), spacing: TVTheme.tileGap)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(day.title).font(TVTheme.dayHeader).foregroundStyle(.secondary)

            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: TVTheme.tileGap) {
                ForEach(Array(photos.enumerated()), id: \.element.id) { position, photo in
                    Button {
                        onOpen(photos, position, day)
                    } label: {
                        RemoteImage(path: photo.thumbPath(.s, client), client: client)
                            .frame(width: TVTheme.tile, height: TVTheme.tile)
                            .clipShape(.rect(cornerRadius: TVTheme.rTile))
                            .overlay(alignment: .topTrailing) {
                                if photo.isLivePhoto {
                                    ZStack {
                                        Circle().fill(.black.opacity(0.55))
                                        Image(systemName: "livephoto")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(.white)
                                    }
                                    .frame(width: 26, height: 26)
                                    .padding(9)
                                }
                            }
                    }
                    .buttonStyle(.card)
                }
            }

            if loaded && photos.isEmpty {
                Text("这一天没有可显示的照片")
                    .font(TVTheme.meta)
                    .foregroundStyle(.tertiary)
            }
        }
        .task(id: day.id) {
            photos = await store.photos(for: day)
            loaded = true
        }
    }
}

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
    let onOpen: ([Photo], Int) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: TVTheme.sectionGap) {
                header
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
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text("照片").font(TVTheme.display)
            Text("\(dayCount) 天").font(TVTheme.meta).foregroundStyle(.tertiary)
            Spacer(minLength: 0)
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
    let onOpen: ([Photo], Int) -> Void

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
    let onOpen: ([Photo], Int) -> Void

    @Environment(TimelineStore.self) private var store
    @State private var photos: [Photo] = []
    @State private var loaded = false

    private static let columns = [
        GridItem(.adaptive(minimum: TVTheme.tile, maximum: TVTheme.tile), spacing: TVTheme.tileGap)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(day.title).font(TVTheme.dayHeader).foregroundStyle(.secondary)

            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: TVTheme.tileGap) {
                ForEach(Array(photos.enumerated()), id: \.element.id) { position, photo in
                    Button {
                        onOpen(photos, position)
                    } label: {
                        RemoteImage(path: photo.thumbPath(.s, client), client: client)
                            .frame(width: TVTheme.tile, height: TVTheme.tile)
                            .clipShape(.rect(cornerRadius: TVTheme.rTile))
                            .overlay(alignment: .topTrailing) {
                                if photo.isLivePhoto {
                                    ZStack {
                                        Circle().fill(.black.opacity(0.55))
                                        Image(systemName: "livephoto")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.white)
                                    }
                                    .frame(width: 22, height: 22)
                                    .padding(8)
                                }
                            }
                            // tvOS card focus draws a platter outside the
                            // content's frame. Without room reserved for it, the
                            // platter of the first row covers the day header.
                            .padding(10)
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

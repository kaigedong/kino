import SwiftUI

/// One square photograph in a grid, drawn the same way everywhere so a
/// photograph looks the same whether it was found in the timeline, an album or
/// a category.
struct PhotoTile: View {
    let photo: Photo
    let client: FnOSClient
    var size: CGFloat = TVTheme.tile

    var body: some View {
        RemoteImage(path: photo.thumbPath(.s, client), client: client)
            .frame(width: size, height: size)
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
                } else if photo.isVideo {
                    ZStack {
                        Circle().fill(.black.opacity(0.55))
                        Image(systemName: "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 26, height: 26)
                    .padding(9)
                }
            }
    }
}

/// A grid of photographs that are not one day: an album, a person, a category,
/// a search result. The viewer steps through exactly this list.
struct PhotoGrid: View {
    let photos: [Photo]
    let client: FnOSClient
    let onOpen: ([Photo], Int) -> Void

    private static let columns = [
        GridItem(.adaptive(minimum: TVTheme.tile, maximum: TVTheme.tile), spacing: TVTheme.tileGap)
    ]

    var body: some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: TVTheme.tileGap) {
            ForEach(Array(photos.enumerated()), id: \.element.id) { position, photo in
                Button {
                    onOpen(photos, position)
                } label: {
                    PhotoTile(photo: photo, client: client)
                }
                .buttonStyle(.card)
            }
        }
    }
}

/// A card for something that holds photographs: an album, a person, a category.
/// A cover that failed to arrive leaves the name readable rather than an empty
/// hole, so a wall of nine cards is still usable.
struct CoverCard<Footer: View>: View {
    let coverPath: String?
    let client: FnOSClient
    let title: String
    let subtitle: String?
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                Rectangle().fill(.quaternary.opacity(0.25))
                if let coverPath {
                    RemoteImage(path: coverPath, client: client)
                }
                footer()
            }
            .frame(width: TVTheme.tile, height: TVTheme.tile)
            .clipShape(.rect(cornerRadius: TVTheme.rTile))

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(TVTheme.body.weight(.medium))
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(TVTheme.meta)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: TVTheme.tile, alignment: .leading)
        }
        .padding(.bottom, 8)
    }
}

extension CoverCard where Footer == EmptyView {
    init(coverPath: String?, client: FnOSClient, title: String, subtitle: String?) {
        self.init(coverPath: coverPath, client: client, title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// A grid of cover cards, for walls of albums, people and categories.
struct CoverWall<Item: Identifiable, Card: View>: View {
    let items: [Item]
    @ViewBuilder let card: (Item) -> Card

    private static var columns: [GridItem] {
        [GridItem(.adaptive(minimum: TVTheme.tile, maximum: TVTheme.tile), spacing: TVTheme.tileGap)]
    }

    var body: some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: TVTheme.tileGap + 8) {
            ForEach(items) { item in
                card(item)
            }
        }
    }
}

/// A screen title with an optional line under it. Every section starts with one
/// so the person knows which tab they are in without looking back at the bar.
struct SectionHeader: View {
    let title: String
    var subtitle: String?
    var trailing: AnyView?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(title).font(TVTheme.display)
            if let subtitle {
                Text(subtitle).font(TVTheme.meta).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            trailing
        }
    }
}

/// A list screen: title, optional note, and a grid. Used by every pushed page
/// (one album, one person, one category, the favourites, the recycle bin).
struct PhotoListScreen: View {
    let title: String
    var subtitle: String?
    let photos: [Photo]
    let client: FnOSClient
    let onOpen: ([Photo], Int) -> Void
    /// True until the first load finishes: an empty list still loading is not
    /// the same thing as an empty list.
    var loading = false
    var emptyText = "这里没有可显示的照片"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                SectionHeader(title: title,
                              subtitle: subtitle.map { $0.isEmpty ? "" : $0 })
                    .padding(.top, 24)

                if photos.isEmpty {
                    if loading {
                        ProgressView().padding(.top, 60)
                    } else {
                        Text(emptyText)
                            .font(TVTheme.body)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 40)
                    }
                } else {
                    PhotoGrid(photos: photos, client: client, onOpen: onOpen)
                }
            }
            .padding(.horizontal, TVTheme.gutter)
            .padding(.bottom, 60)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// One media type's photographs. `file_type` on `gallery/getList` is accepted
/// and ignored, so this goes through the search endpoint, which is the only one
/// that really filters.
struct MediaTypeScreen: View {
    let title: String
    let token: String
    let client: FnOSClient
    let onOpen: ([Photo], Int) -> Void

    @State private var photos: [Photo] = []
    @State private var loaded = false

    var body: some View {
        PhotoListScreen(
            title: title,
            subtitle: photos.isEmpty ? nil : "\(photos.count) 张",
            photos: photos,
            client: client,
            onOpen: { list, index in onOpen(list, index) },
            loading: !loaded
        )
        .task {
            if let page = try? await client.search(filters: [.init(name: "file_type", value: token)]) {
                photos = page.list ?? []
            }
            loaded = true
        }
    }
}

/// A row of shortcuts under a section title. Chips are a single line of focus,
/// so pressing down from the tab bar lands on them before the grid.
struct ShortcutRow: View {
    struct Shortcut: Identifiable {
        let id: String
        let title: String
        let symbol: String
    }

    let shortcuts: [Shortcut]
    let action: (Shortcut) -> Void

    var body: some View {
        HStack(spacing: 16) {
            ForEach(shortcuts) { shortcut in
                Button {
                    action(shortcut)
                } label: {
                    Label(shortcut.title, systemImage: shortcut.symbol)
                        .font(TVTheme.meta)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 132, minHeight: 52)
                }
                .buttonStyle(.card)
            }
            Spacer(minLength: 0)
        }
    }
}

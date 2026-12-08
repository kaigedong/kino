import SwiftUI
import AVKit

/// One album. A growth album has its own timeline endpoint that returns the
/// child's age per day, which is the whole reason this product exists; an
/// ordinary album falls back to its metadata plus whatever the library returns
/// for it.
struct AlbumDetailView: View {
    @Environment(AppModel.self) private var model
    let album: Album

    @State private var days: [TimelineDay] = []
    @State private var photos: [Photo] = []
    @State private var loading = true
    @State private var note: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.sectionGap) {
                header

                if loading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 160)
                } else if album.isBabyAlbum, !days.isEmpty, let client = model.client {
                    // A growth album has its own timeline service that carries
                    // the child's age per day.
                    ForEach(days) { day in
                        AlbumDaySection(
                            day: day,
                            albumId: album.albumId,
                            client: client,
                            selectedIds: model.selectedIds,
                            onToggle: model.isSelecting ? { model.toggleSelection($0) } : nil
                        ) { list, index in
                            model.open(list, at: index)
                        }
                    }
                } else if !photos.isEmpty, let client = model.client {
                    // An ordinary album lists its photos through the gallery
                    // endpoint scoped by album_id — one endpoint for every
                    // listing in the app.
                    PhotoDayList(
                        photos: photos,
                        client: client,
                        emptyNote: "这个相册是空的",
                        selectedIds: model.selectedIds,
                        onToggle: model.isSelecting ? { model.toggleSelection($0) } : nil
                    ) { list, index in
                        model.open(list, at: index)
                    }
                } else if let note {
                    Text(note)
                        .font(Theme.body).foregroundStyle(.secondary)
                        .padding(.horizontal, Theme.gutter)
                }
            }
            .padding(.bottom, Theme.sectionGap)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(album.name).font(Theme.display)
            HStack(spacing: 8) {
                if let n = album.photoCount { Text("\(n) 张照片") }
                if let v = album.videoCount, v > 0 { Text("· \(v) 个视频") }
                if let owner = album.ownerName { Text("· \(owner)") }
                if let b = album.birthday { Text("· 生日 \(b)") }
            }
            .font(Theme.meta).foregroundStyle(.secondary)
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.top, Theme.sectionGap)
    }
}

/// A day inside an album. Kept separate from `DaySection` because an album
/// scopes the query to itself, which is a different request shape.
struct AlbumDaySection: View {
    let day: TimelineDay
    let albumId: Int
    let client: FnOSClient
    var selectedIds: Set<Int> = []
    var onToggle: ((Photo) -> Void)? = nil
    let onOpen: ([Photo], Int) -> Void

    @State private var photos: [Photo] = []
    @State private var loaded = false

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(day.date.map { Self.dayFormatter.string(from: $0) } ?? "\(day.month)月\(day.day)日")
                    .font(Theme.section)
                if let age = day.ageLabel {
                    Text(age).font(Theme.micro).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 4))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.gutter)

            Group {
                if !loaded {
                    RoundedRectangle(cornerRadius: Theme.rTile).fill(.quaternary.opacity(0.4))
                        .frame(height: 120)
                } else if photos.isEmpty {
                    Color.clear.frame(height: 0)
                } else {
                    JustifiedLayout {
                        ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                            PhotoCell(
                                photo: photo,
                                client: client,
                                onToggle: onToggle.map { toggle in { toggle(photo) } },
                                isSelected: selectedIds.contains(photo.id)
                            ) { onOpen(photos, index) }
                            .photoAspect(photo.aspect)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, Theme.gutter)
        }
        .task(id: day.id) { await load() }
    }

    private func load() async {
        guard !loaded, let date = day.date else { loaded = true; return }
        do {
            let page = try await client.albumDay(
                albumId: albumId, from: FnOSDate.startOfDay(date), to: FnOSDate.endOfDay(date))
            photos = page.list ?? []
        } catch {
            photos = []
        }
        loaded = true
    }
}

/// Video playback. The stream endpoint is authenticated, so the asset has to
/// carry the session headers; AVFoundation accepts them through this key.
struct VideoSheet: View {
    let photo: Photo
    let client: FnOSClient
    @Environment(\.dismiss) private var dismiss

    /// The proxy and the player are held in state: a proxy created inline inside
    /// `body` would be deallocated on the next redraw and playback would stall
    /// with no error at all.
    @State private var proxy: StreamProxy?
    @State private var player: AVPlayer?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(photo.fileName ?? "视频").font(Theme.title).lineLimit(1)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.escape, modifiers: [])
            }
            .padding(14)

            if let player {
                VideoPlayer(player: player)
                    .frame(minWidth: 760, minHeight: 480)
            } else {
                ProgressView().frame(minWidth: 760, minHeight: 480)
            }
        }
        .task {
            guard player == nil else { return }
            let proxy = StreamProxy(client: client)
            guard proxy.start(), let url = proxy.url(for: photo.videoPath(client)) else { return }
            self.proxy = proxy
            player = AVPlayer(url: url)
        }
    }
}

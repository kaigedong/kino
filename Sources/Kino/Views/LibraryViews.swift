import SwiftUI

/// 相册
struct AlbumsView: View {
    @Environment(AppModel.self) private var model

    private let columns = [GridItem(.adaptive(minimum: 176, maximum: 260), spacing: 16)]

    var body: some View {
        Group {
            if model.albums.isEmpty {
                EmptyState(symbol: "rectangle.stack", title: "没有相册",
                           detail: model.errorText ?? "服务器报告没有相册。")
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(model.albums) { album in
                            Button {
                                model.openAlbum = album
                            } label: {
                                AlbumCard(album: album, client: model.client)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(Theme.gutter)
                }
            }
        }
    }
}

struct AlbumCard: View {
    let album: Album
    let client: FnOSClient?
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: Theme.rCard, style: .continuous)
                    .fill(.quaternary.opacity(0.4))
                if let path = album.posterUrl, let client {
                    Thumbnail(path: path, client: client)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.rCard, style: .continuous))
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                RoundedRectangle(cornerRadius: Theme.rCard, style: .continuous)
                    .strokeBorder(.white.opacity(hovering ? 0.45 : 0.08), lineWidth: hovering ? 1.5 : 1)
            }

            Text(album.name).font(Theme.body.weight(.medium)).lineLimit(1)
            Text("\(album.count) 项" + (album.ownerName.map { " · \($0)" } ?? ""))
                .font(Theme.meta).foregroundStyle(.tertiary)
        }
        .scaleEffect(hovering ? 1.012 : 1)
        .animation(Theme.spring, value: hovering)
        .onHover { hovering = $0 }
    }
}

/// 人物
struct PeopleView: View {
    @Environment(AppModel.self) private var model
    private let columns = [GridItem(.adaptive(minimum: 128, maximum: 190), spacing: 18)]

    var body: some View {
        Group {
            if model.people.isEmpty {
                EmptyState(symbol: "person.crop.square", title: "还没有识别出人物",
                           detail: model.errorText ?? "在飞牛里开启 AI 人脸识别后，这里会出现人物。")
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 22) {
                        ForEach(model.people) { person in
                            VStack(spacing: 8) {
                                ZStack {
                                    Circle().fill(.quaternary.opacity(0.4))
                                    if let path = person.coverUrl, let client = model.client {
                                        Thumbnail(path: path, client: client)
                                            .clipShape(.circle)
                                    } else {
                                        Image(systemName: "person.fill")
                                            .font(.system(size: 30))
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .aspectRatio(1, contentMode: .fit)
                                Text(person.displayName).font(Theme.body)
                                Text("\((person.photoCount ?? person.faceCount ?? 0)) 张")
                                    .font(Theme.micro).foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .padding(Theme.gutter)
                }
            }
        }
    }
}

/// 场景 / 标签 / 地点 share one shape: a labelled collection with a count.
struct CollectionView: View {
    let items: [CollectionItem]
    let symbol: String
    let emptyTitle: String
    let emptyDetail: String

    private let columns = [GridItem(.adaptive(minimum: 200, maximum: 300), spacing: 14)]

    var body: some View {
        Group {
            if items.isEmpty {
                EmptyState(symbol: symbol, title: emptyTitle, detail: emptyDetail)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(items) { item in
                            HStack(spacing: 10) {
                                if let path = item.coverPath, let client = item.client {
                                    Thumbnail(path: path, client: client)
                                        .frame(width: 44, height: 44)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                } else {
                                    Image(systemName: symbol)
                                        .font(.system(size: 15))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 44, height: 44)
                                        .background(.quaternary.opacity(0.45),
                                                    in: .rect(cornerRadius: 6))
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name).font(Theme.body.weight(.medium)).lineLimit(1)
                                    if let c = item.count {
                                        Text("\(c) 张").font(Theme.micro).foregroundStyle(.tertiary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(8)
                            .background(.quaternary.opacity(0.25), in: .rect(cornerRadius: 10))
                        }
                    }
                    .padding(Theme.gutter)
                }
            }
        }
    }
}

struct CollectionItem: Identifiable {
    let id: String
    let name: String
    let count: Int?
    let coverPath: String?
    let client: FnOSClient?
}

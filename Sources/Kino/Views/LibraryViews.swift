import SwiftUI

/// 相册
struct AlbumsView: View {
    @Environment(AppModel.self) private var model

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 16), count: 5)

    var body: some View {
        Group {
            if model.albums.isEmpty {
                // A failed fetch lands here as an empty list too, so "没有相册"
                // and "could not ask" would otherwise read the same. Only the
                // failure is retryable.
                if let error = model.errorText {
                    EmptyState(
                        symbol: "exclamationmark.triangle",
                        title: "读取相册失败",
                        detail: error,
                        action: EmptyState.Action(title: "重试", run: {
                            Task { await model.load(.albums) }
                        })
                    )
                } else {
                    EmptyState(symbol: "rectangle.stack", title: "没有相册",
                               detail: "服务器报告没有相册。")
                }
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
        VStack(alignment: .leading, spacing: 7) {
            // The poster is given an explicit square frame and clipped. Letting
            // a resizable image size itself instead lets the artwork decide the
            // cell size, and the captions then collide across columns.
            // A greedy child (the placeholder Rectangle inside Thumbnail) wins
            // any fight over size, so the square is defined first and the image
            // is laid into it, then clipped. Sizing it the other way round let
            // the artwork decide the cell size and posters bled across columns.
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { Thumbnail(path: album.posterUrl, client: client) }
                .clipShape(RoundedRectangle(cornerRadius: Theme.rCard, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.rCard, style: .continuous)
                        .strokeBorder(.white.opacity(hovering ? 0.45 : 0.08),
                                      lineWidth: hovering ? 1.5 : 1)
                }
                .shadow(color: .black.opacity(hovering ? 0.28 : 0), radius: hovering ? 10 : 0, y: 4)

            Text(album.name)
                .font(Theme.body.weight(.medium))
                .lineLimit(1)
            Text("\(album.count) 项" + (album.ownerName.map { " · \($0)" } ?? ""))
                .font(Theme.meta)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .scaleEffect(hovering ? 1.012 : 1)
        .animation(Theme.spring, value: hovering)
        .onHover { hovering = $0 }
    }
}

/// 人物
struct PeopleView: View {
    @Environment(AppModel.self) private var model
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 18), count: 7)

    var body: some View {
        Group {
            if model.people.isEmpty {
                if let error = model.errorText {
                    EmptyState(
                        symbol: "exclamationmark.triangle",
                        title: "读取人物失败",
                        detail: error,
                        action: EmptyState.Action(title: "重试", run: {
                            Task { await model.load(.people) }
                        })
                    )
                } else {
                    EmptyState(symbol: "person.crop.square", title: "还没有识别出人物",
                               detail: "在飞牛里开启 AI 人脸识别后，这里会出现人物。")
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 22) {
                        ForEach(model.people) { person in
                            Button {
                                Task { await model.openPerson(person) }
                            } label: {
                            VStack(spacing: 8) {
                                Color.clear
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay {
                                        if let path = person.coverPath, let client = model.client {
                                            Thumbnail(path: path, client: client)
                                        } else {
                                            Image(systemName: "person.fill")
                                                .font(.system(size: 30))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    .background(.quaternary.opacity(0.4), in: .circle)
                                    .clipShape(.circle)
                                Text(person.displayName).font(Theme.body)
                                Text("\(person.count) 张")
                                    .font(Theme.micro).foregroundStyle(.tertiary)
                            }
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

/// 场景 / 标签 / 地点 share one shape: a labelled collection with a count.
struct CollectionView: View {
    let items: [CollectionItem]
    let symbol: String
    let emptyTitle: String
    let emptyDetail: String
    /// Where a tile leads. Tags and places have no photos request of their own
    /// yet (`FnOSClient` only lists the tags and places themselves), so this is
    /// optional: without it the tiles render but cannot be entered.
    var onOpen: ((CollectionItem) -> Void)? = nil

    private let columns = [GridItem(.adaptive(minimum: 200, maximum: 300), spacing: 14)]

    var body: some View {
        Group {
            if items.isEmpty {
                EmptyState(symbol: symbol, title: emptyTitle, detail: emptyDetail)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(items) { item in
                            CollectionGridCell(
                                name: item.name,
                                symbol: symbol,
                                count: item.count,
                                coverPath: item.coverPath,
                                client: item.client,
                                action: onOpen.map { open in { open(item) } }
                            )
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

/// 智能分类. Two shelves, because the server splits them: scenes ("婚礼", "猫")
/// and documents ("截图", "发票"). Clicking one runs an AI search with the
/// category name as the keyword — the web app does exactly that, and it is why
/// no scene filter parameter exists anywhere in the API.
struct SmartCategoriesView: View {
    @Environment(AppModel.self) private var model
    let scenes: [SmartCategory]
    let infos: [SmartCategory]
    let client: FnOSClient?
    let onPick: (SmartCategory) -> Void

    private let columns = [GridItem(.adaptive(minimum: 200, maximum: 300), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !scenes.isEmpty { shelf("场景事物", scenes) }
                if !infos.isEmpty { shelf("资料记录", infos) }
                if scenes.isEmpty && infos.isEmpty {
                    // Both shelves empty is either "not enabled" or "the call
                    // failed"; the error text is the only witness, and a retry
                    // only makes sense for the second.
                    if let error = model.errorText {
                        EmptyState(
                            symbol: "exclamationmark.triangle",
                            title: "读取智能分类失败",
                            detail: error,
                            action: EmptyState.Action(title: "重试", run: {
                                Task { await model.load(.scenes) }
                            })
                        )
                    } else {
                        EmptyState(symbol: "sparkles", title: "还没有智能分类",
                                   detail: "在飞牛里开启 AI 智能识别后，这里会出现分类。")
                    }
                }
            }
            .padding(Theme.gutter)
        }
    }

    private func shelf(_ title: String, _ items: [SmartCategory]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(Theme.section)
                Text("\(items.count) 类").font(Theme.meta).foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(items) { item in
                    CollectionGridCell(
                        name: item.displayName,
                        symbol: "sparkles",
                        count: item.count,
                        coverPath: item.coverPath,
                        client: client,
                        action: { onPick(item) }
                    )
                }
            }
        }
    }
}

/// 媒体类型. Six types, each a count and a tile. The filter only exists on the
/// search endpoint; the same parameter on the gallery listing is silently
/// ignored, which is why this cannot reuse the ordinary listing call.
struct MediaTypesView: View {
    @Environment(AppModel.self) private var model
    let categories: [MediaCategory]
    let client: FnOSClient?
    let onPick: (MediaCategory) -> Void

    private let columns = [GridItem(.adaptive(minimum: 200, maximum: 300), spacing: 14)]

    var body: some View {
        Group {
            if categories.isEmpty {
                // Only reachable once the media-type call stops swallowing its
                // error (`try?` in AppModel); kept so the failure is not drawn
                // as "没有媒体类型" when it starts reporting.
                if let error = model.errorText {
                    EmptyState(
                        symbol: "exclamationmark.triangle",
                        title: "读取媒体类型失败",
                        detail: error,
                        action: EmptyState.Action(title: "重试", run: {
                            Task { await model.load(.mediaTypes) }
                        })
                    )
                } else {
                    EmptyState(symbol: "square.grid.2x2", title: "还没有媒体类型",
                               detail: "服务器没有返回任何类型统计。")
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(categories) { item in
                            CollectionGridCell(
                                name: item.displayName,
                                symbol: symbol(for: item.category),
                                count: item.count,
                                coverPath: nil,
                                client: client,
                                action: { onPick(item) }
                            )
                        }
                    }
                    .padding(Theme.gutter)
                }
            }
        }
    }

    private func symbol(for category: Int) -> String {
        switch category {
        case 2: return "video"
        case 3: return "livephoto"
        case 4: return "rectangle.stack"
        case 5: return "camera.aperture"
        case 6, 7: return "panorama"
        case 8: return "camera.viewfinder"
        default: return "photo"
        }
    }
}

/// One tile for the three labelled shelves (场景、标签/地点、媒体类型). They had
/// drifted into three near-identical rows while doing the same job, and the
/// oldest copy had lost its tap, so the shape lives here once and whether it is
/// a button is an explicit parameter instead of an accident.
private struct CollectionGridCell: View {
    let name: String
    let symbol: String
    let count: Int?
    let coverPath: String?
    let client: FnOSClient?
    /// Nil when the shelf has nowhere to lead yet: the tile still draws, it just
    /// is not a button, which is better than a button that does nothing.
    let action: (() -> Void)?

    @State private var hovering = false

    var body: some View {
        Group {
            if let action {
                Button(action: action) { tile }
                    .buttonStyle(.plain)
            } else {
                tile
            }
        }
        .onHover { hovering = $0 }
        .animation(Theme.spring, value: hovering)
    }

    private var tile: some View {
        HStack(spacing: 10) {
            // A fixed square first, then the cover laid into it: a resizable
            // image left to size itself decides the row height, and the
            // captions then jump between rows.
            Color.clear
                .frame(width: 48, height: 48)
                .overlay {
                    if let coverPath, let client {
                        Thumbnail(path: coverPath, client: client)
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                    }
                }
                .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 7))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(Theme.body.weight(.medium)).lineLimit(1)
                if let count {
                    Text("\(count) 张").font(Theme.micro).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(.quaternary.opacity(hovering ? 0.4 : 0.25), in: .rect(cornerRadius: 10))
        .contentShape(.rect(cornerRadius: 10))
    }
}

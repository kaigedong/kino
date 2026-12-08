import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        return ZStack {
            if model.phase == .connect {
                ConnectView()
            } else {
                NavigationSplitView {
                    sidebar
                        .navigationSplitViewColumnWidth(min: 190, ideal: Theme.sidebarWidth, max: 260)
                } detail: {
                    if let album = model.openAlbum {
                        AlbumDetailView(album: album)
                            .navigationTitle(album.name)
                            .toolbar {
                                ToolbarItem(placement: .navigation) {
                                    Button {
                                        model.openAlbum = nil
                                    } label: {
                                        Label("相册", systemImage: "chevron.left")
                                    }
                                    .keyboardShortcut("[", modifiers: .command)
                                }
                            }
                    } else {
                        detail
                            .navigationTitle(model.section.title)
                            .toolbar { toolbar }
                    }
                }
                .navigationSplitViewStyle(.balanced)
            }

            if let index = model.viewerIndex, let client = model.client {
                ViewerOverlay(
                    photos: model.viewerPhotos,
                    index: index,
                    client: client,
                    context: model.viewerContext,
                    onStep: { model.step($0) },
                    onClose: { withAnimation(Theme.spring) { model.closeViewer() } },
                    onFavorite: { p in Task { await model.toggleFavorite(p) } },
                    onTrash: { p in Task { await model.moveToTrash(p) } },
                    onRestore: { p in Task { await model.restore(p) } },
                    onDeleteForever: { p in Task { await model.deleteForever(p) } }
                )
                .zIndex(10)
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .animation(Theme.spring, value: model.phase)
        .sheet(item: $model.playingVideo) { photo in
            if let client = model.client {
                VideoSheet(photo: photo, client: client)
            }
        }
    }

    // MARK: - Sidebar

    @ViewBuilder
    private var sidebar: some View {
        @Bindable var model = model

        List(selection: Binding(
            get: { model.section },
            set: { newValue in
                guard let newValue else { return }
                model.section = newValue
                Task { await model.load(newValue) }
            }
        )) {
            Section {
                row(.photos)
                row(.albums)
                row(.people)
            } header: {
                Text("相册")
            }

            Section {
                row(.scenes)
                row(.tags)
                row(.places)
            } header: {
                Text("探索")
            }

            Section {
                row(.favorites)
                row(.search)
                row(.trash)
            } header: {
                Text("我的")
            }

            Section {
                row(.shared)
            } header: {
                Text("协作")
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider().opacity(0.4)
                HStack(spacing: 8) {
                    Image(systemName: "externaldrive.connected.to.line.below")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(model.serverLabel).font(Theme.micro).lineLimit(1)
                        if !model.accountName.isEmpty {
                            Text(model.accountName).font(Theme.micro).foregroundStyle(.tertiary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Button {
                        model.disconnect()
                    } label: {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .help("断开连接")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
        }
    }

    private func row(_ s: LibrarySection) -> some View {
        Label(s.title, systemImage: s.symbol).tag(s)
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        switch model.section {
        case .photos:
            TimelineView()
        case .albums, .shared:
            AlbumsView()
        case .people:
            PeopleView()
        case .scenes:
            CollectionView(
                items: model.scenes.map {
                    CollectionItem(id: $0.id, name: $0.displayName,
                                   count: $0.count, coverPath: $0.coverPath, client: model.client)
                },
                symbol: "sparkles",
                emptyTitle: "还没有智能分类",
                emptyDetail: model.errorText ?? "在飞牛里开启 AI 智能识别后，这里会出现场景分类。"
            )
        case .tags:
            CollectionView(
                items: model.tags.map {
                    CollectionItem(id: $0.identity, name: $0.name ?? "未命名",
                                   count: $0.count, coverPath: nil, client: model.client)
                },
                symbol: "tag",
                emptyTitle: "还没有标签",
                emptyDetail: model.errorText ?? "给照片打标签后，这里会按标签归集。"
            )
        case .favorites:
            PhotoListSection(
                photos: model.favorites,
                symbol: "heart",
                emptyTitle: "还没有收藏",
                emptyDetail: "在飞牛里把照片加入收藏后，这里会列出来。"
            )
        case .search:
            SearchView()
        case .trash:
            PhotoListSection(
                photos: model.trash,
                symbol: "trash",
                emptyTitle: "回收站是空的",
                emptyDetail: "删除的照片会先进回收站。",
                context: .trash
            )
        case .places:
            CollectionView(
                items: model.places.map {
                    CollectionItem(id: $0.id, name: $0.displayName,
                                   count: $0.count, coverPath: $0.posterUrl, client: model.client)
                },
                symbol: "mappin.and.ellipse",
                emptyTitle: "还没有地点",
                emptyDetail: model.errorText ?? "照片带 GPS 信息时，这里会按地点归集。"
            )
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if model.section == .trash, !model.trash.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                Button(role: .destructive) {
                    Task { await model.cleanTrash() }
                } label: {
                    Label("清空回收站", systemImage: "trash.slash")
                }
                .help("彻底删除回收站里的所有照片")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                Task { await model.load(model.section) }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("刷新")
            .disabled(model.isBusy)
        }
    }
}

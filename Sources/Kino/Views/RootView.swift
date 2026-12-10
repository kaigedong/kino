import SwiftUI

/// What the detail column can push. `AppModel` still owns what is on screen;
/// this is only the shape the system back button and the swipe-back gesture
/// need, so the two never become separate sources of truth.
enum DetailRoute: Hashable {
    case album(Album)
    case person(Person)
    case collection(title: String)
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var path: [DetailRoute] = []
    @State private var showingNewAlbum = false
    @State private var showingAlbumPicker = false
    @State private var confirmingCleanTrash = false
    @State private var confirmingTrashSelection = false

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
                    NavigationStack(path: $path) {
                        detail
                            .navigationTitle(model.section.title)
                            .toolbar { toolbar }
                            .navigationDestination(for: DetailRoute.self) { route in
                                routeView(route)
                            }
                    }
                }
                .navigationSplitViewStyle(.balanced)
                // The stack brings its own back button and swipe gesture;
                // ⌘[ is the Mac convention for the same thing and has no
                // system equivalent here. One zero-size button registers it
                // once for the whole column instead of once per screen, and
                // stays disabled with nothing to pop so it cannot swallow the
                // shortcut while an overlay is up.
                .background {
                    Button("返回") { popOne() }
                        .keyboardShortcut("[", modifiers: .command)
                        .buttonStyle(.plain)
                        .frame(width: 0, height: 0)
                        .opacity(0)
                        .accessibilityHidden(true)
                        // Silent with nothing to pop, and under a viewer, a
                        // sheet or the player, where a pop would happen behind
                        // something the user is looking at.
                        .disabled(path.isEmpty
                                  || model.viewerIndex != nil
                                  || model.playingVideo != nil
                                  || showingNewAlbum
                                  || showingAlbumPicker)
                }
                .confirmationDialog(
                    "清空回收站？",
                    isPresented: $confirmingCleanTrash,
                    titleVisibility: .visible
                ) {
                    Button("清空回收站", role: .destructive) {
                        Task { await model.cleanTrash() }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("不会进回收站，无法恢复。")
                }
                .overlay(alignment: .bottom) {
                    if model.isSelecting {
                        BatchActionBar(
                            count: model.selectedIds.count,
                            allFavorited: model.allSelectedAreFavorites,
                            onFavorite: { Task { await model.favoriteSelection(true) } },
                            onUnfavorite: { Task { await model.favoriteSelection(false) } },
                            onNewAlbum: { showingNewAlbum = true },
                            onAddToAlbum: { showingAlbumPicker = true },
                            onTrash: { confirmingTrashSelection = true },
                            onClear: { model.endSelecting() }
                        )
                        .transition(.opacity.combined(with: .scale(0.96, anchor: .bottom)))
                        .confirmationDialog(
                            "把选中的照片移到回收站？",
                            isPresented: $confirmingTrashSelection,
                            titleVisibility: .visible
                        ) {
                            Button("移到回收站", role: .destructive) {
                                Task { await model.trashSelection() }
                            }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("会移到回收站，之后可以在那里恢复。")
                        }
                    }
                }
                .sheet(isPresented: $showingNewAlbum) {
                    NewAlbumSheet(
                        photoCount: model.selectedIds.count,
                        onCreate: { name in
                            showingNewAlbum = false
                            Task { await model.createAlbumFromSelection(name: name) }
                        },
                        onCancel: { showingNewAlbum = false }
                    )
                }
                .sheet(isPresented: $showingAlbumPicker) {
                    AlbumPickerSheet(
                        albums: model.albums,
                        photoCount: model.selectedIds.count,
                        onPick: { album in
                            showingAlbumPicker = false
                            Task { await model.addSelection(to: album) }
                        },
                        onCancel: { showingAlbumPicker = false }
                    )
                }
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

            if let toast = model.toast {
                VStack {
                    Spacer(minLength: 0)
                    ToastOverlay(text: toast)
                        // Clear of the batch bar, which owns the same edge.
                        .padding(.bottom, model.isSelecting ? 86 : 26)
                }
                .zIndex(20)
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .animation(Theme.spring, value: model.phase)
        .animation(reduceMotion ? .easeInOut(duration: 0.16) : Theme.spring, value: model.toast)
        .onChange(of: model.destination) { _, _ in syncPathFromModel() }
        .onChange(of: model.openAlbum) { _, _ in syncPathFromModel() }
        .onChange(of: path) { _, newPath in pathDidChange(newPath) }
        .onAppear { syncPathFromModel() }
        .task(id: model.toast) { await expireToast() }
        .sheet(item: $model.playingVideo) { photo in
            if let client = model.client {
                VideoSheet(photo: photo, client: client)
            }
        }
    }

    // MARK: - Route stack
    //
    // The model decides what should be on screen and the path follows it, not
    // the other way round: only a system back gesture writes to the path on its
    // own, and that write is forwarded to the model below.

    /// Rebuilds the stack the model is asking for, and only assigns when it
    /// actually differs — assigning an equal path would restart the stack and
    /// drop the pushed view's state for no reason.
    private func syncPathFromModel() {
        let expected = expectedPath
        guard path != expected else { return }
        path = expected
    }

    private var expectedPath: [DetailRoute] {
        if let album = model.openAlbum { return [.album(album)] }
        switch model.destination {
        case .person(let person): return [.person(person)]
        case .collection(let title): return [.collection(title: title)]
        case .album(let album): return [.album(album)]
        case nil: return []
        }
    }

    /// A pop is the one path edit the app does not perform itself, so it has to
    /// tell the model; otherwise the sync above would push the route back.
    private func pathDidChange(_ newPath: [DetailRoute]) {
        if newPath.isEmpty {
            if model.destination != nil { model.closeDestination() }
            if model.openAlbum != nil { model.openAlbum = nil }
            return
        }
        // A stack that no longer shows this album must not leave it open.
        if model.openAlbum != nil, !newPath.contains(where: { route in
            if case .album = route { return true }
            return false
        }) {
            model.openAlbum = nil
        }
    }

    private func popOne() {
        guard !path.isEmpty else { return }
        path.removeLast()
    }

    /// How long a message stays on screen before it clears itself.
    private func expireToast() async {
        guard let text = model.toast else { return }
        // A newer toast replaces the id and cancels this task. The text compare
        // covers the same message arriving twice in a row.
        do {
            try await Task.sleep(for: .seconds(2.4))
        } catch {
            return
        }
        if model.toast == text { model.toast = nil }
    }

    // MARK: - Pushed screens

    @ViewBuilder
    private func routeView(_ route: DetailRoute) -> some View {
        switch route {
        case .album(let album):
            AlbumDetailView(album: album)
                .navigationTitle(album.name)
        case .person(let person):
            collectionView(
                title: person.displayName,
                subtitle: person.count > 0 ? "\(person.count) 张" : nil
            )
            .navigationTitle(person.displayName)
        case .collection(let title):
            collectionView(
                title: title,
                subtitle: model.destinationPhotos.map { "\($0.count) 张" }
            )
            .navigationTitle(title)
        }
    }

    @ViewBuilder
    private func collectionView(title: String, subtitle: String?) -> some View {
        if let client = model.client {
            CollectionDetailView(
                title: title,
                subtitle: subtitle,
                photos: model.destinationPhotos,
                client: client
            ) { list, index in
                model.open(list, at: index)
            }
        } else {
            // Nothing to show without a session. Fabricating a client here used
            // to build a URLSession per body evaluation and never invalidated it.
            Text("还没有登录会话。")
                .font(Theme.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                // A section switch is a fresh screen: leaving the pushed route
                // or the album open is why the sidebar looked dead in detail.
                model.closeDestination()
                model.openAlbum = nil
                path = []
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
                row(.mediaTypes)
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
                        // The cookie this session signed with outlives the
                        // connection otherwise: disconnecting has to revoke it,
                        // not just forget it.
                        NativeLogin.purgeSessionCookies(host: model.serverLabel)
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
        case .mediaTypes:
            MediaTypesView(
                categories: model.mediaCategories,
                client: model.client
            ) { item in
                Task { await model.openMediaCategory(item) }
            }
        case .scenes:
            SmartCategoriesView(
                scenes: model.scenes,
                infos: model.infos,
                client: model.client
            ) { item in
                Task { await model.openSmartCategory(item) }
            }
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

    /// Sections whose body is a photo grid, so selection makes sense there.
    private var canSelect: Bool {
        switch model.section {
        case .photos, .favorites, .search, .trash, .shared: return true
        case .albums, .people, .scenes, .mediaTypes, .tags, .places: return false
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // The stack root's items stay in the toolbar while a route is pushed,
        // so they are gated on the route being empty: a pushed screen offers
        // its title and the system back button, nothing else.
        if path.isEmpty {
            if canSelect, model.destination == nil, model.openAlbum == nil {
                ToolbarItem(placement: .primaryAction) {
                    if model.isSelecting {
                        Button("完成") { model.endSelecting() }
                    } else {
                        Button { model.beginSelecting() } label: {
                            Label("选择", systemImage: "checkmark.circle")
                        }
                        .help("选择多张照片后批量收藏、加入相册或删除")
                    }
                }
            }
            if model.section == .trash, !model.trash.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button(role: .destructive) {
                        confirmingCleanTrash = true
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
}

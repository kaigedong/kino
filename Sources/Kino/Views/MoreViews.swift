import SwiftUI

/// 搜索. `gallery/getList` answers a keyword on the same endpoint it uses for
/// every other listing, so there is no separate search service — the field only
/// needs to debounce and hand the term over.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool
    @State private var mode: Mode = .keyword

    /// Two different questions, two different verbs. A keyword is a filename or
    /// a tag and is a GET on the gallery endpoint; a sentence is a description
    /// and is a POST to the AI service. Keeping them in one field would hide
    /// that they are different requests.
    enum Mode: String, CaseIterable { case keyword, ai
        var title: String { self == .keyword ? "关键词" : "AI 描述" }
    }

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            Picker("", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
            .padding(.top, Theme.gutter)

            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField(mode == .keyword ? "搜索文件名、标签、地点" : "描述你要找的照片，例如「海边的日落」",
                          text: mode == .keyword ? $model.searchQuery : $model.aiQuery)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .focused($focused)
                    .onSubmit { submit() }
                if !currentQuery.isEmpty {
                    Button {
                        model.searchQuery = ""
                        model.aiQuery = ""
                        model.searchResults = []
                        model.aiResults = []
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .kinoGlassCapsule()
            .padding(.horizontal, Theme.gutter)
            .padding(.top, Theme.gutter)

            if model.isBusy {
                ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            } else if results.isEmpty, !currentQuery.isEmpty, let error = model.errorText {
                // A failed search also leaves `results` empty, so the error text
                // has to be a state of its own. Cleared query, cleared card: the
                // message belongs to the term it failed on.
                EmptyState(
                    symbol: "exclamationmark.triangle",
                    title: mode == .keyword ? "搜索失败" : "AI 搜索失败",
                    detail: error,
                    action: EmptyState.Action(title: "重试", run: { submit() })
                )
            } else if results.isEmpty {
                EmptyState(
                    symbol: mode == .keyword ? "magnifyingglass" : "sparkles",
                    title: currentQuery.isEmpty ? "搜索你的相册" : "没有匹配的照片",
                    detail: currentQuery.isEmpty
                        ? (mode == .keyword
                            ? "输入关键词后按回车。服务器按文件名、标签和地点匹配。"
                            : "用一句话描述画面，服务器按图像内容匹配。")
                        : "换一种说法试试。"
                )
            } else if let client = model.client {
                ScrollView {
                    PhotoDayList(
                        photos: results,
                        client: client,
                        emptyNote: "没有匹配的照片",
                        selectedIds: model.selectedIds,
                        onToggle: model.isSelecting ? { model.toggleSelection($0) } : nil,
                        favoriteAction: { photo in
                            Task { await model.toggleFavorite(photo) }
                        },
                        trashAction: { photo in
                            Task { await model.moveToTrash(photo) }
                        }
                    ) { photos, index in
                        model.open(photos, at: index)
                    }
                }
            }
        }
        .onAppear { focused = true }
    }

    private var currentQuery: String {
        (mode == .keyword ? model.searchQuery : model.aiQuery)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var results: [Photo] {
        mode == .keyword ? model.searchResults : model.aiResults
    }

    private func submit() {
        Task {
            if mode == .keyword { await model.runSearch() } else { await model.runAISearch() }
        }
    }
}

/// 收藏 和 回收站 是同一件事的两种列表：一批照片，按天排。
struct PhotoListSection: View {
    @Environment(AppModel.self) private var model
    let photos: [Photo]
    let symbol: String
    let emptyTitle: String
    let emptyDetail: String
    var context: AppModel.ViewerContext = .library

    /// These are the only two lists this section serves, each with its own load,
    /// so the retry can be derived instead of threading the section through the
    /// caller as a second source of truth.
    private var reload: LibrarySection {
        context == .trash ? .trash : .favorites
    }

    var body: some View {
        Group {
            if photos.isEmpty {
                if let error = model.errorText {
                    EmptyState(
                        symbol: "exclamationmark.triangle",
                        title: "读取失败",
                        detail: error,
                        action: EmptyState.Action(title: "重试", run: {
                            Task { await model.load(reload) }
                        })
                    )
                } else {
                    EmptyState(symbol: symbol, title: emptyTitle, detail: emptyDetail)
                }
            } else if let client = model.client {
                ScrollView {
                    PhotoDayList(
                        photos: photos,
                        client: client,
                        emptyNote: "没有照片",
                        selectedIds: model.selectedIds,
                        onToggle: model.isSelecting ? { model.toggleSelection($0) } : nil,
                        // In the bin the two useful verbs are different: a photo
                        // there has nothing to favourite, and the second item
                        // is 恢复 instead of another move.
                        favoriteAction: context == .trash ? nil : { photo in
                            Task { await model.toggleFavorite(photo) }
                        },
                        trashLabel: context == .trash ? "恢复" : nil,
                        trashAction: { photo in
                            Task {
                                if context == .trash {
                                    await model.restore(photo)
                                } else {
                                    await model.moveToTrash(photo)
                                }
                            }
                        }
                    ) { list, index in
                        model.open(list, at: index, context: context)
                    }
                }
            }
        }
    }
}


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
            } else if results.isEmpty {
                EmptyState(
                    symbol: mode == .keyword ? "magnifyingglass" : "sparkles",
                    title: currentQuery.isEmpty ? "搜索你的相册" : "没有匹配的照片",
                    detail: model.errorText
                        ?? (currentQuery.isEmpty
                            ? (mode == .keyword
                                ? "输入关键词后按回车。服务器按文件名、标签和地点匹配。"
                                : "用一句话描述画面，服务器按图像内容匹配。")
                            : "换一种说法试试。")
                )
            } else if let client = model.client {
                ScrollView {
                    PhotoDayList(
                        photos: results,
                        client: client,
                        emptyNote: "没有匹配的照片",
                        selectedIds: model.selectedIds,
                        onToggle: model.isSelecting ? { model.toggleSelection($0) } : nil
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

    var body: some View {
        Group {
            if photos.isEmpty {
                EmptyState(symbol: symbol, title: emptyTitle, detail: model.errorText ?? emptyDetail)
            } else if let client = model.client {
                ScrollView {
                    PhotoDayList(
                        photos: photos,
                        client: client,
                        emptyNote: "没有照片",
                        selectedIds: model.selectedIds,
                        onToggle: model.isSelecting ? { model.toggleSelection($0) } : nil
                    ) { list, index in
                        model.open(list, at: index, context: context)
                    }
                }
            }
        }
    }
}

/// 分享链接. A share is a real object on the server, with a URL, a cover and a
/// lifetime; the app shows what exists and lets the link be copied, which is the
/// read half of the feature.
struct ShareLinksView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.shareLinks.isEmpty {
                EmptyState(
                    symbol: "link",
                    title: "还没有分享链接",
                    detail: model.errorText ?? "在飞牛网页端创建分享后，这里会列出来。"
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(model.shareLinks) { link in
                            row(link)
                        }
                    }
                    .padding(Theme.gutter)
                }
            }
        }
        .task { await model.loadShareLinks() }
    }

    private func row(_ link: ShareLink) -> some View {
        HStack(spacing: 12) {
            Color.clear
                .frame(width: 56, height: 56)
                .overlay {
                    if let path = link.coverPath, let client = model.client {
                        Thumbnail(path: path, client: client)
                    } else {
                        Image(systemName: "link").foregroundStyle(.tertiary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(link.name ?? "未命名分享").font(Theme.body.weight(.medium))
                HStack(spacing: 6) {
                    Text("\(link.count) 项")
                    if let to = link.validTo, to > 0 {
                        let date = Date(timeIntervalSince1970: TimeInterval(to))
                        Text("· 有效期至 \(date.formatted(date: .abbreviated, time: .omitted))")
                    } else {
                        Text("· 永久有效")
                    }
                }
                .font(Theme.micro)
                .foregroundStyle(.tertiary)
                if let url = link.url {
                    Text(url).font(Theme.micro).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let url = link.url {
                Button("复制链接") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url, forType: .string)
                }
                .controlSize(.regular)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.25), in: .rect(cornerRadius: 12))
    }
}

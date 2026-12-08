import SwiftUI

/// 照片: every day the server reports, newest first, each with its own
/// justified rows. The timeline is the app's home because that is how people
/// remember a library — by when, not by folder.
struct TimelineView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.timeline.isEmpty {
                EmptyState(
                    symbol: "photo.on.rectangle.angled",
                    title: model.isBusy ? "正在读取时间轴…" : "还没有照片",
                    detail: model.errorText ?? "服务器报告时间轴为空。"
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Theme.sectionGap) {
                        ForEach(model.timeline) { day in
                            if let client = model.client {
                                DaySection(
                                    day: day,
                                    client: client,
                                    selectedIds: model.selectedIds,
                                    onToggle: model.isSelecting ? { model.toggleSelection($0) } : nil
                                ) { photos, index in
                                    model.open(photos, at: index)
                                }
                            }
                        }
                    }
                    .padding(.vertical, Theme.sectionGap)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
        }
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title).font(Theme.title)
            Text(detail)
                .font(Theme.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

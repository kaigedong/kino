import SwiftUI

/// Months sit a full section gap apart; the days inside a month sit closer than
/// that. The difference carries the hierarchy, so it is decided here once
/// rather than tuned per view.
private enum TimelineRhythm {
    static let dayGap: CGFloat = 18
    static let monthGap: CGFloat = Theme.sectionGap
}

/// 照片: every day the server reports, newest first, grouped into the month it
/// belongs to, each day with its own justified rows. The timeline is the app's
/// home because that is how people remember a library — by when, not by folder.
/// A month header is the coarsest unit that still reads: bare days lose the
/// shape of a year.
struct TimelineView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.timeline.isEmpty {
                // `load` answers a failed fetch with an empty timeline, so an
                // empty list is not the same claim as "there are no photos".
                // Only the error text tells them apart, and only a failure is
                // worth offering a retry for.
                if let error = model.errorText {
                    EmptyState(
                        symbol: "exclamationmark.triangle",
                        title: "读取时间轴失败",
                        detail: error,
                        action: EmptyState.Action(title: "重试", run: {
                            Task { await model.load(.photos) }
                        })
                    )
                } else {
                    EmptyState(
                        symbol: "photo.on.rectangle.angled",
                        title: model.isBusy ? "正在读取时间轴…" : "还没有照片",
                        detail: "服务器报告时间轴为空。"
                    )
                }
            } else {
                ScrollView {
                    // Months stay `Section`s in one lazy stack so each day is
                    // still created only when it scrolls into view; nesting a
                    // VStack per month would have loaded a whole month of days
                    // at once, and each day is its own network request.
                    LazyVStack(alignment: .leading, spacing: TimelineRhythm.dayGap) {
                        ForEach(months) { month in
                            Section {
                                ForEach(month.days) { day in
                                    if let client = model.client {
                                        DaySection(
                                            day: day,
                                            client: client,
                                            selectedIds: model.selectedIds,
                                            onToggle: model.isSelecting ? { model.toggleSelection($0) } : nil,
                                            // Right-click is the Mac muscle memory for
                                            // these two, and the cell is the only place
                                            // that knows which photo was clicked.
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
                            } header: {
                                MonthHeader(year: month.year, month: month.month)
                            }
                        }
                    }
                    .padding(.vertical, Theme.sectionGap)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
        }
    }

    /// One header per month. The year is part of the key, not just the label: a
    /// library spans years, and two Decembers must not merge into one section.
    /// The server's own order is kept, so the newest month stays first.
    private var months: [Month] {
        var order: [String] = []
        var buckets: [String: [TimelineDay]] = [:]
        for day in model.timeline {
            let key = "\(day.year)-\(day.month)"
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = []
            }
            buckets[key]?.append(day)
        }
        return order.compactMap { key in
            guard let days = buckets[key], let first = days.first else { return nil }
            return Month(year: first.year, month: first.month, days: days)
        }
    }

    private struct Month: Identifiable {
        let year: Int
        let month: Int
        let days: [TimelineDay]
        var id: String { "\(year)-\(month)" }
    }
}

/// The month as a section title: a size above the day headers it owns, and the
/// space above it completed to a full month gap, so the eye groups the days
/// under it instead of reading one flat run.
private struct MonthHeader: View {
    let year: Int
    let month: Int

    var body: some View {
        Text(title)
            .font(Theme.title)
            .padding(.horizontal, Theme.gutter)
            .padding(.top, TimelineRhythm.monthGap - TimelineRhythm.dayGap)
            .accessibilityAddTraits(.isHeader)
    }

    /// Measured from the web app: it prints "12月" alone. The year appears only
    /// where two of them would otherwise be indistinguishable.
    private var title: String {
        let thisYear = Calendar.current.component(.year, from: Date())
        return year == thisYear ? "\(month)月" : "\(year)年\(month)月"
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let detail: String
    /// Only set when the emptiness is really a failure. An empty library is a
    /// finished state, not a broken one, so offering "重试" there would suggest
    /// the app knows something it does not.
    var action: Action? = nil

    struct Action {
        let title: String
        let run: () -> Void
    }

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
            if let action {
                Button(action.title, action: action.run)
                    .controlSize(.large)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

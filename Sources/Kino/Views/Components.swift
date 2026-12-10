import SwiftUI

/// Justified rows: every photo keeps its aspect ratio, each row shares one
/// height, and the row is scaled so its edge lands on the container's edge.
/// This is how Apple lays out a photo library, and why no photo is ever
/// cropped to a square.
struct JustifiedLayout: Layout {
    var target: CGFloat = 172
    var spacing: CGFloat = Theme.tileGap

    struct Row {
        var range: Range<Int>
        var height: CGFloat
        var y: CGFloat
    }

    private func rows(width: CGFloat, aspects: [CGFloat]) -> [Row] {
        var out: [Row] = []
        var i = 0
        var y: CGFloat = 0
        while i < aspects.count {
            // Add photos until the row is no taller than the target. The
            // condition runs the other way round from the obvious one: adding a
            // photo *lowers* the row height, so the loop must keep going while
            // the row is still too tall. Breaking at that point produced one
            // photo per row — a 0.75-aspect shot alone is 1280pt tall at this
            // width, and every row then held a single narrow column.
            var sum: CGFloat = 0
            var j = i
            while j < aspects.count {
                let candidate = sum + aspects[j]
                let n = CGFloat(j - i + 1)
                let h = (width - spacing * (n - 1)) / candidate
                sum = candidate
                j += 1
                if h <= target { break }
            }
            let n = CGFloat(j - i)
            let h = min((width - spacing * (n - 1)) / max(sum, 0.01), target * 1.6)
            out.append(Row(range: i..<j, height: h, y: y))
            y += h + spacing
            i = j
        }
        return out
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let width = proposal.width ?? 900
        let aspects = subviews.map { s -> CGFloat in
            let a = s[PhotoAspectKey.self]
            return a > 0 ? a : 1
        }
        let rs = rows(width: width, aspects: aspects)
        let h = rs.last.map { $0.y + $0.height } ?? 0
        return CGSize(width: width, height: max(h, 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let aspects = subviews.map { s -> CGFloat in
            let a = s[PhotoAspectKey.self]
            return a > 0 ? a : 1
        }
        for row in rows(width: bounds.width, aspects: aspects) {
            var x = bounds.minX
            for idx in row.range {
                let w = row.height * aspects[idx]
                subviews[idx].place(
                    at: CGPoint(x: x, y: bounds.minY + row.y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: w, height: row.height)
                )
                x += w + spacing
            }
        }
    }
}

struct PhotoAspectKey: LayoutValueKey {
    static let defaultValue: CGFloat = 1
}

extension View {
    func photoAspect(_ a: CGFloat) -> some View {
        layoutValue(key: PhotoAspectKey.self, value: a > 0 ? a : 1)
    }
}

/// One day heading, one format. Three copies of this formatter had drifted into
/// three files, so a change to how a date reads meant finding all of them.
enum DayFormat {
    static let headline: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f
    }()
}

/// One photo in a grid. Restrained at rest; on hover it lifts with a hairline
/// and a shadow rather than drawing a selection frame. On a Mac the pointer is
/// the focus ring.
struct PhotoCell: View {
    let photo: Photo
    let client: FnOSClient
    /// Non-nil turns a click into a selection toggle instead of opening the
    /// viewer. Selection is a mode, so the cell has to know which mode it is in
    /// rather than deciding per tap.
    var onToggle: (() -> Void)? = nil
    var isSelected: Bool = false
    /// Per-photo menu actions, supplied by whatever owns the write. Optional so
    /// a grid that offers no menu (or cannot write) needs no wiring at all.
    var favoriteAction: (() -> Void)? = nil
    var trashLabel: String? = nil
    var trashAction: (() -> Void)? = nil
    let onOpen: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: { onToggle?() ?? onOpen() }) {
            ZStack(alignment: .bottomLeading) {
                Thumbnail(path: photo.thumbPath(.m, client), client: client)

                if photo.isVideo {
                    Image(systemName: "play.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(.black.opacity(0.42), in: .circle)
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.rTile, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.rTile, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : .white.opacity(hovering ? 0.5 : 0.07),
                        lineWidth: isSelected ? 3 : (hovering ? 1.5 : 1)
                    )
            }
            .overlay(alignment: .topTrailing) {
                if onToggle != nil {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, isSelected ? Color.accentColor : .black.opacity(0.35))
                        .padding(6)
                }
            }
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: Theme.rTile, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                }
            }
            .overlay(alignment: .topTrailing) {
                if photo.isLivePhoto {
                    LiveBadge()
                        .padding(6)
                }
            }
            .overlay(alignment: .topTrailing) {
                if photo.isRaw == true {
                    Text("RAW")
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4).padding(.vertical, 2)
                        .background(.black.opacity(0.45), in: .rect(cornerRadius: 3))
                        .padding(6)
                }
            }
            .shadow(color: .black.opacity(hovering ? 0.30 : 0), radius: hovering ? 12 : 0, y: hovering ? 5 : 0)
            .scaleEffect(hovering ? 1.014 : 1)
            .animation(Theme.spring, value: hovering)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let favoriteAction {
                Button(photo.isFavorite ? "取消收藏" : "收藏", action: favoriteAction)
            }
            if let trashAction {
                // A custom label means the caller is offering something other
                // than the destructive "move to trash" (restore, for instance).
                Button(trashLabel ?? "移到回收站",
                       role: trashLabel == nil ? .destructive : nil,
                       action: trashAction)
            }
        }
        .onHover { hovering = $0 }
        .help(photo.fileName ?? "")
        // A grid of unlabelled buttons is unusable with VoiceOver, and an
        // accessibility label is also what makes the cell addressable at all.
        .accessibilityLabel(Text(photo.fileName ?? (photo.isVideo ? "视频" : "照片")))
        .accessibilityHint(Text(onToggle != nil ? (isSelected ? "取消选择" : "选择")
                                               : (photo.isVideo ? "播放视频" : "打开查看器")))
    }
}

// MARK: - Reusable photo wall
//
// Four surfaces (an ordinary album, search results, favourites and the bin) are
// all "a list of photos shown by day". They differ only in where the list came
// from, so the grouping and the justified rows live here once.

/// One day: a header carrying the date (and age, when it is known), then the
/// day's photos as justified rows.
struct DayBlock: View {
    let date: Date?
    let label: String?
    var age: String? = nil
    var trailing: String? = nil
    let photos: [Photo]
    let client: FnOSClient
    var selectedIds: Set<Int> = []
    var onToggle: ((Photo) -> Void)? = nil
    /// Passed straight to each cell, which is the only place that knows which
    /// photo a right-click landed on.
    var favoriteAction: ((Photo) -> Void)? = nil
    var trashLabel: String? = nil
    var trashAction: ((Photo) -> Void)? = nil
    let onOpen: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(headline).font(Theme.section)
                if let age {
                    Text(age)
                        .font(Theme.micro)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 4))
                }
                Spacer(minLength: 0)
                if let trailing {
                    Text(trailing).font(Theme.meta).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, Theme.gutter)

            JustifiedLayout {
                ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                    PhotoCell(
                        photo: photo,
                        client: client,
                        onToggle: onToggle.map { toggle in { toggle(photo) } },
                        isSelected: selectedIds.contains(photo.id),
                        favoriteAction: favoriteAction.map { action in { action(photo) } },
                        trashLabel: trashLabel,
                        trashAction: trashAction.map { action in { action(photo) } }
                    ) { onOpen(index) }
                    .photoAspect(photo.aspect)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.gutter)
        }
    }

    private var headline: String {
        if let label { return label }
        guard let date else { return "—" }
        return DayFormat.headline.string(from: date)
    }
}

/// Groups a flat photo list into days, newest first, and keeps one index space
/// across all of them so the viewer can step through the whole list rather than
/// stopping at midnight.
struct PhotoDayList: View {
    let photos: [Photo]
    let client: FnOSClient
    var emptyNote: String = "没有可显示的照片"
    var selectedIds: Set<Int> = []
    var onToggle: ((Photo) -> Void)? = nil
    /// Forwarded to every cell; nil leaves the grid without a context menu.
    var favoriteAction: ((Photo) -> Void)? = nil
    var trashLabel: String? = nil
    var trashAction: ((Photo) -> Void)? = nil
    let onOpen: ([Photo], Int) -> Void

    private struct Group: Identifiable {
        let id: String
        let date: Date?
        let items: [Photo]
        let start: Int
    }

    private var groups: [Group] {
        var order: [String] = []
        var buckets: [String: [Photo]] = [:]
        var dates: [String: Date?] = [:]

        for p in photos {
            let day = p.capturedAt.map { Calendar.current.startOfDay(for: $0) }
            let key = day.map { "\($0.timeIntervalSince1970)" } ?? "unknown"
            if buckets[key] == nil {
                buckets[key] = []
                dates[key] = day
                order.append(key)
            }
            buckets[key]?.append(p)
        }

        var out: [Group] = []
        var cursor = 0
        for key in order {
            let items = buckets[key] ?? []
            out.append(Group(id: key, date: dates[key] ?? nil, items: items, start: cursor))
            cursor += items.count
        }
        return out
    }

    var body: some View {
        if photos.isEmpty {
            Text(emptyNote)
                .font(Theme.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 160)
        } else {
            LazyVStack(alignment: .leading, spacing: Theme.sectionGap) {
                ForEach(groups) { g in
                    DayBlock(
                        date: g.date,
                        label: nil,
                        trailing: "\(g.items.count) 张",
                        photos: g.items,
                        client: client,
                        selectedIds: selectedIds,
                        onToggle: onToggle,
                        favoriteAction: favoriteAction,
                        trashLabel: trashLabel,
                        trashAction: trashAction
                    ) { local in
                        onOpen(photos, g.start + local)
                    }
                }
            }
            .padding(.vertical, Theme.sectionGap)
        }
    }
}

/// A day of the timeline: a header that carries the date, then the day's photos
/// as justified rows. The age badge belongs to a growth album, which has its own
/// day type (`AlbumDaySection`); the general timeline has no ages.
struct DaySection: View {
    @Environment(AppModel.self) private var model

    let day: TimelineDay
    let client: FnOSClient
    var selectedIds: Set<Int> = []
    var onToggle: ((Photo) -> Void)? = nil
    /// Forwarded to every cell; nil leaves the grid without a context menu.
    var favoriteAction: ((Photo) -> Void)? = nil
    var trashLabel: String? = nil
    var trashAction: ((Photo) -> Void)? = nil
    let onOpen: ([Photo], Int) -> Void

    @State private var photos: [Photo] = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(day.date.map { DayFormat.headline.string(from: $0) } ?? "\(day.month)月\(day.day)日")
                    .font(Theme.section)
                Spacer(minLength: 0)
                if let n = day.itemCount, n > 0 {
                    Text("\(n) 张").font(Theme.meta).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, Theme.gutter)

            content
                .padding(.horizontal, Theme.gutter)
        }
        // The grid is fetched once and kept here, out of `load(section)`'s
        // reach, so a write has to be part of the id or a trashed photo stays.
        .task(id: "\(day.id)-\(model.contentRevision)") { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if !loaded {
            RoundedRectangle(cornerRadius: Theme.rTile)
                .fill(.quaternary.opacity(0.4))
                .frame(height: 120)
                .overlay { ProgressView().controlSize(.small) }
        } else if photos.isEmpty {
            Text("这一天没有可显示的内容")
                .font(Theme.meta)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
        } else {
            JustifiedLayout { row }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var row: some View {
        ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
            PhotoCell(
                photo: photo,
                client: client,
                onToggle: onToggle.map { toggle in { toggle(photo) } },
                isSelected: selectedIds.contains(photo.id),
                favoriteAction: favoriteAction.map { action in { action(photo) } },
                trashLabel: trashLabel,
                trashAction: trashAction.map { action in { action(photo) } }
            ) { onOpen(photos, index) }
            .photoAspect(photo.aspect)
        }
    }

    private func load() async {
        guard let date = day.date else { loaded = true; return }
        // No `loaded` guard any more: the task id carries the write revision, so
        // a re-run is a refresh and must actually re-fetch.
        do {
            let page = try await client.gallery(
                from: FnOSDate.startOfDay(date), to: FnOSDate.endOfDay(date))
            photos = page.list ?? []
        } catch {
            // A cancelled task left its day alone; wiping here emptied the grid
            // of a day that had merely scrolled away.
            guard !Task.isCancelled else { return }
            photos = []
        }
        loaded = true
    }
}


/// The Live Photo mark: a small dark disc with concentric rings, the same idea
/// the source app uses. Kept as its own view because the TV grid needs the same
/// mark at a different size.
struct LiveBadge: View {
    var size: CGFloat = 16

    var body: some View {
        ZStack {
            Circle().fill(.black.opacity(0.55))
            Image(systemName: "livephoto")
                .font(.system(size: size * 0.62, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

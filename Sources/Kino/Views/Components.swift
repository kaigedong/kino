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

/// One photo in a grid. Restrained at rest; on hover it lifts with a hairline
/// and a shadow rather than drawing a selection frame. On a Mac the pointer is
/// the focus ring.
struct PhotoCell: View {
    let photo: Photo
    let client: FnOSClient
    let onOpen: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onOpen) {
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
                    .strokeBorder(.white.opacity(hovering ? 0.5 : 0.07), lineWidth: hovering ? 1.5 : 1)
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
        .onHover { hovering = $0 }
        .help(photo.fileName ?? "")
    }
}

/// A day of the timeline: a header that carries the date and, for a growth
/// album, the age, then the day's photos as justified rows.
struct DaySection: View {
    let day: TimelineDay
    let client: FnOSClient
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
                    Text(age)
                        .font(Theme.micro)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 4))
                }
                Spacer(minLength: 0)
                if let n = day.itemCount, n > 0 {
                    Text("\(n) 张").font(Theme.meta).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, Theme.gutter)

            content
                .padding(.horizontal, Theme.gutter)
        }
        .task(id: day.id) { await load() }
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
            PhotoCell(photo: photo, client: client) { onOpen(photos, index) }
                .photoAspect(photo.aspect)
        }
    }

    private func load() async {
        guard !loaded else { return }
        guard let date = day.date else { loaded = true; return }
        do {
            let page = try await client.gallery(
                from: FnOSDate.startOfDay(date), to: FnOSDate.endOfDay(date))
            photos = page.list ?? []
        } catch {
            photos = []
        }
        loaded = true
    }
}

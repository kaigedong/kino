import SwiftUI

/// One square photograph in a grid, drawn the same way everywhere so a
/// photograph looks the same whether it was found in the timeline, an album or
/// a category.
struct PhotoTile: View {
    let photo: Photo
    let client: FnOSClient
    /// The cell, square. A photograph grid derives this from its own width (see
    /// `PhotoGrid`); `TVTheme.tile` is only the value before that measurement
    /// arrives.
    var size: CGFloat = TVTheme.tile
    /// How much bigger or smaller than the tile it was drawn for this one is.
    /// A 34pt badge on a 211pt tile is a speck in the corner; on a 391pt tile it
    /// is a stamp. The badge rides the tile instead of keeping its old size.
    var badgeScale: CGFloat = 1

    var body: some View {
        RemoteImage(path: photo.thumbPath(.s, client), client: client)
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: TVTheme.rTile))
            .overlay(alignment: .topTrailing) {
                if photo.isLivePhoto {
                    badge("livephoto")
                } else if photo.isVideo {
                    badge("play.fill")
                }
            }
    }

    private func badge(_ symbol: String) -> some View {
        ZStack {
            Circle().fill(.black.opacity(0.55))
            Image(systemName: symbol)
                .font(.system(size: TVTheme.badgeGlyph * badgeScale, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 34 * badgeScale, height: 34 * badgeScale)
        .padding(9 * badgeScale)
    }
}

/// Where the highlight belongs after the view hierarchy has changed.
///
/// tvOS keeps no memory of this by itself. Whenever the thing holding the focus
/// is disabled or removed — the viewer covering a grid, a pushed screen
/// replacing the wall it came from — the focus engine starts again from the
/// first focusable thing it can find, which is the tab bar at the top of the
/// screen. That is the mechanism behind both bugs this file exists to prevent:
/// a person who drilled into a subcategory landing on nothing, and a person who
/// closed a video landing back on the first tile of the day.
///
/// So the views that can take focus back say how they are identified, and the
/// screen that caused the change names the one it wants:
///
///     .cell(group: "timeline:2026-12-06", index: 7)   // the eighth photograph
///     .control("album31")                             // the album card
///
/// Anything that matches consumes the request and clears it; anything that does
/// not match ignores it. A request never survives a mismatched screen, so a
/// stale one cannot move the focus somewhere the person did not ask for.
@MainActor
@Observable
final class FocusRelay {
    enum Target: Equatable {
        /// One cell of a photograph grid, named by the grid's group.
        case cell(group: String, index: Int)
        /// One card or chip, named by its key.
        case control(String)
    }

    var pending: Target?

    func focus(_ target: Target?) {
        pending = target
    }

    /// A request that belongs to a group of cells: the grid consumes it.
    func takeCell(group: String) -> Int? {
        guard case let .cell(requested, index) = pending, requested == group else {
            return nil
        }
        pending = nil
        return index
    }

    /// The same request, for a group that is on screen as several grids at
    /// once. A dated list is one name over one grid per day, so the name alone
    /// cannot say which grid should take the highlight; the position can. Only
    /// the grid whose range holds it consumes the request, and the answer is
    /// the index inside that grid.
    func takeCell(group: String, within range: Range<Int>) -> Int? {
        guard case let .cell(requested, index) = pending,
              requested == group, range.contains(index) else {
            return nil
        }
        pending = nil
        return index - range.lowerBound
    }

    /// A request that belongs to one control: the control consumes it.
    func takeControl(_ key: String) -> Bool {
        guard case let .control(requested) = pending, requested == key else {
            return false
        }
        pending = nil
        return true
    }
}

/// The arithmetic every grid and wall in the app lays itself out with: one
/// square cell per column, the gaps taken out of the content width.
///
/// It is one function because it was three copies. The photograph grid, the wall
/// of album covers and the recycle bin all asked the same question — how wide is
/// a cell in a grid of N columns over this width — and the only way a wall of
/// albums lines up column for column with the photographs under it is if the
/// three answers are the same arithmetic.
enum TVGrid {
    /// The tile the badge was drawn for: six columns on the 1648pt of content
    /// width this app actually gets. A tile is square, so one dimension says how
    /// much of the drawn size a badge should keep — a 34pt badge is right on a
    /// 251pt tile and a speck on a 391pt one.
    static let badgeBaseline: CGFloat = 251

    /// (content width - the gaps) / columns. `TVTheme.tile` is the answer before
    /// the first measurement arrives: a cell that only said "be square" would be
    /// sized by the photograph inside it and the row would come out ragged.
    static func tile(width: CGFloat, columns: Int,
                     gap: CGFloat = TVTheme.tileGap) -> CGFloat {
        guard width > 0 else { return TVTheme.tile }
        let gaps = gap * CGFloat(columns - 1)
        return (width - gaps) / CGFloat(columns)
    }

    /// The columns for a grid of `tile`-wide cells: the other half of the same
    /// arithmetic, written once so every grid spaces its rows the same way.
    static func columns(tile: CGFloat, count: Int,
                        gap: CGFloat = TVTheme.tileGap) -> [GridItem] {
        Array(repeating: GridItem(.fixed(tile), spacing: gap), count: count)
    }
}

/// A grid of photographs that are not one day: an album, a person, a category,
/// a search result, or one day of a dated list. The viewer steps through the
/// list `pageList` names, which is the whole filtered run when this grid is one
/// day of it.
struct PhotoGrid: View {
    let photos: [Photo]
    let client: FnOSClient
    /// Which list this is, for the focus relay. Two grids can be on screen at
    /// once — every day of a growth album has its own — and only the one that
    /// was left should take the highlight back.
    var group: String = ""
    /// Where this grid starts inside `pageList`. Zero when the grid is the whole
    /// list.
    var indexOffset: Int = 0
    /// The list to hand the viewer. Nil means `photos` is already the whole list.
    var pageList: [Photo]?
    /// The list's name above this one, when a list is drawn as one grid per day
    /// but the days do not share a `pageList` (the timeline fetches a day at a
    /// time). The date list leaves these nil: its days are one run, and a press
    /// that leaves a grid finds the next day by position.
    var leading: String?
    var following: String?
    /// The focus anchor of the control an up press out of the first row lands
    /// on. Only used when the grid has nothing above it in its own list.
    var navTarget: String?
    let onOpen: ([Photo], Int) -> Void

    /// How many photographs stand in a row, from 设置 → 外观 → 每行照片数.
    ///
    /// Not "as many 190pt cells as fit", which is what this was: on a 1920-wide
    /// screen that came out at seven 190pt tiles with 300pt of empty canvas beside
    /// them. The tile is the content width with the gaps taken out, divided by the
    /// column count, so changing the number resizes the grid instead of resizing
    /// the hole it sits in. Every `PhotoGrid` in the app reads this, which is what
    /// makes the setting apply to the timeline, the favourites, an album, a person,
    /// a scene and a growth album at once. The walls of cards (`CoverWall`) read
    /// the same setting and do the same arithmetic, so a wall of albums and the
    /// photographs under it line up column for column.
    @Environment(AppSettings.self) private var settings
    @Environment(FocusRelay.self) private var relay
    /// Read from the environment rather than built here: every grid in the app
    /// reports into the one the window owns, so the backdrop behind the timeline
    /// and the one behind an album are the same layer.
    @Environment(FocusAmbience.self) private var ambience
    /// The focus topology: every cell of every grid on screen, and the guides
    /// that name them. See `FocusGuide.swift` for why the grid states this at
    /// all instead of letting the engine do the geometry.
    private let anchors = FocusAnchors.shared
    @FocusState private var focus: Int?
    /// Where the highlight sat in each row when it left that row, so an up press
    /// into a short row returns to the cell the person was on rather than to the
    /// column above the one they pressed from.
    @State private var rowMemory: [Int: Int] = [:]
    /// The position this grid last put the highlight on. A delete shrinks the
    /// list under the highlight and the view it sat on goes with the
    /// photograph, so the grid has to know where it was to put it back.
    @State private var highlighted: Int?
    /// The width the grid was given, measured rather than assumed. A tile that
    /// only said "be square" would be sized by the photograph inside it and the
    /// row would come out ragged; the cell needs a number, and the honest one is
    /// the content width the grid is actually handed.
    @State private var width: CGFloat = 0

    /// (content width - the gaps) / columns: 1808 and six columns is the 278pt
    /// this formula gives on paper, but the width that arrives here is measured,
    /// and the measured content width is 1648 — the tvOS tab bar keeps a safe area
    /// on both sides — so six columns is really 251pt. The old fixed 190 left a
    /// third of the content width empty beside the last tile of every row.
    private var tile: CGFloat {
        TVGrid.tile(width: width, columns: settings.columns)
    }

    private var columnCount: Int { max(settings.columns, 1) }

    /// The positions of one row, by their index in `photos`. Rows are the unit
    /// the focus engine is told about, and a day whose count is not a multiple
    /// of the column count ends on a short one.
    private var rows: [[Int]] {
        stride(from: 0, to: photos.count, by: columnCount).map { start in
            Array(start ..< min(start + columnCount, photos.count))
        }
    }

    private var column: Int { (focus ?? 0) % columnCount }
    private var focusRow: Int? { focus.map { $0 / columnCount } }

    /// The name a cell is registered under. The position in the whole run rather
    /// than in this grid: a day of a dated list has no cells of its own to name
    /// the day below with.
    private func cellKey(_ local: Int) -> String { "\(group)#\(indexOffset + local)" }

    /// One half of a row gap: the gap keeps its height and each half answers one
    /// direction.
    private static let rowGapBand: CGFloat = TVTheme.tileGap / 2
    /// The band pulled out of the flow at a grid's edge. Tall enough to be a
    /// target for a press, small enough to live in the gap that is already there.
    private static let edgeBand: CGFloat = 12

    /// One cell, hosted so the guides can name it. The button, its card effect and
    /// its focus are still SwiftUI; hosting it is what a `UIFocusGuide` needs to
    /// be able to point at a single photograph.
    private func cell(_ position: Int) -> some View {
        FocusAnchor(key: cellKey(position),
                    size: CGSize(width: tile, height: tile),
                    anchors: anchors) {
            Button {
                onOpen(pageList ?? photos, indexOffset + position)
            } label: {
                PhotoTile(photo: photos[position], client: client, size: tile,
                          badgeScale: badgeScale)
            }
            .buttonStyle(.card)
            .focused($focus, equals: position)
        }
    }

    /// Where a down press out of `row` should land. Inside the grid that is the
    /// same column of the row below, or the last cell of that row when the row
    /// is shorter — the case the engine cannot find by itself. Past the last row
    /// it is the first row of the day below, reached by position in a dated list
    /// and by name in the timeline.
    private func downTarget(fromRow row: Int, column: Int) -> String? {
        guard rows.indices.contains(row) else { return nil }
        if row + 1 < rows.count {
            let below = rows[row + 1]
            return cellKey(below[min(column, below.count - 1)])
        }
        // The day below starts its own rows, so the column is clamped to what
        // that day's first row actually holds.
        if let following {
            guard let count = anchors.count(of: following) else { return nil }
            return "\(following)#\(min(column, min(columnCount, count) - 1))"
        }
        guard pageList != nil else { return nil }
        let next = indexOffset + photos.count
        guard let count = anchors.count(of: group, startingAt: next) else { return nil }
        return "\(group)#\(next + min(column, min(columnCount, count) - 1))"
    }

    /// Where an up press into `row` should land: the cell that row was left on.
    private func upTarget(intoRow row: Int) -> String? {
        guard rows.indices.contains(row), row > 0 else { return nil }
        if let remembered = rowMemory[row - 1] { return cellKey(remembered) }
        let above = rows[row - 1]
        return cellKey(above[min(column, above.count - 1)])
    }

    /// Where an up press out of the first row lands: the last cell of the list
    /// above, or the control that owns the top of the screen.
    private var aboveTarget: String? {
        if pageList != nil, indexOffset > 0 { return "\(group)#\(indexOffset - 1)" }
        if let leading, let count = anchors.count(of: leading), count > 0 {
            return "\(leading)#\(count - 1)"
        }
        return navTarget
    }

    private var badgeScale: CGFloat {
        guard width > 0 else { return 1 }
        return tile / TVGrid.badgeBaseline
    }

    var body: some View {
        // Rows, not one matrix. Each row is the unit a press moves between, and
        // each gap between two rows carries the guide that says which cell the
        // press lands on. The bands are not decoration: a guide is only honored
        // inside the bounds of the view that owns it, so they are real views the
        // height of the gaps the grid already drew — the row gap is split between
        // them, and a band at a grid's edge rides in the air above or below the
        // last row as an overlay, so the rhythm of the grid is unchanged.
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                let _ = anchors.revision
                HStack(spacing: TVTheme.tileGap) {
                    ForEach(row, id: \.self) { position in
                        cell(position)
                    }
                }
                // The two bands above the first row, both overlays so the grid
                // keeps the shape it had. The upper one is the way in from
                // whatever owns the top of the screen — the tab bar, a 返回 chip —
                // and the lower one is the way back up to it. Two, because the
                // engine takes the nearest band in the direction of the press:
                // from above that is the upper one, from the first row it is the
                // lower one. Without the upper one a screen whose content starts
                // left of the selected tab was unreachable: down from 分类 had
                // nothing under its column at all.
                .overlay(alignment: .top) {
                    if rowIndex == 0 {
                        VStack(spacing: 0) {
                            FocusGuideStrip(anchors: anchors,
                                            target: rows.isEmpty || focusRow != nil
                                                ? nil
                                                : cellKey(0),
                                            width: width, height: Self.edgeBand)
                            FocusGuideStrip(anchors: anchors,
                                            target: focusRow == 0 ? aboveTarget : nil,
                                            width: width, height: Self.edgeBand)
                        }
                        .offset(y: -Self.edgeBand * 2)
                    }
                }
                // The band below the last row: down into the day below.
                .overlay(alignment: .bottom) {
                    if rowIndex == rows.count - 1 {
                        FocusGuideStrip(anchors: anchors,
                                        target: focusRow == rowIndex
                                            ? downTarget(fromRow: rowIndex, column: column)
                                            : nil,
                                        width: width, height: Self.edgeBand)
                            .offset(y: Self.edgeBand)
                    }
                }

                if rowIndex < rows.count - 1 {
                    // Upper band: down out of this row. Lower band: up into the
                    // next one, which returns to the cell that row was left on.
                    // The two halves are the row spacing, split, so the grid's
                    // rhythm does not change.
                    FocusGuideStrip(anchors: anchors,
                                    target: focusRow == rowIndex
                                        ? downTarget(fromRow: rowIndex, column: column)
                                        : nil,
                                    width: width, height: Self.rowGapBand)
                    FocusGuideStrip(anchors: anchors,
                                    target: focusRow == rowIndex + 1
                                        ? upTarget(intoRow: rowIndex + 1)
                                        : nil,
                                    width: width, height: Self.rowGapBand)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onAppear {
            anchors.record(group, start: indexOffset, count: photos.count)
            restoreFocus()
        }
        .onChange(of: relay.pending) { _, _ in restoreFocus() }
        .onChange(of: focus) { before, now in
            if let before, columnCount > 0 { rowMemory[before / columnCount] = before }
            if let now { highlighted = now }
            prefetchOriginal(at: now)
            // The photograph under the highlight is the one the window's
            // backdrop is made from. A grid never reports the highlight leaving
            // it: the last photograph stays behind everything until another
            // grid, or another tile of this one, says otherwise.
            if let now, photos.indices.contains(now) {
                ambience.focus(photos[now])
            }
        }
        .onChange(of: photos.count) { before, now in
            anchors.record(group, start: indexOffset, count: now)
            restoreFocus()
            // A delete is the one write that makes this list shorter. The
            // highlight was on the photograph that is gone, so the focus engine
            // is left holding nothing and the next arrow press scrolls the page
            // instead of moving the highlight. Only a grid whose count changed
            // gets here, which is the grid the delete came from; the position
            // now holds the photograph that took the deleted one's place.
            guard now < before, let position = highlighted else { return }
            DispatchQueue.main.async {
                guard focus == nil, !photos.isEmpty else { return }
                focus = min(position, photos.count - 1)
            }
        }
    }

    /// 原图预热: the tile the highlight is resting on is the one most likely to be
    /// opened, so its original is fetched now, while nothing is waiting for it.
    /// This is the tile's job and not the viewer's — by the time the viewer opens,
    /// the original it needs is either in the cache or late.
    ///
    /// A RAW original is a NAS-side render of ten seconds and eight megabytes, so
    /// this is a switch and not a law (设置 → 加载 → 原图预热).
    private func prefetchOriginal(at position: Int?) {
        guard settings.prefetchOriginals,
              let position, photos.indices.contains(position),
              let path = photos[position].thumbPath(.o, client) else { return }
        RemoteImages.shared.prefetch(path, client: client)
    }

    private func restoreFocus() {
        guard !photos.isEmpty else { return }
        // The range first: on a dated list every day's grid shares the name, and
        // only the day that holds the position may answer. A grid that is the
        // whole list (no `pageList`) also takes a stale position past its end —
        // the last tile was deleted while it was open — and clamps it, rather
        // than leaving the highlight on nothing.
        //
        // The second half is only for that whole-list grid. A day of a dated list
        // is not the whole list just because it starts at 0: it used to test
        // `indexOffset == 0` and so the first day consumed every request the
        // other days had not taken yet, clamping the highlight onto its own first
        // tile. Opening the third day of a search result and closing it put the
        // highlight back on the first day.
        var requested = relay.takeCell(group: group,
                                      within: indexOffset ..< indexOffset + photos.count)
        if requested == nil, pageList == nil {
            requested = relay.takeCell(group: group).map { min(max($0, 0), photos.count - 1) }
        }
        guard let requested else { return }
        let clamped = min(max(requested, 0), photos.count - 1)
        // The viewer covering the grid comes off in this same update, and the
        // engine re-homes the moment it loses the highlight: it lands on the tab
        // bar, which switches tab and pops the screen that was behind the
        // viewer. Measured: asking one turn later put the highlight back on the
        // cell, into a screen that no longer existed. So ask in this pass, and
        // ask again in the next one for the case this pass cannot serve — a
        // screen being pushed, where the grid is still disabled while it runs.
        focus = clamped
        DispatchQueue.main.async {
            if focus != clamped { focus = clamped }
        }
    }
}

/// A card for something that holds photographs: an album, a person, a category.
/// A cover that is missing or will not load leaves the name readable rather than
/// an empty hole, so a wall of nine cards is still usable.
struct CoverCard<Footer: View>: View {
    let coverPath: String?
    let client: FnOSClient
    let title: String
    let subtitle: String?
    /// What the cover slot shows when the cover is missing or will not load: the
    /// person wall names a person, an album wall names a photograph. Nil leaves
    /// the slot to `RemoteImage`, which is what the photograph grid does.
    var placeholderSymbol: String? = nil
    /// The card's width, handed down by the wall. A cover is square, so the
    /// width is also its height; the text under it keeps its size and takes the
    /// same width, so a wider column is a bigger cover rather than a bigger
    /// font.
    var size: CGFloat = TVTheme.tile
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                Rectangle().fill(.quaternary.opacity(0.25))
                if let placeholderSymbol {
                    // Under the cover, not over it: it is the answer to a card
                    // with no picture, and it has to stay out of the way of one
                    // that arrives.
                    Image(systemName: placeholderSymbol)
                        .font(.system(size: size * 0.3))
                        .foregroundStyle(.secondary)
                }
                if let coverPath {
                    RemoteImage(path: coverPath, client: client,
                                holdsPlaceholder: placeholderSymbol == nil,
                                showsBrokenGlyph: placeholderSymbol == nil)
                }
                footer()
            }
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: TVTheme.rTile))

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(TVTheme.body.weight(.medium))
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(TVTheme.meta)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: size, alignment: .leading)
        }
        .padding(.bottom, 8)
    }
}

extension CoverCard where Footer == EmptyView {
    init(coverPath: String?, client: FnOSClient, title: String, subtitle: String?,
         placeholderSymbol: String? = nil, size: CGFloat = TVTheme.tile) {
        self.init(coverPath: coverPath, client: client, title: title, subtitle: subtitle,
                  placeholderSymbol: placeholderSymbol, size: size) { EmptyView() }
    }
}

/// A grid of cover cards, for walls of albums, people and categories.
///
/// The wall builds the button rather than the caller so every card is named in
/// the focus relay: coming back out of a pushed screen has to put the highlight
/// back on the card that opened it, and only a control that knows its own key
/// can accept that request.
///
/// It lays itself out the way `PhotoGrid` does, from 设置 → 外观 → 每行照片数 and
/// the content width it is handed, so six albums stand in six columns over six
/// photographs. The card is built with the width its column came out at, because
/// a `VStack` of cover, title and subtitle cannot be sized from outside without
/// the cover's own shape driving the column instead.
struct CoverWall<Item: Identifiable, Card: View>: View {
    let items: [Item]
    /// Prefix of the card's focus key: `album`, `person`, `scene`, `media`. It
    /// has to agree with the route's `originKey` or the card will not be found.
    let keyPrefix: String
    let action: (Item) -> Void
    /// The control an up press out of the wall's first row lands on. Nil means
    /// the tab this wall belongs to, which is what a tab root wants.
    var navTarget: String?
    /// The card for one item, at the width this wall's columns came out at.
    @ViewBuilder let card: (Item, CGFloat) -> Card

    @Environment(FocusRelay.self) private var relay
    @Environment(AppSettings.self) private var settings
    private let anchors = FocusAnchors.shared
    @FocusState private var focus: String?
    /// Where the highlight sat in each row when it left that row, so an up press
    /// returns to the card that row was left on.
    @State private var rowMemory: [Int: String] = [:]
    /// Measured, not assumed: the content width the wall is really given. The
    /// tvOS tab bar keeps a safe area on both sides, so this is narrower than the
    /// screen by about 80pt a side.
    @State private var width: CGFloat = 0

    /// (content width - the gaps) / columns — the same arithmetic `PhotoGrid`
    /// uses for its tiles, from the one function that holds it. `TVTheme.tile` is
    /// only the answer before the first measurement arrives.
    private var cardWidth: CGFloat {
        TVGrid.tile(width: width, columns: settings.columns)
    }

    private func key(_ item: Item) -> String { "\(keyPrefix)\(item.id)" }

    private var columnCount: Int { max(settings.columns, 1) }

    /// The rows the wall is drawn in. Same reason as `PhotoGrid`: a row is the
    /// unit a press moves between, and a short last row is what the engine
    /// cannot reach by itself.
    private var rows: [[Item]] {
        stride(from: 0, to: items.count, by: columnCount).map { start in
            Array(items[start ..< min(start + columnCount, items.count)])
        }
    }

    private var focusedIndex: Int? {
        guard let focus, let index = items.firstIndex(where: { key($0) == focus }) else {
            return nil
        }
        return index
    }
    private var focusRow: Int? { focusedIndex.map { $0 / columnCount } }
    private var column: Int { (focusedIndex ?? 0) % columnCount }

    /// The card a down press out of `row` lands on: same column below, clamped to
    /// what that row holds.
    private func downTarget(fromRow row: Int) -> String? {
        guard rows.indices.contains(row), row + 1 < rows.count else { return nil }
        let below = rows[row + 1]
        return key(below[min(column, below.count - 1)])
    }

    /// The card an up press into `row` lands on: the one that row was left on.
    private func upTarget(intoRow row: Int) -> String? {
        guard rows.indices.contains(row), row > 0 else { return nil }
        if let remembered = rowMemory[row - 1] { return remembered }
        let above = rows[row - 1]
        return key(above[min(column, above.count - 1)])
    }

    private static var rowGapBand: CGFloat { TVTheme.tileGap / 2 }
    private static var edgeBand: CGFloat { 12 }

    /// One card, hosted so a guide can name it.
    private func cell(_ item: Item) -> some View {
        FocusAnchor(key: key(item), size: nil, anchors: anchors) {
            Button {
                action(item)
            } label: {
                card(item, cardWidth)
            }
            .buttonStyle(.card)
            .focused($focus, equals: key(item))
        }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                HStack(spacing: TVTheme.tileGap) {
                    ForEach(row) { item in
                        cell(item)
                    }
                }
                // Two bands above the first row, and only one of them is live at
                // a time: the way in is for a press that comes from outside, the
                // way up is for a press out of the first row. Both live, and the
                // unaimed one would answer the other's press — measured on the
                // search overlay, where "up" from the first tile came back to the
                // first tile instead of leaving the grid.
                //
                // The upper one is the way in from the tab bar: a tab root whose only card sits left of the
                // selected tab used to swallow the press — down from 分类 moved
                // nowhere — so entering names the first card instead of asking
                // the engine to find something under that column. The lower one
                // is the way up: it names the tab this wall belongs to, because
                // geometry picked whichever tab sat over the column that was left
                // ("up" out of 人物 selected 相册).
                .overlay(alignment: .top) {
                    if rowIndex == 0 {
                        VStack(spacing: 0) {
                            FocusGuideStrip(anchors: anchors,
                                            target: rows.isEmpty || focusRow != nil
                                                ? nil
                                                : key(items[0]),
                                            width: width, height: Self.edgeBand)
                            FocusGuideStrip(anchors: anchors,
                                            target: focusRow == 0
                                                ? (navTarget ?? anchors.currentTab)
                                                : nil,
                                            width: width, height: Self.edgeBand)
                        }
                        .offset(y: -Self.edgeBand * 2)
                    }
                }
                if rowIndex < rows.count - 1 {
                    FocusGuideStrip(anchors: anchors,
                                    target: focusRow == rowIndex
                                        ? downTarget(fromRow: rowIndex)
                                        : nil,
                                    width: width, height: Self.rowGapBand)
                    FocusGuideStrip(anchors: anchors,
                                    target: focusRow == rowIndex + 1
                                        ? upTarget(intoRow: rowIndex + 1)
                                        : nil,
                                    width: width, height: Self.rowGapBand)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onAppear { restoreFocus() }
        .onChange(of: relay.pending) { _, _ in restoreFocus() }
        .onChange(of: focus) { before, _ in
            if let before, let index = items.firstIndex(where: { key($0) == before }) {
                rowMemory[index / columnCount] = before
            }
        }
    }

    private func restoreFocus() {
        guard case let .control(requested) = relay.pending,
              items.contains(where: { key($0) == requested }),
              relay.takeControl(requested) else { return }
        DispatchQueue.main.async { focus = requested }
    }
}

/// A screen title with an optional count beside it. Every section starts with
/// one so the person knows which tab they are in without looking back at the bar.
///
/// A tab root keeps the 40pt heading: it is the one thing on a wall of cards and
/// there is nothing above it to compete with. A list of photographs does not —
/// the grid is the screen — so it titles itself at 24 and the count steps down
/// with it rather than towering over it.
struct SectionHeader: View {
    let title: String
    var subtitle: String?
    var trailing: AnyView?
    var compact = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: compact ? 14 : 18) {
            Text(title).font(compact ? TVTheme.listTitle : TVTheme.display)
            if let subtitle {
                Text(subtitle)
                    .font(compact ? TVTheme.small : TVTheme.body)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            trailing
        }
    }
}

/// An icon control for a list's header row: one focusable thing in the corner,
/// named in the focus relay so closing what it opened can hand the highlight
/// back to it.
struct HeaderButton: View {
    let symbol: String
    /// What a screen reader says. The icon alone does not name itself.
    let label: String
    /// The key `FocusRelay.control` uses to find this button again.
    let key: String
    let action: () -> Void

    @Environment(FocusRelay.self) private var relay
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .frame(width: 48, height: 48)
        }
        .buttonStyle(.card)
        .focused($focused)
        .accessibilityLabel(Text(label))
        .onAppear { restoreFocus() }
        .onChange(of: relay.pending) { _, _ in restoreFocus() }
    }

    private func restoreFocus() {
        guard relay.takeControl(key) else { return }
        DispatchQueue.main.async { focused = true }
    }
}

/// The way out of a pushed screen, on screen.
///
/// Menu is the way a person expects to go back, and it works from anywhere now
/// that the tab bar owns the route. This exists for the case where Menu is not
/// enough: a screen whose list came back empty has nothing to put the highlight
/// on, so without a control of its own it is a page with no focus and no clue.
/// With the chip in the header there is always somewhere for the focus to land,
/// and the way out is visible rather than remembered.
struct BackChip: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 20, weight: .semibold))
                Text("返回").font(TVTheme.meta)
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 118, minHeight: 56)
        }
        .buttonStyle(.card)
        .accessibilityLabel(Text("返回上一级"))
    }
}

/// A list screen: title, optional note, and a grid. Used by every pushed page
/// (one album, one person, one category, the favourites, the recycle bin).
struct PhotoListScreen: View {
    let title: String
    var subtitle: String?
    let photos: [Photo]
    let client: FnOSClient
    /// Which list this is, for the focus relay and for the viewer's return trip.
    var group: String = ""
    let onOpen: ([Photo], Int) -> Void
    /// True until the first load finishes: an empty list still loading is not
    /// the same thing as an empty list.
    var loading = false
    var emptyText = "这里没有可显示的照片"
    /// False for a screen that is already one type (a media type): a 视频 row on
    /// the 视频 screen is a control that cannot do anything.
    var filterable = true
    /// Nil at a tab root; set on a pushed screen. Menu is handled by the tab bar
    /// that owns the route; this is the on-screen chip and its only job is to
    /// call the same pop.
    var onBack: (() -> Void)?

    @Environment(FocusRelay.self) private var relay
    /// What the rail is set to. `@State` on purpose: every list keeps its own
    /// narrowing, so a type chosen in an album does not follow the person into
    /// the next album or back to the timeline.
    @State private var filter: PhotoTypeFilter = .all
    /// 范围 is not offered on a pushed list — it would mean "leave this album" —
    /// so this only exists to give the rail's binding somewhere to write.
    @State private var scope: PhotoScope = .all
    @State private var railOpen = false

    /// Only the types this list actually holds. A row that would come back empty
    /// is a dead end, so `PhotoTypeFilter.present` does not draw it.
    private var types: [PhotoTypeFilter] { PhotoTypeFilter.present(in: photos) }

    private var canFilter: Bool {
        filterable && FilterRail.offers(types: types, scope: nil)
    }

    /// The focus anchor of the control an up press out of the first row lands
    /// on. One per screen: the pill when the screen has a filter to open, and
    /// the 返回 chip when it does not. Both are the screen's own top control, and
    /// naming one of them is what makes the landing the same every time instead
    /// of whichever thing the engine found nearest that column.
    private var navKey: String {
        "nav:\(group.isEmpty ? "pushed" : group)"
    }

    /// The count beside the title says how many the list holds; once the rail has
    /// narrowed it, the number that matters is what is on screen. Replacing the
    /// total keeps the line from claiming 1,699 items over a dozen videos.
    ///
    /// The narrowing itself is not repeated here — the pill already says
    /// 「· 视频」 — so a narrowed list states only how many are left.
    private var shownSubtitle: String? {
        guard filter != .all else { return subtitle }
        return "\(photos.filter { filter.matches($0) }.count) 张"
    }

    var body: some View {
        FilterRailLayer(open: $railOpen, scope: nil,
                        chosenScope: $scope, chosenType: $filter,
                        types: types,
                        gridTarget: .cell(group: group, index: 0)) {
            ScrollView {
                VStack(alignment: .leading, spacing: TVTheme.sectionGap) {
                    // Menu is the way back, and the tab bar answers it from
                    // anywhere. This row is the way back that is *visible*: a
                    // screen whose list came back empty has nothing to put the
                    // highlight on, and a page with no focus and no clue looks
                    // frozen. The chip and the title share one line, so the
                    // title costs the grid the chip's 56pt instead of a stacked
                    // header's 100.
                    HStack(alignment: .center, spacing: 22) {
                        if let onBack {
                            // Hosted so an up press out of the first row names
                            // it: 返回 is this screen's own top control, and
                            // naming it is what makes the landing the same every
                            // time instead of whichever thing the engine found
                            // nearest that column.
                            FocusAnchor(key: navKey, size: nil, anchors: .shared) {
                                BackChip(action: onBack)
                            }
                        }
                        // With a filter the title sits inside the tab — the rail
                        // collapsed is what the tab is, and the rail is where
                        // this list gets narrowed. Without one (a media type,
                        // which is already one type) there is nothing to open,
                        // so it is the plain heading it always was.
                        if canFilter {
                            FilterPill(title: title, count: shownSubtitle ?? "",
                                       scope: scope, type: filter, open: railOpen)
                        } else {
                            SectionHeader(
                                title: title,
                                subtitle: shownSubtitle.map { $0.isEmpty ? "" : $0 },
                                compact: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, TVTheme.topPadding)

                    if photos.isEmpty {
                        if loading {
                            ProgressView().padding(.top, 60)
                        } else {
                            Text(emptyText)
                                .font(TVTheme.body)
                                .foregroundStyle(.tertiary)
                                .padding(.top, 40)
                        }
                    } else {
                        DatedPhotoList(photos: photos, client: client, group: group,
                                       filter: filter, emptyText: narrowedEmptyText,
                                       navTarget: navKey, onOpen: onOpen)
                    }
                }
                .padding(.horizontal, TVTheme.gutter)
                .padding(.bottom, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear {
            // Focus belongs on the first photograph of a screen that was just
            // pushed, not on the tab bar it was pushed from. Asking the grid for
            // cell 0 covers the load that is still in flight: the grid claims
            // the request when it appears.
            relay.focus(.cell(group: group, index: 0))
        }
        .onExitCommand {
            // The rail answers Menu first when it is up and closes one turn
            // later, so this press is still the rail's business and must not
            // also leave the screen.
            guard !railOpen else { return }
            if let onBack { onBack() }
        }
    }

    /// What a narrowed list says when nothing matches.
    private var narrowedEmptyText: String {
        "没有\(filter.title)"
    }
}

/// One media type's photographs. `file_type` on `gallery/getList` is accepted
/// and ignored, so this goes through the search endpoint, which is the only one
/// that really filters.
struct MediaTypeScreen: View {
    let title: String
    let token: String
    let client: FnOSClient
    var group: String = ""
    let onOpen: ([Photo], Int) -> Void
    var onBack: (() -> Void)?

    @Environment(TimelineStore.self) private var store
    @State private var photos: [Photo] = []
    @State private var loaded = false

    var body: some View {
        PhotoListScreen(
            title: title,
            subtitle: photos.isEmpty ? nil : "\(photos.count) 张",
            photos: photos,
            client: client,
            group: group,
            onOpen: { list, index in onOpen(list, index) },
            loading: !loaded,
            filterable: false,
            onBack: onBack
        )
        // A write in the viewer refreshes the library rather than reloading it,
        // so the list behind it has to watch the refresh counter: this is the
        // same rule the other filtered screens follow.
        .task(id: store.generation) {
            if let page = try? await client.search(filters: [.init(name: "file_type", value: token)]) {
                photos = page.list ?? []
            }
            loaded = true
        }
    }
}

/// One screen over another, with a back press we handle ourselves.
///
/// `NavigationStack` was doing this, and on the TV the Menu button sometimes
/// left the app instead of going back: the press reached the shell even though a
/// screen was pushed. Owning the route makes the behaviour the same everywhere
/// and, unlike the system stack, it also swallows Menu at the root — a tab is
/// not a place the app should quit from.
struct ScreenDeck<Root: View, Detail: View>: View {
    let isShowingDetail: Bool
    let onBack: () -> Void
    @ViewBuilder let root: () -> Root
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        ZStack {
            root()
                .opacity(isShowingDetail ? 0 : 1)
                .disabled(isShowingDetail)
                .allowsHitTesting(!isShowingDetail)

            if isShowingDetail {
                detail()
                    .transition(.opacity)
            }
        }
        // The deck answers Menu itself. The screens inside it answer too, and
        // the inner handler is the one that runs when the focus is in the
        // detail; this is the safety net for a detail that has no focusable
        // content of its own — without it a press that reaches nothing here
        // would be swallowed by the tab bar and the screen would look frozen.
        .onExitCommand {
            if isShowingDetail { onBack() }
        }
        .animation(TVTheme.spring, value: isShowingDetail)
    }
}

import SwiftUI

/// The portable half of `Sources/Kino/Design/Theme.swift`.
///
/// That file is not compiled here: `Theme.label3` is `Color(nsColor:)` and tvOS
/// has no `NSColor`, so the whole file is macOS-only today. Everything below is
/// the same value the Mac uses, except type size, which has to be larger because
/// a TV is read from three metres rather than an arm's length. A colour that
/// appears here and not in `Theme.swift` is a bug.
enum TVTheme {

    // MARK: - Type

    // Sized for three metres, not an arm's length. The first pass was the Mac's
    // sizes plus a little and it read as tiny on the TV: the floor for body text
    // on a ten-foot screen is around 22pt, and headers have to clear 40.
    //
    // A list is the exception, and it is the reason this scale was reset. A
    // 40pt title, a row of shortcuts, a 56pt month and a 27pt day between them
    // held the first photograph 330pt down the screen: a third of a TV showing
    // nothing. A list page now titles itself at 24 and spends the space on
    // photographs instead, and every size below grew to stay readable at that
    // distance rather than to make up for a heading that is no longer there.
    static let display = Font.system(size: 40, weight: .bold)
    static let title = Font.system(size: 30, weight: .semibold)
    static let body = Font.system(size: 29, weight: .regular)
    static let meta = Font.system(size: 25, weight: .medium)

    /// A list page's own heading: the tab bar already says 照片, so the title
    /// only has to say it once more, quietly, above the first photograph.
    static let listTitle = Font.system(size: 24, weight: .semibold)

    /// The count of what a list holds, beside its title. It rides with the
    /// title's size rather than at a size of its own.
    static let small = Font.system(size: 19, weight: .medium)

    /// A tile's corner badge glyph. The tile got wider with the new column
    /// count, and a badge that stayed at its old size read as a speck on it.
    static let badgeGlyph: CGFloat = 19

    /// The day a run of photographs belongs to, with the month in front of it
    /// when the month is new: `12月6日 周日`, and `6日 周日` after that. Both are
    /// one line now, so there is no 56pt month heading above them. The Mac has
    /// no equivalent because its timeline is grouped by day only.
    static let dayHeader = Font.system(size: 24, weight: .semibold)

    // MARK: - Radius

    static let rWindow: CGFloat = 16
    static let rCard: CGFloat = 12
    static let rTile: CGFloat = 7
    /// The filter panel. Rounder than a card on purpose: the panel is nearly
    /// full height, and a 16pt corner on a 900pt slab reads as a rectangle with
    /// the corners knocked off rather than as a sheet of glass floating over the
    /// photographs. 28 is what a full-height panel needs.
    static let rPanel: CGFloat = 28
    /// A row inside that panel, and the pill it collapses into.
    static let rPill: CGFloat = 16

    // MARK: - Rhythm

    static let gutter: CGFloat = 56
    static let sectionGap: CGFloat = 20
    static let tileGap: CGFloat = 28
    /// Between the top of a list and its title row. The tab bar already keeps
    /// the top of the screen to itself; the old 40 stacked on top of it.
    static let topPadding: CGFloat = 16
    /// Between a day's heading and the photographs under it. The heading
    /// belongs to the tiles below it, not to the day above, so this is small —
    /// but not 12: `.card` grows the focused tile's plate about 20pt past the
    /// tile, and at 12 the plate sat on the date above it and cut its
    /// descenders. 20 is the smallest gap that clears it.
    static let dayGap: CGFloat = 20
    /// One grid cell. Square, so rows stay even and a day's height is
    /// predictable before any thumbnail has arrived. It is a fallback rather than
    /// a size now: the photograph grid (`PhotoGrid`) and the walls of albums,
    /// people and categories (`CoverWall`) both derive their cell from the content
    /// width and 设置 → 每行照片数, and this is what they draw before the first
    /// measurement arrives.
    static let tile: CGFloat = 190

    // MARK: - Motion

    static let spring = Animation.spring(response: 0.34, dampingFraction: 0.78)

    /// 弹一下. The panel and the pill it collapses into are one object changing
    /// shape, so the arrival overshoots a little and settles: 0.5 damping is a
    /// small bounce at three metres, and 0.42 response keeps it from feeling
    /// sluggish behind the press. `spring` stays the quiet one used everywhere
    /// else — a grid of photographs that bounced would be a fairground.
    static let bouncy = Animation.spring(response: 0.42, dampingFraction: 0.55)
}

extension View {
    /// The one place this app asks for a glass surface, matching
    /// `Theme.kinoGlass` on the Mac so the material can be swapped in one edit.
    func kinoGlass(_ radius: CGFloat = TVTheme.rCard, interactive: Bool = false) -> some View {
        self.glassEffect(
            interactive ? .regular.interactive() : .regular,
            in: .rect(cornerRadius: radius)
        )
    }

    func kinoGlassCapsule() -> some View {
        self.glassEffect(.regular, in: .capsule)
    }

    /// The filter rail's sheet.
    ///
    /// Glass over a wall of photographs is a window, and a window is not a place
    /// to read row labels on: with a sunset tile behind it the panel brightened
    /// and the rows lost contrast (1080p screenshot, 视频 filter). A black tint
    /// keeps the blur — the panel still says "there are photographs underneath" —
    /// but pulls it back to a slab that text can sit on. Still the one material:
    /// the tint is the same glass answering the same question, darker.
    func kinoGlassPanel(_ radius: CGFloat) -> some View {
        kinoGlassPanel(.rect(cornerRadius: radius))
    }

    /// The same sheet in a shape that is not a plain rounded rectangle: the rail
    /// is flush against the screen's left edge, so only its trailing corners are
    /// round (`FilterRail.shape`).
    func kinoGlassPanel<S: InsettableShape>(_ shape: S) -> some View {
        self.glassEffect(.regular.tint(.black.opacity(0.42)), in: shape)
    }
}

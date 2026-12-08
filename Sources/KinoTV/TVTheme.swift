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
    static let display = Font.system(size: 40, weight: .bold)
    static let title = Font.system(size: 30, weight: .semibold)
    static let body = Font.system(size: 23, weight: .regular)
    static let meta = Font.system(size: 18, weight: .medium)

    /// The timeline's two headers. The Mac has no equivalent because its
    /// timeline is grouped by day only; on a ten-foot screen a month needs to
    /// read before any photograph does.
    static let monthHeader = Font.system(size: 56, weight: .bold)
    static let dayHeader = Font.system(size: 27, weight: .semibold)

    // MARK: - Radius

    static let rWindow: CGFloat = 16
    static let rCard: CGFloat = 12
    static let rTile: CGFloat = 7

    // MARK: - Rhythm

    static let gutter: CGFloat = 56
    static let sectionGap: CGFloat = 40
    static let tileGap: CGFloat = 28
    /// One grid cell. Square, so rows stay even and a day's height is
    /// predictable before any thumbnail has arrived.
    static let tile: CGFloat = 190

    // MARK: - Motion

    static let spring = Animation.spring(response: 0.34, dampingFraction: 0.78)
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
}

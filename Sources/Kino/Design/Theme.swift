import SwiftUI

/// Design tokens. Every number here is meant to be argued about in one place.
enum Theme {

    // MARK: - Type
    //
    // macOS scales its own text; these are the sizes that read correctly on a
    // desktop display at a normal viewing distance, not a ten-foot TV.

    static let display = Font.system(size: 30, weight: .bold, design: .default)
    static let title = Font.system(size: 19, weight: .semibold)
    static let section = Font.system(size: 15, weight: .semibold)
    static let body = Font.system(size: 13, weight: .regular)
    static let meta = Font.system(size: 11.5, weight: .medium)
    static let micro = Font.system(size: 10.5, weight: .medium)

    // MARK: - Radius
    //
    // Concentric: a child radius is the parent radius minus its inset, so
    // nested corners stay parallel instead of drifting apart.

    static let rWindow: CGFloat = 16
    static let rCard: CGFloat = 12
    static let rTile: CGFloat = 7
    static let rTileInner: CGFloat = 3

    // MARK: - Rhythm

    static let gutter: CGFloat = 22
    static let sectionGap: CGFloat = 30
    static let tileGap: CGFloat = 5
    static let sidebarWidth: CGFloat = 214

    // MARK: - Motion

    static let spring = Animation.spring(response: 0.34, dampingFraction: 0.78)

    // MARK: - Colour

    static let label1 = Color.primary
    static let label2 = Color.secondary
    static let label3 = Color(nsColor: .tertiaryLabelColor)
}

extension View {
    /// The one place a glass surface is asked for, so the material can be
    /// swapped in one edit.
    func kinoGlass(_ radius: CGFloat = Theme.rCard, interactive: Bool = false) -> some View {
        self.glassEffect(
            interactive ? .regular.interactive() : .regular,
            in: .rect(cornerRadius: radius)
        )
    }

    /// Capsule-shaped glass, for chrome that has no corners to be concentric
    /// with (counters, pills).
    func kinoGlassCapsule() -> some View {
        self.glassEffect(.regular, in: .capsule)
    }
}

/// A section heading, matching the weight Apple uses above a content row.
struct SectionHeader: View {
    let title: String
    var detail: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(Theme.section)
            if let detail {
                Text(detail).font(Theme.meta).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.gutter)
    }
}

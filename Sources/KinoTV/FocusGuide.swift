import SwiftUI
import UIKit

// The focus topology of a photograph grid, stated to the focus engine instead of
// left to geometry.
//
// tvOS picks a directional target by geometry: it looks for a focusable thing in
// the column the person pressed toward. A grid of photographs breaks that rule
// whenever a row is shorter than the row above it, which is every day whose
// count is not a multiple of 每行照片数 — the short row has no cell in that
// column, so the press is either dropped or sent to the row after it, and if the
// wanted cell has not been created yet the engine scrolls the page looking for
// one. The navigation bar above the first row is only ever "the nearest thing up
// there", so that landing depends on which column was left.
//
// `.focusSection()` is the SwiftUI answer to exactly this and it does not work
// here: measured on tvOS 26/27 with a six-wide row above a one-cell row, a down
// press from the second column did not move at all — with the rows marked as
// sections, with the day marked as a section, and with both. `UIFocusGuide` is
// honored in the same place, so the grid says the topology itself: every cell is
// hosted in its own `UIView`, and each gap between rows carries a guide whose
// preferred environment is the cell that press should land on. The cells stay
// SwiftUI buttons; only the hosting is UIKit, which is what a guide needs to be
// able to name a single photograph.

/// The views a guide can point at, named by the position of the photograph they
/// draw, and how many cells each grid on screen holds, so a press that leaves one
/// grid knows where the next one starts.
@MainActor
@Observable
final class FocusAnchors {
    /// The one registry the window uses. Photographs are drawn by many grids at
    /// once and the guides of one grid name cells of another (the day below),
    /// so the name space is the window's, not a grid's.
    static let shared = FocusAnchors()

    /// Everything the registry holds lives behind this, outside observation.
    /// A view update that reads an observed property subscribes to it, and the
    /// guides read this registry while the cells are still registering
    /// themselves, which is a redraw loop: measured on the simulator as a main
    /// thread that never came back (XCTest: "main thread busy for 30.0s").
    @ObservationIgnored private let registry = Registry()
    /// The one observed value: bumped when a grid says how many cells it has. A
    /// day that finishes loading is the event that lets the grid above it aim at
    /// it, and that grid has no other reason to redraw.
    private(set) var revision = 0

    /// The anchor of the tab the person is on. A screen whose own top edge has no
    /// focusable control — a wall of albums, a person, a category, the settings
    /// list — lands here when someone presses up out of its first row. Without a
    /// name for it the engine picks whatever tab sits over the column that was
    /// left, which is how "up" from the 人物 wall used to select 相册.
    var currentTab: String?

    private final class Registry {
        var views: [String: WeakAnchor] = [:]
        /// How many cells each grid holds, by the grid's name and where it
        /// starts in that name. A dated list is one name over one grid per day,
        /// so where a grid starts is what tells two of them apart.
        var spans: [String: [Int: Int]] = [:]
    }

    private final class WeakAnchor {
        weak var view: UIView?
        init(_ view: UIView) { self.view = view }
    }

    /// Weak on purpose: a cell that scrolls away takes its hosted view with it,
    /// and a registry that held them would keep every photograph ever drawn
    /// alive. A dead entry reads as "not on screen", which is what a guide that
    /// points at it needs to hear.
    func store(_ key: String, _ view: UIView) {
        registry.views[key] = WeakAnchor(view)
    }

    func view(for key: String?) -> UIView? {
        guard let key else { return nil }
        return registry.views[key]?.view
    }

    func record(_ group: String, start: Int, count: Int) {
        guard registry.spans[group]?[start] != count else { return }
        registry.spans[group, default: [:]][start] = count
        revision += 1
    }

    /// How many cells the grid that starts here holds. A press that leaves one
    /// grid needs the length of the row it lands on, because a day with fewer
    /// photographs than a row has cells is exactly the case the engine gets
    /// wrong: the answer is its last cell, not the column that was left.
    func count(of group: String, startingAt start: Int = 0) -> Int? {
        registry.spans[group]?[start]
    }
}

/// One cell, hosted so a focus guide can name it.
///
/// A guide's `preferredFocusEnvironments` takes views, and a SwiftUI button has
/// none. Hosting one cell per view gives the guide a name for "the photograph at
/// this position"; the highlight, the press and the card effect all still come
/// from the SwiftUI button inside.
struct FocusAnchor<Content: View>: UIViewRepresentable {
    let key: String
    /// The cell's size. Nil asks the content: a control whose width is its text
    /// is measured by the hosting controller instead of being forced into a
    /// rectangle that would clip it.
    let size: CGSize?
    let anchors: FocusAnchors
    let content: Content

    final class Coordinator {
        var host: UIHostingController<Content>?
    }

    init(key: String, size: CGSize?, anchors: FocusAnchors,
         @ViewBuilder content: () -> Content) {
        self.key = key
        self.size = size
        self.anchors = anchors
        self.content = content()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = .clear
        // The card effect draws its halo outside the tile, so the hosted view
        // must not clip: a clipped 251pt cell cuts the 291pt halo that shows the
        // person where the highlight is.
        host.view.clipsToBounds = false
        context.coordinator.host = host
        anchors.store(key, host.view)
        return host.view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        // A delete or a reload puts a different photograph at the same position,
        // and the guide has to keep naming the view that is really there.
        context.coordinator.host?.rootView = content
        if let host = context.coordinator.host {
            anchors.store(key, host.view)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView,
                      context: Context) -> CGSize? {
        if let size { return size }
        guard let host = context.coordinator.host else { return nil }
        return host.sizeThatFits(in: CGSize(width: proposal.width ?? .infinity,
                                            height: proposal.height ?? .infinity))
    }
}

/// The invisible band between two rows, or beside the navigation bar, that says
/// where a press out of that row goes.
///
/// A guide is only honored inside the bounds of the view that owns it, so the
/// band is a real `height` tall and the grid lets it take the place of a gap it
/// already draws — the rhythm of the grid does not change.
/// The band above the first focusable control of a screen.
///
/// Without it, "up" from that control is answered by geometry: on a tab root the
/// nearest thing up there is whichever tab sits over the column that was left, so
/// pressing up out of the 人物 wall selected 相册. This names the control the press
/// belongs to instead.
extension View {
    func focusTopBand(_ target: String?, enabled: Bool) -> some View {
        overlay(alignment: .top) {
            if enabled, let target {
                FocusGuideStrip(anchors: .shared, target: target,
                                height: FocusGuideStrip.edgeBand)
                    .offset(y: -FocusGuideStrip.edgeBand)
            }
        }
    }
}

struct FocusGuideStrip: UIViewRepresentable {
    let anchors: FocusAnchors
    /// The position whose cell this press should land on. Nil leaves the band
    /// out of the engine entirely, which is what a row that has no neighbour
    /// needs: no guide is not the same thing as a guide that leads nowhere.
    let target: String?
    /// How wide the band must be to catch a press from any column. Zero asks the
    /// layout for it, which is only right when the band spans a full-width row:
    /// a band over a row that holds one card was 251pt wide, so a press from a
    /// tab that sat to the right of that card never met it — measured on 分类.
    var width: CGFloat = 0
    let height: CGFloat

    /// The height a band wants at a screen's or a row's edge: tall enough to be
    /// a target for a press, small enough to live in the gap already there.
    static let edgeBand: CGFloat = 12

    final class Coordinator {
        var guide: UIFocusGuide?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = .clear
        let guide = UIFocusGuide()
        guide.isEnabled = false
        host.addLayoutGuide(guide)
        // Aim it here as well as in `updateUIView`: a screen that appears and is
        // not redrawn afterwards never gets an update pass, and a band left
        // disabled is a press that goes back to geometry. Measured: the 分类 tab
        // on launch swallowed a down press with every band created but never
        // aimed.
        apply(to: guide, in: host)
        NSLayoutConstraint.activate([
            guide.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            guide.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            guide.topAnchor.constraint(equalTo: host.topAnchor),
            guide.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        context.coordinator.guide = guide
        return host
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard let guide = context.coordinator.guide else { return }
        apply(to: guide, in: uiView)
    }

    private func apply(to guide: UIFocusGuide, in host: UIView) {
        let environment = anchors.view(for: target)
        guide.preferredFocusEnvironments = [environment].compactMap { $0 }
        guide.isEnabled = environment != nil
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView,
                      context: Context) -> CGSize? {
        CGSize(width: width > 0 ? width : (proposal.width ?? TVTheme.tile), height: height)
    }
}

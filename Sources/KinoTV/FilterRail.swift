import SwiftUI

/// 范围: the whole library, or the photographs someone collected.
///
/// Only the photos tab offers this. On a pushed list 收藏 would mean "leave this
/// album and show something else", which is what Menu already does.
enum PhotoScope: String, CaseIterable, Identifiable {
    case all, favorites

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .favorites: return "收藏"
        }
    }
}

extension PhotoTypeFilter {
    /// The `file_type` value `search/results` filters on. Nil for 全部, which is
    /// not a filter but the absence of one.
    var fileTypeToken: String? {
        switch self {
        case .all: return nil
        case .photo: return "photo"
        case .video: return "video"
        case .live: return "live_photo"
        case .raw: return "raw"
        }
    }

    /// The types a list actually holds, 全部 first. A row that could only come
    /// back empty is a dead end, so it is not drawn.
    static func present(in photos: [Photo]) -> [PhotoTypeFilter] {
        allCases.filter { type in
            type == .all || photos.contains(where: type.matches)
        }
    }
}

/// The rail: two groups of rows and nothing else. It knows no endpoint, holds no
/// list and fetches nothing — the list behind it owns what a type means, which is
/// why the same rail serves the timeline (where 视频 has to go and ask the server)
/// and an album (where the photographs are already in hand).
struct FilterRail: View {

    /// How the person asked the rail to go away. The owner decides where the
    /// highlight lands, because only it knows what is behind the rail.
    enum Dismissal {
        /// Menu. The rail came from the funnel, so the funnel gets it back.
        case menu
        /// Right. Moving right is moving into the list, so the first tile gets it.
        case right
    }

    /// Nil on a pushed list: there is no 范围 group there.
    let scope: PhotoScope?
    @Binding var chosenScope: PhotoScope
    @Binding var chosenType: PhotoTypeFilter
    /// 全部 first, then the types the list holds.
    let types: [PhotoTypeFilter]
    let onDismiss: (Dismissal) -> Void

    /// Wide enough for 「全部」 at 29pt with room for the focus platter, and
    /// narrower than a third of the grid: it is an overlay, not a sidebar, so
    /// the photographs still show beside it and the grid never reflows.
    static let width: CGFloat = 380

    /// The funnel that opens it. `line.3.horizontal.decrease` is the system's own
    /// filter glyph; SF Symbols has no literal funnel, and a hand-drawn one would
    /// be the only shape in the app that came from nowhere.
    static let symbol = "line.3.horizontal.decrease"

    /// Whether a rail for this list has anything to say. 全部 on its own is not
    /// a filter, so a list of one type gets no funnel and no shortcut.
    static func offers(types: [PhotoTypeFilter], scope: PhotoScope?) -> Bool {
        scope != nil || types.count > 1
    }

    private enum Row: Hashable {
        case scope(PhotoScope)
        case type(PhotoTypeFilter)
    }

    @FocusState private var focus: Row?

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            if scope != nil {
                group("范围") {
                    ForEach(PhotoScope.allCases) { option in
                        row(option.title, key: .scope(option),
                            selected: option == chosenScope) {
                            chosenScope = option
                        }
                    }
                }
            }
            group("类型") {
                ForEach(types) { type in
                    row(type.title, key: .type(type), selected: type == chosenType) {
                        chosenType = type
                    }
                }
            }
            Spacer(minLength: 0)
        }
        // The commands belong inside the section, not outside it: a focus
        // section is where an unhandled direction press stops, so a handler
        // wrapped around the section never sees the right press that is supposed
        // to close the rail.
        .onMoveCommand { direction in
            // Right is the way back into the list. There is nothing to the right
            // to move onto — the content is disabled while the rail is up — so a
            // right press here is a dismissal, not a move.
            if direction == .right { onDismiss(.right) }
        }
        .onExitCommand { onDismiss(.menu) }
        .padding(22)
        .frame(width: Self.width, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .kinoGlass(TVTheme.rWindow)
        // One section, so up and down walk the rows and left and right have
        // nowhere to wander: the list behind is disabled while the rail is up,
        // and the rail is the left edge of the screen.
        .focusSection()
        .onAppear(perform: focusSelected)
    }

    private func group<Rows: View>(_ title: String,
                                   @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(TVTheme.small)
                .foregroundStyle(.tertiary)
                .padding(.leading, 16)
            VStack(spacing: 6) { rows() }
        }
    }

    /// One row: checkmark, name, and the emphasis mark of whatever the rail is
    /// set to. The check is always laid out and only drawn when chosen, so
    /// picking a type does not resize the column under the remote.
    ///
    /// A focusable row rather than a `Button`. Every `Button` on this TV brings
    /// the system's platter with it, and the platter is drawn outside the label:
    /// in a 380pt rail it spilled over the glass edge and, on the top row, sat on
    /// the 范围 heading. So the row carries its own highlight — the same wash of
    /// white the platter would have been, grown a little — and stays inside the
    /// panel it belongs to.
    private func row(_ title: String, key: Row, selected: Bool,
                     action: @escaping () -> Void) -> some View {
        let focused = focus == key
        return HStack(spacing: 12) {
            Image(systemName: "checkmark")
                .font(.system(size: 19, weight: .semibold))
                .opacity(selected ? 1 : 0)
                .frame(width: 24)
            Text(title)
                .font(TVTheme.body.weight(selected ? .semibold : .regular))
            Spacer(minLength: 0)
        }
        // The highlight inverts the row the way the system's platter inverts a
        // label: near-white fill, dark text. A grey-on-grey wash two rows apart
        // measured 95 against 44 out of 255 — a difference you can see in a
        // screenshot and cannot see from a sofa.
        .foregroundStyle(focused ? Color.black
                                 : (selected ? Color.primary : Color.secondary))
        .padding(.horizontal, 16)
        .frame(height: 58)
        .background(
            RoundedRectangle(cornerRadius: TVTheme.rCard)
                .fill(.white.opacity(focused ? 0.92 : (selected ? 0.12 : 0.06)))
        )
        .contentShape(.rect)
        .focusable()
        .focused($focus, equals: key)
        .onTapGesture(perform: action)
        // What is *set* is a different thing from what is focused, so it is said
        // differently: the row the rail is on sits a little proud and carries the
        // check, and the row under the highlight grows a little more.
        .scaleEffect(focused ? 1.04 : (selected ? 1.02 : 1), anchor: .leading)
        .animation(TVTheme.spring, value: focused)
        .animation(TVTheme.spring, value: selected)
    }

    /// The row the rail opens on: the narrowing the person is actually looking
    /// at. With no type chosen that is 范围, which is the only group on the
    /// timeline that is usually worth changing.
    private func focusSelected() {
        let row: Row = (scope != nil && chosenType == .all)
            ? .scope(chosenScope)
            : .type(chosenType)
        DispatchQueue.main.async { focus = row }
    }
}

/// A list with the rail laid over it.
///
/// The list keeps its frame and its scroll position: the rail is a glass panel
/// over the left of the screen, not a column that pushes the grid aside. A grid
/// that reflowed would re-measure every tile and jump the scroll, and the day the
/// person was reading would move under them.
struct FilterRailLayer<Content: View>: View {
    @Binding var open: Bool
    /// Nil on a pushed list, which gets the 类型 group only.
    let scope: PhotoScope?
    @Binding var chosenScope: PhotoScope
    @Binding var chosenType: PhotoTypeFilter
    let types: [PhotoTypeFilter]
    /// Where the highlight goes on a right press, the way back into the list.
    /// Nil when the list behind the rail has nothing to put it on: a request
    /// nobody can consume would leave the screen with no highlight at all.
    let gridTarget: FocusRelay.Target?
    @ViewBuilder let content: () -> Content

    @Environment(FocusRelay.self) private var relay

    private var offers: Bool { FilterRail.offers(types: types, scope: scope) }

    var body: some View {
        ZStack(alignment: .leading) {
            content()
                // Nothing behind the rail may answer a press or take the
                // highlight: with the content disabled there is no focus to the
                // right of the rail, which is what makes a right press a
                // dismissal rather than a move into the grid.
                .disabled(open)

            if open {
                // A wash over the list, not over the tab bar: the rail is glass,
                // and glass over a wall of photographs is a window rather than a
                // panel — the row labels stopped being readable against a bright
                // tile. It also says the rail is holding the remote.
                Color.black.opacity(0.45)
                    .transition(.opacity)

                FilterRail(scope: scope, chosenScope: $chosenScope, chosenType: $chosenType,
                           types: types, onDismiss: dismiss)
                    .padding(.leading, 20)
                    .padding(.vertical, 20)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .animation(TVTheme.spring, value: open)
        // Play/Pause is the shortcut with no visible control of its own: the
        // funnel says the rail exists, and this is the same rail without a walk
        // back up to the header.
        .onPlayPauseCommand {
            guard offers else { return }
            if open {
                dismiss(.menu)
            } else {
                open = true
            }
        }
    }

    /// Closes the rail one turn after the press.
    ///
    /// Both halves of that matter. The press has to arrive while `open` is still
    /// true, because the screens around this one answer Menu as well and would
    /// otherwise leave the list as well as the rail. And the focus request has to
    /// arrive after the tab bar, which clears any pending request on every
    /// direction press — the right press that got here is one of those.
    private func dismiss(_ how: FilterRail.Dismissal) {
        // There is no focusable funnel in the header any more: both exits hand
        // the highlight back to the first photograph, and `gridTarget` is that
        // photograph — nil only when the list came back with none.
        DispatchQueue.main.async {
            open = false
            relay.focus(gridTarget)
        }
    }
}

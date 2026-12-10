import SwiftUI

/// How far the content area sits from the screen's left edge — the tvOS
/// safe-area inset, measured rather than assumed (a hard-coded 90 would be
/// wrong on the next device type).
private struct RailEdgeKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// The rail, and the tab it collapses into, are drawn *outside* the safe
    /// area: a side panel that floats a thumb's width off the border is a card,
    /// not a rail. The panel is shifted left by exactly this much.
    var railEdge: CGFloat {
        get { self[RailEdgeKey.self] }
        set { self[RailEdgeKey.self] = newValue }
    }
}

private struct RailEdgePreference: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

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

    /// The glyph in front of the row. A rail of bare labels read as a table of
    /// contents; every side panel the person already uses on this TV puts a
    /// symbol beside the name, and the symbol is what the eye lands on first at
    /// three metres.
    var symbol: String {
        switch self {
        case .all: return "photo.on.rectangle.angled"
        case .favorites: return "heart"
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

    /// The glyph in front of the row, matching what the tile badges and the tab
    /// bar already use for the same idea.
    var symbol: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .photo: return "photo"
        case .video: return "video"
        case .live: return "livephoto"
        case .raw: return "camera.aperture"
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
///
/// The shape is the one every TV side panel uses: a full-height sheet of glass
/// a thumb's width from the screen edge, rows of symbol + name, and the row the
/// person is on inverted to near-white. It is not a sidebar — the grid keeps its
/// frame and does not reflow — but it has to *read* as one, so it sits close to
/// the edge and reaches the top and bottom of the content, not a 380pt card
/// floating a finger away from the border. It is 420 wide and the rows are 66
/// tall: the panel is read at three metres, not in a dock.
struct FilterRail: View {

    /// How the person asked the rail to go away. The owner decides where the
    /// highlight lands, because only it knows what is behind the rail.
    enum Dismissal {
        /// Menu. The rail came from the pill, so the pill gets it back.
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

    /// Wide enough for 「全部」 at 29pt with a symbol in front and room for the
    /// paper-white row to breathe, and still narrower than a third of the grid:
    /// it is an overlay, so the photographs show beside it and the grid never
    /// reflows.
    static let width: CGFloat = 420

    /// The one shape of the panel and of the tab it collapses into: flat against
    /// the screen's left edge, rounded on the side that faces the photographs.
    static let shape = UnevenRoundedRectangle(
        topLeadingRadius: 0, bottomLeadingRadius: 0,
        bottomTrailingRadius: 26, topTrailingRadius: 26)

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
                // 范围 is two choices, not a list, so it is two chips: two
                // full-width white rows stacked read as "two things are
                // selected" — and at the default they are both 全部, which is
                // the same word twice in the same colour. A chip row leaves the
                // one full-width white row for 类型, which is the row the eye is
                // actually looking for.
                group("范围") {
                    HStack(spacing: 10) {
                        ForEach(PhotoScope.allCases) { option in
                            chip(option.title, symbol: option.symbol, key: .scope(option),
                                 selected: option == chosenScope) {
                                chosenScope = option
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            group("类型") {
                ForEach(types) { type in
                    row(type.title, symbol: type.symbol, key: .type(type),
                        selected: type == chosenType) {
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
        .padding(.horizontal, 20)
        .padding(.vertical, 20)
        .frame(width: Self.width, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        // A sheet hanging off the left edge of the screen: the leading side is
        // the border itself, so only the trailing corners are rounded. This is
        // the shape the reference screenshot has — the panel is not a card that
        // happens to sit on the left, it is the left edge.
        .kinoGlassPanel(Self.shape)
        // A hairline of light on the glass. Without it the panel's edge on a
        // bright photograph is a rectangle of slightly different brightness and
        // the shape stops being legible; one stroke is what makes it a sheet.
        .overlay(
            Self.shape.strokeBorder(.white.opacity(0.16), lineWidth: 1)
        )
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
                .padding(.leading, 18)
            VStack(spacing: 6) { rows() }
        }
    }

    /// One row: symbol, name, and the emphasis mark of whatever choice it stands
    /// for.
    ///
    /// A focusable row rather than a `Button`. Every `Button` on this TV brings
    /// the system's platter with it, and the platter is drawn outside the label:
    /// it spilled over the glass edge and, on the top row, sat on the 范围
    /// heading. So the row carries its own highlight instead — the same paper
    /// white a selected row in any side panel has — and stays inside the panel.
    ///
    /// The chosen row and the row under the highlight look nearly the same on
    /// purpose: choosing in this rail is immediate (no confirm), so the row the
    /// person is on *is* the row in effect. What separates them is motion and a
    /// stroke — the highlight is a touch wider and ringed — not a second colour.
    private func row(_ title: String, symbol: String, key: Row, selected: Bool,
                     action: @escaping () -> Void) -> some View {
        let focused = focus == key
        let lit = focused || selected
        return HStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .frame(width: 30)
                .opacity(lit ? 1 : 0.72)
            Text(title)
                .font(TVTheme.body.weight(selected ? .semibold : .regular))
            Spacer(minLength: 0)
        }
        // Paper white under dark text, the way a selected row inverts: a
        // grey-on-grey wash two rows apart measured 95 against 44 out of 255 —
        // a difference you can see in a screenshot and cannot see from a sofa.
        .foregroundStyle(lit ? Color.black : Color.white.opacity(0.92))
        .padding(.horizontal, 18)
        .frame(height: 66)
        .background(
            RoundedRectangle(cornerRadius: TVTheme.rPill)
                .fill(.white.opacity(lit ? 0.94 : 0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: TVTheme.rPill)
                .strokeBorder(.white.opacity(focused ? 0.85 : 0), lineWidth: 2)
        )
        // The chosen row and the row under the highlight are both paper white
        // (choosing is immediate, so they are usually the same row). When they
        // are not, the glow outside the row is what says which one the remote is
        // on: a white ring on a white fill is no ring at all.
        .shadow(color: .white.opacity(focused ? 0.3 : 0), radius: focused ? 16 : 0)
        .contentShape(.rect)
        .focusable()
        .focused($focus, equals: key)
        .onTapGesture(perform: action)
        .scaleEffect(focused ? 1.03 : 1, anchor: .leading)
        .animation(TVTheme.spring, value: focused)
        .animation(TVTheme.spring, value: selected)
    }

    /// One chip of 范围: symbol + name in a capsule, the chosen one inverted.
    /// Same two states as a row, just shorter — it sits in a row of its own and
    /// does not have to carry the panel's full width.
    private func chip(_ title: String, symbol: String, key: Row, selected: Bool,
                      action: @escaping () -> Void) -> some View {
        let focused = focus == key
        let lit = focused || selected
        return HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
            Text(title)
                .font(TVTheme.meta.weight(selected ? .semibold : .medium))
        }
        .foregroundStyle(lit ? Color.black : Color.white.opacity(0.92))
        .padding(.horizontal, 18)
        .frame(height: 54)
        .background(Capsule().fill(.white.opacity(lit ? 0.94 : 0.05)))
        .overlay(Capsule().strokeBorder(.white.opacity(focused ? 0.85 : 0), lineWidth: 2))
        .shadow(color: .white.opacity(focused ? 0.3 : 0), radius: focused ? 16 : 0)
        .contentShape(.capsule)
        .focusable()
        .focused($focus, equals: key)
        .onTapGesture(perform: action)
        .scaleEffect(focused ? 1.04 : 1)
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

/// The rail collapsed into the tab that hangs off the screen's left edge.
///
/// Every TV app with a side panel collapses it to something like this: the panel
/// becomes a tab against the border carrying the name of what it narrows, and the
/// tab is what says the panel exists. It is **not** a control. A title that takes
/// the highlight is a title the remote has to walk past every time the person
/// wants the photographs below it — down from the tab bar has to land in the
/// grid, first press. The filter is opened with the play/pause key, which is the
/// same shortcut the hint line used to spell out.
///
/// The tab also says what the list is narrowed to (「· 视频」) and how much is
/// left, because a list that is quietly filtered and a list that is not are
/// otherwise identical at three metres. It bounces when the rail closes onto it:
/// the shape the person just watched slide away has to arrive somewhere.
struct FilterPill: View {
    let title: String
    /// The count, in the same words the header used: 「1522 天」/「410 张」.
    let count: String
    let scope: PhotoScope
    let type: PhotoTypeFilter
    /// Whether the rail is up. Read only for the bounce.
    let open: Bool
    /// True on the timeline, where the tab hangs off the screen's left edge;
    /// false on a pushed list, where 返回 sits in front of it and it is an
    /// ordinary capsule in the header.
    var flush = false

    /// How far the content sits from the screen edge. The tab is drawn outside
    /// it so it can reach the border itself.
    @Environment(\.railEdge) private var railEdge
    /// Bumped when the tab should bounce. A number rather than a Bool because the
    /// bounce has to fire on every change, including two in a row.
    @State private var pop = 0

    /// What the list is narrowed to, or nil when it is not narrowed at all.
    private var narrowing: String? {
        if type != .all { return type.title }
        if scope != .all { return scope.title }
        return nil
    }

    private var narrowingID: String { "\(scope.rawValue)|\(type.rawValue)" }

    var body: some View {
        Group {
            if flush {
                plate(FilterRail.shape)
            } else {
                plate(Capsule())
            }
        }
        // 弹一下: out fast, back on a bouncy spring. One animated scale from 1 to
        // 1 has nothing to animate, so the bump is two keyframes.
        .keyframeAnimator(initialValue: CGFloat(1), trigger: pop) { content, scale in
            content.scaleEffect(scale, anchor: .leading)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(1.12, duration: 0.11)
                SpringKeyframe(1, duration: 0.5, spring: .bouncy)
            }
        }
        // Only the flush one sits outside the safe area; the inline one is
        // already where the header row put it.
        .offset(x: flush ? -railEdge : 0)
        .accessibilityLabel(Text(narrowing.map { "\(title)，\($0)" } ?? title))
        .onChange(of: open) { _, isOpen in
            if !isOpen { pop += 1 }
        }
        .onChange(of: narrowingID) { _, _ in pop += 1 }
    }

    /// The label on its glass, in whatever shape the corner of the screen asks
    /// for: the tab shape at the edge, a capsule in the middle of a header.
    private func plate<S: InsettableShape>(_ shape: S) -> some View {
        HStack(spacing: 12) {
            Image(systemName: FilterRail.symbol)
                .font(.system(size: 19, weight: .semibold))
            Text(title)
                .font(TVTheme.listTitle)
            if let narrowing {
                Text("·")
                    .font(TVTheme.small)
                    .opacity(0.45)
                Text(narrowing)
                    .font(TVTheme.small)
                    .opacity(0.72)
            }
            Text(count)
                .font(TVTheme.small)
                .opacity(0.55)
        }
        .foregroundStyle(.white.opacity(0.95))
        .lineLimit(1)
        .fixedSize()
        // 26, not 20: at the edge the leading padding is the only thing between
        // the label and the border it hangs off, and at 20 the glyph touched it.
        .padding(.leading, flush ? 26 : 20)
        .padding(.trailing, flush ? 24 : 20)
        .frame(height: 54)
        .glassEffect(.regular.tint(.black.opacity(0.4)), in: shape)
        .overlay(
            shape.strokeBorder(.white.opacity(0.16), lineWidth: 1)
        )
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
    /// The safe-area inset the list sits on. The rail is drawn outside it.
    @State private var edge: CGFloat = 0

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
                    .padding(.vertical, 8)
                    // The sheet's leading side *is* the screen edge: the panel is
                    // pushed left by exactly the safe-area inset the list sits on.
                    .offset(x: -edge)
                    // Slides in from the left edge it lives on and overshoots a
                    // little on the way (see `TVTheme.bouncy`): the panel is the
                    // pill, opened out, so it arrives the way the pill leaves.
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .animation(TVTheme.bouncy, value: open)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: RailEdgePreference.self,
                                       value: proxy.frame(in: .global).minX)
            }
        )
        .onPreferenceChange(RailEdgePreference.self) { edge = $0 }
        .environment(\.railEdge, edge)
        // Play/Pause is the shortcut with no visible control of its own: the
        // pill says the rail exists, and this is the same rail without lifting a
        // hand to the top of the list.
        .onPlayPauseCommand {
            guard offers else { return }
            if open {
                dismiss(.menu)
            } else {
                open = true
            }
        }
        .onAppear {
            #if DEBUG
            // Verification aid, simulator build only, like `KINO_TAB`: the
            // remote cannot press Play/Pause from a script that only sends
            // direction keys, and the rail has to be photographed open.
            if ProcessInfo.processInfo.environment["KINO_RAIL"] == "1" {
                open = true
            }
            #endif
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
        DispatchQueue.main.async {
            open = false
            switch how {
            // Right is "into the list" and Menu is "put it away": both land the
            // highlight on the first photograph. The tab is not a control, so it
            // is not a landing spot — landing on a title would leave the person
            // one press away from the pictures with nothing to press.
            case .right, .menu:
                relay.focus(gridTarget)
            }
        }
    }
}

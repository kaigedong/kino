import SwiftUI

/// One square photograph in a grid, drawn the same way everywhere so a
/// photograph looks the same whether it was found in the timeline, an album or
/// a category.
struct PhotoTile: View {
    let photo: Photo
    let client: FnOSClient
    var size: CGFloat = TVTheme.tile

    var body: some View {
        RemoteImage(path: photo.thumbPath(.s, client), client: client)
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: TVTheme.rTile))
            .overlay(alignment: .topTrailing) {
                if photo.isLivePhoto {
                    ZStack {
                        Circle().fill(.black.opacity(0.55))
                        Image(systemName: "livephoto")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 26, height: 26)
                    .padding(9)
                } else if photo.isVideo {
                    ZStack {
                        Circle().fill(.black.opacity(0.55))
                        Image(systemName: "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 26, height: 26)
                    .padding(9)
                }
            }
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
    let onOpen: ([Photo], Int) -> Void

    @Environment(FocusRelay.self) private var relay
    @FocusState private var focus: Int?
    /// The position this grid last put the highlight on. A delete shrinks the
    /// list under the highlight and the view it sat on goes with the
    /// photograph, so the grid has to know where it was to put it back.
    @State private var highlighted: Int?

    private static let columns = [
        GridItem(.adaptive(minimum: TVTheme.tile, maximum: TVTheme.tile), spacing: TVTheme.tileGap)
    ]

    var body: some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: TVTheme.tileGap) {
            ForEach(Array(photos.enumerated()), id: \.element.id) { position, photo in
                Button {
                    onOpen(pageList ?? photos, indexOffset + position)
                } label: {
                    PhotoTile(photo: photo, client: client)
                }
                .buttonStyle(.card)
                .focused($focus, equals: position)
            }
        }
        .onAppear { restoreFocus() }
        .onChange(of: relay.pending) { _, _ in restoreFocus() }
        .onChange(of: focus) { _, now in
            if let now { highlighted = now }
        }
        .onChange(of: photos.count) { before, now in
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

    private func restoreFocus() {
        guard !photos.isEmpty else { return }
        // The range first: on a dated list every day's grid shares the name, and
        // only the day that holds the position may answer. A grid that is the
        // whole list also takes a stale position past its end — the last tile
        // was deleted while it was open — and clamps it, rather than leaving the
        // highlight on nothing.
        var requested = relay.takeCell(group: group,
                                      within: indexOffset ..< indexOffset + photos.count)
        if requested == nil, indexOffset == 0 {
            requested = relay.takeCell(group: group).map { min(max($0, 0), photos.count - 1) }
        }
        guard let requested else { return }
        let clamped = min(max(requested, 0), photos.count - 1)
        // The request usually arrives in the same update that re-enables this
        // grid (the viewer closing, a screen being pushed). Assigning the focus
        // in that pass is dropped by the focus engine; one turn later it lands.
        DispatchQueue.main.async { focus = clamped }
    }
}

/// A card for something that holds photographs: an album, a person, a category.
/// A cover that failed to arrive leaves the name readable rather than an empty
/// hole, so a wall of nine cards is still usable.
struct CoverCard<Footer: View>: View {
    let coverPath: String?
    let client: FnOSClient
    let title: String
    let subtitle: String?
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                Rectangle().fill(.quaternary.opacity(0.25))
                if let coverPath {
                    RemoteImage(path: coverPath, client: client)
                }
                footer()
            }
            .frame(width: TVTheme.tile, height: TVTheme.tile)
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
            .frame(width: TVTheme.tile, alignment: .leading)
        }
        .padding(.bottom, 8)
    }
}

extension CoverCard where Footer == EmptyView {
    init(coverPath: String?, client: FnOSClient, title: String, subtitle: String?) {
        self.init(coverPath: coverPath, client: client, title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// A grid of cover cards, for walls of albums, people and categories.
///
/// The wall builds the button rather than the caller so every card is named in
/// the focus relay: coming back out of a pushed screen has to put the highlight
/// back on the card that opened it, and only a control that knows its own key
/// can accept that request.
struct CoverWall<Item: Identifiable, Card: View>: View {
    let items: [Item]
    /// Prefix of the card's focus key: `album`, `person`, `scene`, `media`. It
    /// has to agree with the route's `originKey` or the card will not be found.
    let keyPrefix: String
    let action: (Item) -> Void
    @ViewBuilder let card: (Item) -> Card

    @Environment(FocusRelay.self) private var relay
    @FocusState private var focus: String?

    private static var columns: [GridItem] {
        [GridItem(.adaptive(minimum: TVTheme.tile, maximum: TVTheme.tile), spacing: TVTheme.tileGap)]
    }

    private func key(_ item: Item) -> String { "\(keyPrefix)\(item.id)" }

    var body: some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: TVTheme.tileGap + 8) {
            ForEach(items) { item in
                Button {
                    action(item)
                } label: {
                    card(item)
                }
                .buttonStyle(.card)
                .focused($focus, equals: key(item))
            }
        }
        .onAppear { restoreFocus() }
        .onChange(of: relay.pending) { _, _ in restoreFocus() }
    }

    private func restoreFocus() {
        guard case let .control(requested) = relay.pending,
              items.contains(where: { key($0) == requested }),
              relay.takeControl(requested) else { return }
        DispatchQueue.main.async { focus = requested }
    }
}

/// A screen title with an optional line under it. Every section starts with one
/// so the person knows which tab they are in without looking back at the bar.
struct SectionHeader: View {
    let title: String
    var subtitle: String?
    var trailing: AnyView?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(title).font(TVTheme.display)
            if let subtitle {
                Text(subtitle).font(TVTheme.meta).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            trailing
        }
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
    /// True for every screen that is a mixed list: the photographs are grouped
    /// by day and can be narrowed to one type. False only where that would be
    /// two controls for one list.
    var dated = true
    /// False for a screen that is already one type (a media type): a 视频 chip
    /// on the 视频 screen is a control that cannot do anything.
    var filterable = true
    /// Nil at a tab root; set on a pushed screen. Menu is handled by the tab bar
    /// that owns the route; this is the on-screen chip and its only job is to
    /// call the same pop.
    var onBack: (() -> Void)?

    @Environment(FocusRelay.self) private var relay

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .center, spacing: 22) {
                    if let onBack {
                        BackChip(action: onBack)
                    }
                    SectionHeader(title: title,
                                  subtitle: subtitle.map { $0.isEmpty ? "" : $0 })
                    Spacer(minLength: 0)
                }
                .padding(.top, 24)

                if photos.isEmpty {
                    if loading {
                        ProgressView().padding(.top, 60)
                    } else {
                        Text(emptyText)
                            .font(TVTheme.body)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 40)
                    }
                } else if dated {
                    DatedPhotoList(photos: photos, client: client, group: group,
                                   filterable: filterable, onOpen: onOpen)
                } else {
                    PhotoGrid(photos: photos, client: client, group: group, onOpen: onOpen)
                }
            }
            .padding(.horizontal, TVTheme.gutter)
            .padding(.bottom, 60)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            // Focus belongs on the first photograph of a screen that was just
            // pushed, not on the tab bar it was pushed from. Asking the grid for
            // cell 0 covers the load that is still in flight: the grid claims
            // the request when it appears.
            relay.focus(.cell(group: group, index: 0))
        }
        .onExitCommand {
            if let onBack { onBack() }
        }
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

/// A row of shortcuts under a section title. Chips are a single line of focus,
/// so pressing down from the tab bar lands on them before the grid.
struct ShortcutRow: View {
    struct Shortcut: Identifiable {
        let id: String
        let title: String
        let symbol: String

        /// The chip's name in the focus relay; the 照片 tab's routes use the
        /// same string as their `originKey`, so coming back from a shortcut puts
        /// the highlight on the chip that was pressed.
        var key: String { "shortcut:\(id)" }
    }

    let shortcuts: [Shortcut]
    let action: (Shortcut) -> Void

    @Environment(FocusRelay.self) private var relay
    @FocusState private var focus: String?

    var body: some View {
        HStack(spacing: 16) {
            ForEach(shortcuts) { shortcut in
                Button {
                    action(shortcut)
                } label: {
                    Label(shortcut.title, systemImage: shortcut.symbol)
                        .font(TVTheme.meta)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 132, minHeight: 52)
                }
                .buttonStyle(.card)
                .focused($focus, equals: shortcut.key)
            }
            Spacer(minLength: 0)
        }
        .onAppear { restoreFocus() }
        .onChange(of: relay.pending) { _, _ in restoreFocus() }
    }

    private func restoreFocus() {
        guard case let .control(requested) = relay.pending,
              shortcuts.contains(where: { $0.key == requested }),
              relay.takeControl(requested) else { return }
        DispatchQueue.main.async { focus = requested }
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

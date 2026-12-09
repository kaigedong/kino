import SwiftUI

/// 搜索: one field, one debounced request, the answer as a dated list.
///
/// The box asks both of the server's search endpoints — see
/// `FnOSClient.searchEverything` — because neither is a search box on its own:
/// measured on this server, a keyword through `search/results` matches file
/// names only (「婚礼」 → 0 rows, 「Screenshot」 → 1,428), and `magic-search/do`
/// matches what a photograph is of (「婚礼」 → 638) but refuses queries its
/// model cannot place. The rows are merged, so typing either a file name or a
/// scene finds something.
///
/// Focus is the part this screen has to be careful with. Taking the highlight
/// out of a focused `TextField` on tvOS closes the keyboard, so a search that
/// handed the highlight to the grid as soon as rows arrived would swallow the
/// next character a person typed. While the field has the keyboard the
/// highlight stays there; it moves to the first tile when the answer arrives
/// with nothing being typed — the `KINO_SEARCH` prefill a headless verification
/// run uses, or a retry — and after typing it is one press of down away.
struct SearchScreen: View {
    let client: FnOSClient
    let onOpen: (ViewerRequest) -> Void
    /// Menu with nothing to clear: leave 搜索 for 照片. The tab bar owns the
    /// section, so it is the one that can move it.
    let onExit: () -> Void

    @Environment(FocusRelay.self) private var relay

    @State private var text = ""
    @State private var phase: Phase = .idle
    /// The debounced request. Replaced on every keystroke: a search per
    /// character is a request per character.
    @State private var debounce: Task<Void, Never>?
    /// The query the answer on screen belongs to, so a late answer to an
    /// abandoned query cannot paint over the one now in the field.
    @State private var sent = ""
    @FocusState private var fieldFocused: Bool
    @FocusState private var retryFocused: Bool

    /// The one name every day's grid and the viewer's trip back share.
    private static let group = "search"
    /// Long enough that a person finishing a word is one request, short enough
    /// that the list has already changed when the eye arrives.
    private static let debounceNanos: UInt64 = 400_000_000

    /// What the screen is showing. One value, not four flags: loading, ready,
    /// empty and failed cannot be true together and must not be able to
    /// disagree — that is how a screen ends up saying "loading" forever.
    private enum Phase: Equatable {
        /// Nothing typed yet: the hint.
        case idle
        /// A request is in flight.
        case searching
        /// Rows to group by day.
        case ready([Photo])
        /// Nothing matched: at least one endpoint answered with no rows.
        case empty
        /// No endpoint answered.
        case failed(String)
    }

    private var photos: [Photo] {
        if case let .ready(list) = phase { return list }
        return []
    }

    private var query: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var subtitle: String? {
        photos.isEmpty ? nil : "\(photos.count) 张"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TVTheme.sectionGap) {
                SectionHeader(title: "搜索", subtitle: subtitle)
                    .padding(.top, 28)

                searchField

                switch phase {
                case .idle:
                    // The field's own placeholder already says what this box
                    // is for, so the line under it gives examples instead of
                    // repeating the prompt. Both engines answer: a scene name
                    // (magic-search) and a file name (search/results).
                    Text("试试「婚礼」「猫」，或者文件名的一部分")
                        .font(TVTheme.body)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 40)

                case .searching:
                    HStack(spacing: 14) {
                        ProgressView()
                        Text("正在搜索…")
                            .font(TVTheme.meta)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 40)

                case let .ready(list):
                    // The same list every other screen uses: days with the month
                    // in front of the first one, and a grid per day. Opening a
                    // tile hands the viewer the whole result list, so closing it
                    // puts the highlight back on the tile it was opened from.
                    DatedPhotoList(photos: list, client: client, group: Self.group) {
                        list, index in
                        onOpen(ViewerRequest(photos: list, index: index, label: nil,
                                             origin: Self.group))
                    }

                case .empty:
                    Text("没有找到「\(sent)」")
                        .font(TVTheme.body)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 40)

                case let .failed(message):
                    failure(message)
                }
            }
            .padding(.horizontal, TVTheme.gutter)
            .padding(.bottom, 60)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            #if DEBUG
            // A headless simulator cannot drive the tvOS keyboard, so the query
            // is prefilled and the same debounced path runs. Once, at launch:
            // a hook that refilled the field on every visit to the tab would
            // undo the Menu press below and hide whether it worked. Debug
            // builds only, the same idea as KINO_TAB and KINO_OPEN.
            if !Self.probePrefilled,
               let prefill = ProcessInfo.processInfo.environment["KINO_SEARCH"],
               !prefill.isEmpty, text.isEmpty {
                Self.probePrefilled = true
                text = prefill
                return
            }
            #endif
            // Opened the tab to search: the caret starts in the field rather
            // than on the tab bar. Focusing it does not raise the keyboard —
            // select does that.
            try? await Task.sleep(nanoseconds: 60_000_000)
            if text.isEmpty { fieldFocused = true }
        }
        .onChange(of: text) { _, _ in schedule() }
        .onDisappear { debounce?.cancel() }
        .onExitCommand { leave() }
    }

    private var searchField: some View {
        HStack(spacing: 16) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.secondary)
            TextField("输入关键词搜索", text: $text)
                .font(TVTheme.body)
                .focused($fieldFocused)
        }
        .frame(minHeight: 56)
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("搜索失败")
                .font(TVTheme.title)
            Text(message)
                .font(TVTheme.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 900, alignment: .leading)
            // A focusable way to ask again: without it a failed search is a
            // screen with nothing on it that answers the remote.
            Button {
                // A press here is a deliberate commit, so the answer it asks
                // for is the thing the remote should be steering, not the
                // field the failure left behind.
                Task { await run(query, grabFocus: true) }
            } label: {
                Label("重试", systemImage: "arrow.clockwise")
                    .font(TVTheme.meta)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 132, minHeight: 52)
            }
            .buttonStyle(.card)
            .focused($retryFocused)
            .accessibilityLabel(Text("重新搜索"))
        }
        .padding(.top, 24)
    }

    // MARK: - Searching

    /// 400 ms after the last character, not per character.
    @MainActor
    private func schedule() {
        debounce?.cancel()
        let wanted = query
        guard !wanted.isEmpty else {
            phase = .idle
            sent = ""
            return
        }
        debounce = Task {
            try? await Task.sleep(nanoseconds: Self.debounceNanos)
            guard !Task.isCancelled else { return }
            await run(wanted)
        }
    }

    /// `grabFocus` is for the paths where a press asked for the answer — the
    /// 重试 chip — rather than a keystroke arriving with the keyboard up. The
    /// focus engine re-homes to the field as soon as the failure screen's only
    /// focusable control goes away, so without this the rows would arrive with
    /// the highlight still in the box.
    @MainActor
    private func run(_ wanted: String, grabFocus: Bool = false) async {
        sent = wanted
        phase = .searching
        #if DEBUG
        // Verification aids, first request of the session only. See
        // `probeState` for why the empty answer needs one at all.
        switch Self.probeState() {
        case "fail":
            phase = .failed("搜索暂时不可用（KINO_SEARCH_STATE=fail）")
            focusRetry()
            return
        case "empty":
            phase = .empty
            return
        default:
            break
        }
        #endif
        let outcome = await client.searchEverything(wanted)
        // The person may have typed on while this was in flight.
        guard wanted == query else { return }
        if !outcome.photos.isEmpty {
            phase = .ready(outcome.photos)
            focusResults(grabFocus)
        } else if outcome.failures.count == 2 {
            // Nothing answered. Saying "nothing matched" here would be a lie a
            // person cannot tell apart from an empty library.
            phase = .failed(outcome.failures.first ?? "搜索失败")
            focusRetry(grabFocus)
        } else {
            // An endpoint answered and had nothing: that is an empty result,
            // not a failure.
            phase = .empty
        }
    }

    /// 结果出现后焦点落到第一格.
    ///
    /// Not while the field still holds the keyboard: the highlight leaving a
    /// focused `TextField` closes it, and a search that landed per keystroke
    /// would swallow the next character. So the highlight moves when nothing is
    /// being typed — the prefill, or a press that asked for the answer — and a
    /// person who has just typed closes the keyboard from the keyboard itself
    /// and presses down once to the first tile. Measured on the simulator: after
    /// the keyboard's own key (it reads 搜索 with a query and 完成 without one)
    /// the field keeps the highlight, and one press of down lands on the first
    /// tile.
    @MainActor
    private func focusResults(_ grab: Bool = false) {
        guard grab || !fieldFocused else { return }
        if grab { fieldFocused = false }
        relay.focus(.cell(group: Self.group, index: 0))
    }

    @MainActor
    private func focusRetry(_ grab: Bool = false) {
        guard grab || !fieldFocused else { return }
        if grab { fieldFocused = false }
        DispatchQueue.main.async { retryFocused = true }
    }

    /// Menu clears and leaves.
    ///
    /// The requirement offered two readings, and this is "clear the field and
    /// exit the tab": one press always leaves 搜索, and it leaves it clean, so
    /// the next visit starts on the hint rather than on yesterday's results.
    /// Staying on the tab after clearing would make the same press mean two
    /// different things.
    @MainActor
    private func leave() {
        debounce?.cancel()
        text = ""
        phase = .idle
        sent = ""
        fieldFocused = true
        // One turn later. Changing the tab bar's selection inside an exit-command
        // handler leaves the bar drawing its highlight on the tab that was just
        // left, and the section on screen has to be the one the bar marks.
        DispatchQueue.main.async { onExit() }
    }

    #if DEBUG
    /// Verification aids, debug sim builds only, like `KINO_TAB`:
    ///
    /// - `KINO_SEARCH` prefills the box once, at launch.
    /// - `KINO_SEARCH_STATE=empty|fail` makes the **first** request of the
    ///   session answer with no rows or with an error. The empty answer needs a
    ///   hook because it cannot be reached on this server: its AI search
    ///   returns something for every string tried, including 「zzzqqq」 (2,542
    ///   rows) and an emoji (3,681). The failure answer covers the other state
    ///   a person can hit and the 重试 chip under it.
    private static var probePrefilled = false
    private static var probeConsumed = false

    private static func probeState() -> String? {
        guard !probeConsumed,
              let state = ProcessInfo.processInfo.environment["KINO_SEARCH_STATE"]
        else { return nil }
        probeConsumed = true
        return state
    }
    #endif
}

import SwiftUI

/// Hands out one photograph at a time from the pool 设置 → 轮播 → 来源 names:
/// the whole library, the photographs somebody kept, the clips, the live photos.
///
/// The library is 1,500 days deep. Walking it in order would show a single
/// afternoon for an hour, so the days are sampled evenly across the timeline and
/// each visit prefers a landscape photograph — a slideshow of upright phone
/// shots on a 16:9 screen is mostly black. That preference is a setting
/// (设置 → 轮播 → 优先横图), so a person who would rather see every frame of a day
/// in the order it was taken can have that.
///
/// The pool changes only where the photographs come from. 全部 is the timeline,
/// fetched day by day as the walk reaches it; the other three arrive as one list
/// (`CarouselSource.run`) which is bucketed into days here, so everything below
/// the day walk — sampling, landscape preference, the per-day cursor — is shared.
@MainActor
@Observable
final class CarouselDeck {
    private let store: TimelineStore

    /// The pool in force. A stored answer rather than a recomputed one: the
    /// verification switch must not change the pool halfway through a slideshow.
    let source: CarouselSource

    private var days: [DayGroup] = []

    /// A pooled source's photographs by day id. Empty for 全部, which asks the
    /// store for a day when the walk reaches it.
    private var pool: [String: [Photo]] = [:]
    private var poolLoaded = false

    private var cursor = 0
    private var photoCursor: [String: Int] = [:]

    /// How many days the walk touches. Enough that consecutive slides look like
    /// different years, few enough that one photograph never repeats on a pass.
    private let samples = 48

    /// Whether a day is asked for a landscape frame before any of its other
    /// photographs. See `pick()`.
    private let prefersLandscape: Bool

    /// True once the walk found nothing to show. The screen says which pool is
    /// empty instead of spinning over black forever, which reads as "stuck".
    private(set) var isEmpty = false

    init(store: TimelineStore, source: CarouselSource = .selected, prefersLandscape: Bool = true) {
        self.store = store
        self.source = source
        self.prefersLandscape = prefersLandscape
        // 全部 is the one pool whose days are already in hand. The rest have to be
        // asked for, which is why the walk is prepared on the first slide.
        if source.run == nil {
            days = Self.sampleDays(store.months.flatMap(\.days), samples: samples)
        }
    }

    func next() async -> (photo: Photo, label: String)? {
        let slide = await pick()
        isEmpty = slide == nil
        return slide
    }

    private func pick() async -> (photo: Photo, label: String)? {
        await loadPool()
        guard !days.isEmpty else { return nil }
        // A day of upright phone shots is a day of black pillars on a 16:9
        // screen, so prose is skipped in favour of the next day that has one
        // landscape frame. Only when several days in a row have none does the
        // slideshow settle for an upright photograph.
        var upright: (photo: Photo, label: String)?
        for attempt in 0..<min(days.count, 6) {
            let day = days[(cursor + attempt) % days.count]
            let photos = await photos(of: day)
            guard !photos.isEmpty else { continue }
            // With 优先横图 off there is nothing to prefer: every photograph of
            // the day is a candidate, in the order it was taken.
            guard prefersLandscape else {
                let at = (photoCursor[day.id] ?? 0) % photos.count
                photoCursor[day.id] = at + 1
                cursor = (cursor + attempt + 1) % days.count
                return (photos[at], label(day))
            }
            let landscape = photos.filter { ($0.width ?? 0) > ($0.height ?? 0) }
            if landscape.isEmpty {
                if upright == nil { upright = (photos[0], label(day)) }
                continue
            }
            let at = (photoCursor[day.id] ?? 0) % landscape.count
            photoCursor[day.id] = at + 1
            cursor = (cursor + attempt + 1) % days.count
            return (landscape[at], label(day))
        }
        cursor = (cursor + 1) % days.count
        return upright
    }

    /// The caption under the frame. 全部 is the library itself, so the day alone
    /// says where the photograph is from; a pool is worth naming, because the
    /// same day on screen could be any of them: `收藏 · 12月7日 周一`.
    private func label(_ day: DayGroup) -> String {
        source == .all ? day.title : "\(source.title) · \(day.title)"
    }

    private func photos(of day: DayGroup) async -> [Photo] {
        source.run == nil ? await store.photos(for: day) : (pool[day.id] ?? [])
    }

    /// Fetches the pool once, buckets it into days and samples those. 收藏 also
    /// passes through `keeps` so a photograph removed from the favourites since
    /// the slideshow started cannot slip through on a stale list.
    private func loadPool() async {
        guard let run = source.run, !poolLoaded else { return }
        poolLoaded = true
        let fetched = await store.narrowedPhotos(scope: run.scope, type: run.type)
        var groups: [String: DayGroup] = [:]
        var newest: [String: Date] = [:]
        for photo in fetched where source.keeps(photo) {
            // A photograph the server dated nothing cannot be labelled with a
            // day, and a slideshow caption of "unknown" is worse than the frame.
            guard let captured = photo.capturedAt else { continue }
            let day = DayGroup(capturing: captured)
            groups[day.id] = day
            newest[day.id] = max(newest[day.id] ?? captured, captured)
            pool[day.id, default: []].append(photo)
        }
        let ordered = newest.sorted { $0.value > $1.value }.compactMap { groups[$0.key] }
        days = Self.sampleDays(ordered, samples: samples)
    }

    /// Newest first, taken every n-th day, so the first pass touches the present
    /// and the oldest photograph alike.
    private static func sampleDays(_ flat: [DayGroup], samples: Int) -> [DayGroup] {
        guard flat.count > samples else { return flat }
        let step = max(1, flat.count / samples)
        return stride(from: 0, to: flat.count, by: step).map { flat[$0] }
    }
}

/// The slideshow: photographs the size of the room, one after another, until
/// somebody picks the remote up.
struct CarouselScreen: View {
    let deck: CarouselDeck
    let client: FnOSClient
    let onExit: () -> Void

    /// 完整 or 填满 (设置 → 轮播 → 画面). The photograph used to be shown whole,
    /// pillars and all, which is still the default: cropping somebody's upright
    /// frame is a decision about their composition.
    @Environment(AppSettings.self) private var settings

    @State private var photo: Photo?
    @State private var label = ""
    @State private var shown = false
    @State private var zoomed = false
    @State private var advance: Task<Void, Never>?

    private static let slideSeconds: UInt64 = 9

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let photo {
                RemoteImage(path: photo.originalPath(client), client: client,
                            contentMode: settings.carouselFit == .fill ? .fill : .fit,
                            holdsPlaceholder: false)
                    .ignoresSafeArea()
                    // A slow push in. Static slides read as a slideshow; a
                    // drifting frame reads as a photograph someone is holding.
                    .scaleEffect(zoomed ? 1.05 : 1.0)
                    .animation(.easeInOut(duration: 12), value: zoomed)
                    .opacity(shown ? 1 : 0)
                    .animation(.easeInOut(duration: 1.1), value: shown)

                VStack {
                    // What the frame is. A clip's still and a live photo's still
                    // are both photographs once they are the size of the room, and
                    // a slideshow that mixes them without saying so is a slideshow
                    // of pictures that sometimes have sound. Same badge language as
                    // the grid, scaled for three metres.
                    HStack {
                        Spacer(minLength: 0)
                        badge(for: photo)
                    }
                    .padding(.horizontal, 56)
                    .padding(.top, 40)

                    Spacer(minLength: 0)
                    HStack(alignment: .bottom) {
                        Text(label)
                            .font(TVTheme.meta)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(.black.opacity(0.35), in: .capsule)
                        Spacer(minLength: 0)
                        Text("按任意键退出")
                            .font(TVTheme.meta)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 56)
                    .padding(.bottom, 44)
                    .opacity(shown ? 1 : 0)
                    .animation(.easeInOut(duration: 1.0), value: shown)
                }
                .allowsHitTesting(false)
            } else if deck.isEmpty {
                // A source with nothing in it is a legitimate answer — 收藏 is
                // empty on a library nobody has starred — and it has to say so.
                // Black with a spinner on it is indistinguishable from a broken
                // app, and this one has no chrome to back out of.
                VStack(spacing: 18) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 58, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("这个来源暂时没有照片")
                        .font(TVTheme.title)
                        .foregroundStyle(.secondary)
                    Text("\(deck.source.title) · 按任意键退出")
                        .font(TVTheme.meta)
                        .foregroundStyle(.tertiary)
                }
            } else {
                // The first photograph costs a day's worth of thumbnails, so
                // say what is happening instead of showing a bare spinner on a
                // black screen: that read as "the slideshow is stuck".
                VStack(spacing: 14) {
                    ProgressView()
                    Text("正在挑一张照片…")
                        .font(TVTheme.meta)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .focusable()
        .onMoveCommand { _ in onExit() }
        .onExitCommand { onExit() }
        .onPlayPauseCommand { onExit() }
        .onTapGesture { onExit() }
        .task { await run() }
        .onDisappear { advance?.cancel() }
    }

    @ViewBuilder
    private func badge(for photo: Photo) -> some View {
        if photo.isLivePhoto {
            SlideBadge(symbol: "livephoto")
        } else if photo.isVideo {
            SlideBadge(symbol: "play.fill")
        }
    }

    private func run() async {
        // The deck's `next()` is not free: it may ask the server for up to six
        // days of photographs before it finds a landscape frame. Asking for the
        // slide at the moment of the cut is what made the slideshow hang at the
        // start of every slide; asking for it while the previous one is on
        // screen moves that wait off the critical path.
        var upcoming = await deck.next()
        while !Task.isCancelled {
            guard let next = upcoming else { return }
            withAnimation(.easeInOut(duration: 0.6)) { shown = false }
            try? await Task.sleep(nanoseconds: 600_000_000)
            photo = next.photo
            label = next.label
            zoomed = false
            withAnimation(.easeInOut(duration: 0.9)) { shown = true }
            // Restart the push after the frame is drawn, or the two animations
            // fight and the picture jumps.
            try? await Task.sleep(nanoseconds: 300_000_000)
            zoomed = true
            // Fetched during the slide, not before the cut.
            upcoming = await deck.next()
            try? await Task.sleep(nanoseconds: Self.slideSeconds * 1_000_000_000 - 900_000_000)
        }
    }
}

/// A clip or a live photo, said once, in the corner. `PhotoTile` draws the same
/// badge on a 211pt tile; this one is drawn for a screen read from three metres.
private struct SlideBadge: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: TVTheme.badgeGlyph * 2.4, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: TVTheme.badgeGlyph * 4.6, height: TVTheme.badgeGlyph * 4.6)
            .background(.black.opacity(0.55), in: .circle)
    }
}

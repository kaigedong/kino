import SwiftUI

/// Hands out one photograph at a time from the pool 设置 → 轮播 → 来源 names:
/// the whole library, the photographs somebody kept, the clips, the live photos,
/// and one scene, one person, one album picked under 具体对象.
///
/// The library is 1,500 days deep. Walking it in order would show a single
/// afternoon for an hour, so the days are sampled evenly across the timeline and
/// each visit prefers a landscape photograph — a slideshow of upright phone
/// shots on a 16:9 screen is mostly black. That preference is a setting
/// (设置 → 轮播 → 优先横图), so a person who would rather see every frame of a day
/// in the order it was taken can have that.
///
/// The pool changes only where the photographs come from. 全部 is the timeline,
/// fetched day by day as the walk reaches it; every other source arrives as one
/// list (`CarouselSourceKind.run`, or `CarouselPick.photos`) which is bucketed
/// into days here, so everything below the day walk — sampling, landscape
/// preference, the per-day cursor — is shared.
@MainActor
@Observable
final class CarouselDeck {
    private let store: TimelineStore

    /// The pool in force. A stored answer rather than a recomputed one: the
    /// verification switch must not change the pool halfway through a slideshow.
    let source: CarouselSourceKind

    /// The scene/person/album the source names, when it names one. Nil means
    /// either a source that needs none, or one that needs one and has not been
    /// given it yet — the screen tells those apart.
    let pick: CarouselPick?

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

    /// What the caption and the empty state call the pool: the object's name
    /// when there is one, otherwise the source's own name.
    var poolTitle: String { pick?.title ?? source.title }

    /// A picked source with nothing picked. The empty state has one more thing
    /// to say for it than the other sources do.
    var needsPick: Bool { source.needsPick && pick == nil }

    /// `pick` is nil from the one caller that has no settings instance
    /// (`LibraryTabs` hand-builds the deck); the pick is then read from the same
    /// defaults the settings screen writes. See `CarouselPick.inForce`.
    init(store: TimelineStore,
         source: CarouselSourceKind = .selected,
         pick: CarouselPick? = nil,
         prefersLandscape: Bool = true) {
        self.store = store
        self.source = source
        self.pick = source.needsPick ? (pick ?? CarouselPick.inForce(for: source)) : nil
        self.prefersLandscape = prefersLandscape
        // 全部 is the one pool whose days are already in hand. The rest have to be
        // asked for, which is why the walk is prepared on the first slide.
        if source == .all {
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
    /// same day on screen could be any of them: `收藏 · 12月7日 周一`. A picked
    /// object is named by its own name, which says more than 场景 does.
    private func label(_ day: DayGroup) -> String {
        source == .all ? day.title : "\(poolTitle) · \(day.title)"
    }

    private func photos(of day: DayGroup) async -> [Photo] {
        source == .all ? await store.photos(for: day) : (pool[day.id] ?? [])
    }

    /// Fetches the pool once, buckets it into days and samples those. 收藏 also
    /// passes through `keeps` so a photograph removed from the favourites since
    /// the slideshow started cannot slip through on a stale list.
    private func loadPool() async {
        guard source != .all, !poolLoaded else { return }
        poolLoaded = true
        let fetched = await fetchedPool()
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
        #if DEBUG
        // The one number a headless verification run cannot read off the screen:
        // how many photographs the picked pool really held, and how many days the
        // walk kept out of it.
        print("[carousel] \(source.rawValue) pick=\(pick?.id ?? "-") pool=\(fetched.count) days=\(days.count)")
        #endif
    }

    /// One list, from whichever endpoint the source names. 全部 has none: its
    /// days come from the store as the walk reaches them.
    private func fetchedPool() async -> [Photo] {
        if let pick {
            guard let client = store.client else { return [] }
            return await pick.photos(from: client)
        }
        guard let run = source.run else { return [] }
        return await store.narrowedPhotos(scope: run.scope, type: run.type)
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

    /// 设置 → 轮播 → 幻灯片时长: how long one frame stays on screen, in seconds.
    /// It was a constant nine before that row existed, and nine read as long on a
    /// photograph the person had already seen.
    ///
    /// A property rather than a capture at launch, so a person who lengthens a
    /// slide while the slideshow is running gets the longer frame on the next
    /// turn of the loop instead of on the next launch — the settings screen is
    /// reachable from the tab bar at any time, and a duration that only lands
    /// after a relaunch would look like a setting that does not work.
    private var slideSeconds: UInt64 { UInt64(max(1, settings.carouselSlideSeconds)) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let photo {
                // `thumbPath(.o)`, not `originalPath`. They agree for a
                // photograph that arrived from the timeline or a search, which
                // ships `additional.thumbnail.originalUrl`; they do not agree for
                // one that arrived from `album/baby/getList`, which ships no
                // `additional` at all. `originalPath` then falls back to
                // `stream/v/{id}` — the *video* stream, measured: it answers
                // `content-type: video/mp4`, and every frame of an album-sourced
                // slideshow came out as the broken-photo icon. `thumbPath(.o)`
                // composes `stream/p/t/{id}/o/{uuid}` from the photo's own uuid
                // instead, which is the rendition that decodes.
                RemoteImage(path: photo.thumbPath(.o, client), client: client,
                            contentMode: settings.carouselFit == .fill ? .fill : .fit,
                            holdsPlaceholder: false)
                    .ignoresSafeArea()
                    // A slow push in. Static slides read as a slideshow; a
                    // drifting frame reads as a photograph someone is holding.
                    // The push is timed to the slide now that the slide is a
                    // setting: a fixed twelve seconds was cut in half by a
                    // four-second frame and finished long before the picture
                    // changed at fifteen.
                    .scaleEffect(zoomed ? 1.05 : 1.0)
                    .animation(.easeInOut(duration: Double(slideSeconds)), value: zoomed)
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
                // empty on a library nobody has starred, and a scene the AI
                // search no longer recognises is empty too — and it has to say
                // so. Black with a spinner on it is indistinguishable from a
                // broken app, and this one has no chrome to back out of.
                VStack(spacing: 18) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 58, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(deck.needsPick ? "这个来源还没选具体对象" : "这个来源暂时没有照片")
                        .font(TVTheme.title)
                        .foregroundStyle(.secondary)
                    // 场景/人物/相册 without a pick is the one case where "no
                    // photographs" would be a lie about the library; it says
                    // which row answers it instead.
                    Text(deck.needsPick ? "设置 → 轮播 → 具体对象 · 按任意键退出"
                                        : "\(deck.poolTitle) · 按任意键退出")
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

    @MainActor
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
            // The fade pair above already spent 0.6 + 0.3 of the frame's time, so
            // the wait that is left is the setting minus that. Read here rather
            // than once at the top of the loop: a change made in 设置 lands on the
            // next frame.
            try? await Task.sleep(nanoseconds: slideSeconds * 1_000_000_000 - 900_000_000)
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

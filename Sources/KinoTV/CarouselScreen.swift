import SwiftUI

/// Hands out one photograph at a time, spread across the whole library instead
/// of the last week's worth.
///
/// The library is 1,500 days deep. Walking it in order would show a single
/// afternoon for an hour, so the days are sampled evenly across the timeline and
/// each visit prefers a landscape photograph — a slideshow of upright phone
/// shots on a 16:9 screen is mostly black. That preference is a setting
/// (设置 → 轮播 → 优先横图), so a person who would rather see every frame of a day
/// in the order it was taken can have that.
@MainActor
@Observable
final class CarouselDeck {
    private let store: TimelineStore
    private var days: [DayGroup] = []
    private var cursor = 0
    private var photoCursor: [String: Int] = [:]

    /// How many days the walk touches. Enough that consecutive slides look like
    /// different years, few enough that one photograph never repeats on a pass.
    private let samples = 48

    /// Whether a day is asked for a landscape frame before any of its other
    /// photographs. See `next()`.
    private let prefersLandscape: Bool

    init(store: TimelineStore, prefersLandscape: Bool = true) {
        self.store = store
        self.prefersLandscape = prefersLandscape
        days = Self.sampleDays(store.months, samples: samples)
    }

    func next() async -> (photo: Photo, label: String)? {
        guard !days.isEmpty else { return nil }
        // A day of upright phone shots is a day of black pillars on a 16:9
        // screen, so prose is skipped in favour of the next day that has one
        // landscape frame. Only when several days in a row have none does the
        // slideshow settle for an upright photograph.
        var upright: (photo: Photo, label: String)?
        for attempt in 0..<min(days.count, 6) {
            let day = days[(cursor + attempt) % days.count]
            let photos = await store.photos(for: day)
            guard !photos.isEmpty else { continue }
            // With 优先横图 off there is nothing to prefer: every photograph of
            // the day is a candidate, in the order it was taken.
            guard prefersLandscape else {
                let at = (photoCursor[day.id] ?? 0) % photos.count
                photoCursor[day.id] = at + 1
                cursor = (cursor + attempt + 1) % days.count
                return (photos[at], day.title)
            }
            let landscape = photos.filter { ($0.width ?? 0) > ($0.height ?? 0) }
            if landscape.isEmpty {
                if upright == nil { upright = (photos[0], day.title) }
                continue
            }
            let at = (photoCursor[day.id] ?? 0) % landscape.count
            photoCursor[day.id] = at + 1
            cursor = (cursor + attempt + 1) % days.count
            return (landscape[at], day.title)
        }
        cursor = (cursor + 1) % days.count
        return upright
    }

    /// Newest first, taken every n-th day, so the first pass touches the present
    /// and the oldest photograph alike.
    private static func sampleDays(_ months: [MonthSection], samples: Int) -> [DayGroup] {
        let flat = months.flatMap(\.days)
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

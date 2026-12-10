import ImageIO
import Observation
import SwiftUI
import UIKit

/// A small in-memory image cache for tvOS.
///
/// This is not a port of `Sources/Kino/Store/Thumbnails.swift`: that one is built
/// on `NSImage` and AppKit, which tvOS does not have. The shape is deliberately
/// the same — the same bitmap cost, the same decode off the main actor — so the
/// two read as one codebase.
@MainActor
@Observable
final class RemoteImages {
    static let shared = RemoteImages()

    @ObservationIgnored private let cache = NSCache<NSString, UIImage>()
    @ObservationIgnored private var inFlight: [String: Task<(image: UIImage, bytes: Int)?, Never>] = [:]

    /// What has come down the wire since the last clear, in bytes.
    ///
    /// This is the download size, not what the cache holds. `NSCache` is charged
    /// the decoded bitmap (see `cost`), which is an order of magnitude larger,
    /// and it reports nothing back at all. The two units are kept apart on
    /// purpose, so neither number has to be read as the other. As a download
    /// count this is an upper bound: a picture `NSCache` dropped under memory
    /// pressure is still counted here, so it can only be too big, never too
    /// small.
    private(set) var loadedBytes = 0

    private init() {
        // A day of thumbnails plus the few originals the viewer has visited.
        cache.countLimit = 400
        cache.totalCostLimit = 240 * 1024 * 1024
    }

    /// A cache key that carries the size the picture was decoded at, so the same
    /// photograph at a tile size and at screen size are two entries rather than
    /// one serving the other at the wrong quality.
    private static func key(_ path: String, _ maxPixelSize: CGFloat?) -> String {
        "\(path)@\(Int(maxPixelSize ?? screenPixels))"
    }

    /// The largest edge this app can draw, in pixels: the screen.
    ///
    /// A 12 MP original is 4000 × 3000 and a television is 1920 × 1080 — 3840 on
    /// a 4K box, which reports 1920 × 1080 points at a 2× scale — so decoding at
    /// the file's own size spends memory and decode time on detail the panel
    /// cannot show. Resolved once: a scene that attaches a moment after the first
    /// tile must not give the same picture two keys.
    private static let screenPixels: CGFloat = {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        // tvOS 26 renamed `coordinateSpace` to `effectiveGeometry.coordinateSpace`;
        // the geometry is the one the panel actually draws, not the requested one.
        let bounds = scene?.effectiveGeometry.coordinateSpace.bounds.size
            ?? CGSize(width: 1920, height: 1080)
        let scale = max(scene?.traitCollection.displayScale ?? 1, 1)
        return max(bounds.width, bounds.height) * scale
    }()

    func cached(_ path: String, maxPixelSize: CGFloat? = nil) -> UIImage? {
        cache.object(forKey: Self.key(path, maxPixelSize) as NSString)
    }

    /// Throws away every decoded picture, and the count that was showing how many
    /// there were.
    func clear() {
        cache.removeAllObjects()
        loadedBytes = 0
    }

    /// Fetches a rendition nobody is waiting for yet.
    ///
    /// The viewer wants a tile's original the moment that tile is opened; loading
    /// it while the highlight is merely resting on it is what turns that press
    /// into a warm picture. Cheap to call repeatedly: a path already decoded or
    /// already downloading is left alone.
    func prefetch(_ path: String, client: FnOSClient, maxPixelSize: CGFloat? = nil) {
        let key = Self.key(path, maxPixelSize)
        guard cache.object(forKey: key as NSString) == nil, inFlight[key] == nil else { return }
        Task { _ = await image(path, client: client, maxPixelSize: maxPixelSize) }
    }

    /// Both stages of a two-stage load come through here, keyed by their own
    /// path, so the thumbnail the grid already decoded is a cache hit in the
    /// viewer and never a second download.
    func image(
        _ path: String,
        client: FnOSClient,
        maxPixelSize: CGFloat? = nil,
        onProgress: (@MainActor (Int64, Int64) -> Void)? = nil
    ) async -> UIImage? {
        let key = Self.key(path, maxPixelSize)
        if let hit = cache.object(forKey: key as NSString) { return hit }
        // A cell asking for the same picture as the viewer joins the download
        // already running instead of starting a second one. The joiner gets no
        // progress: the one caller that shows it owns the first request.
        if let running = inFlight[key] { return await running.value?.image }

        let target = maxPixelSize ?? Self.screenPixels
        // Inherits the main actor, so the `UIImage` and the cache write stay
        // here; only the decode is handed to another thread.
        let task = Task<(image: UIImage, bytes: Int)?, Never> { [cache] in
            guard let data = try? await client.imageData(path: path, onProgress: onProgress) else {
                return nil
            }
            let decoded = await Task.detached(priority: .utility) {
                Self.decode(data, maxPixelSize: target)
            }.value
            // A cancelled load commits nothing: no cache entry, no result to
            // paint. It is asked once more right before the write, because a
            // cold original can take ten seconds and the answer may have changed
            // by the time it decodes. The task is shared — a cell, the viewer and
            // a prefetch can all be waiting on these bytes — so one caller
            // leaving does not cancel it; dropping the result of a picture the
            // screen no longer shows is `RemoteImage.load()`'s job.
            guard let decoded, !Task.isCancelled else { return nil }
            cache.setObject(decoded, forKey: key as NSString, cost: Self.cost(decoded))
            return (decoded, data.count)
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        // Only the caller that started the download counts it: a joiner would
        // otherwise add the same bytes a second time.
        if let result { loadedBytes += result.bytes }
        return result?.image
    }

    // MARK: - Decoding

    /// Decodes one file's bytes into a bitmap at `maxPixelSize` on the longest
    /// edge, on whatever thread calls it.
    ///
    /// ImageIO rather than `UIImage(data:)?.preparingForDisplay()`: that decodes
    /// the whole original and only then prepares it, so a 12 MP file allocates
    /// 48 MB to draw a 1080p screen. This decodes once, at the size that will be
    /// drawn, with the orientation applied.
    private nonisolated static func decode(_ data: Data, maxPixelSize: CGFloat) -> UIImage? {
        let open: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, open as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixelSize.rounded())),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cg)
    }

    /// What one picture costs the cache: the bitmap it holds, not the file it
    /// came from.
    ///
    /// 4000 × 3000 × 4 is 48 MB for a 4 MB JPEG, and `totalCostLimit` is a memory
    /// budget, so charging the compressed size under-counted by more than ten
    /// times and let a few originals evict the whole grid.
    private nonisolated static func cost(_ image: UIImage) -> Int {
        if let cg = image.cgImage { return cg.bytesPerRow * cg.height }
        let width = image.size.width * image.scale
        let height = image.size.height * image.scale
        return Int(max(width, 0) * max(height, 0) * 4)
    }
}

/// How far along a large picture is.
///
/// A reference type on purpose: this is written from a URLSession delegate's hop
/// to the main actor, and a `@State` written from there can land without the
/// view redrawing, which shows up as a bar that only moves when something else
/// happens to change.
@MainActor
@Observable
final class LoadMeter {
    var fraction: Double?

    func reset() { fraction = nil }
}

/// A photograph from the NAS, with the layout held while it loads. A grid that
/// jumps as pictures arrive is worse than a grid that arrives late.
///
/// A viewer instead shows the small rendition first: the original-size `o`
/// rendition is rendered by the NAS on its first request, which takes over ten
/// seconds on a cold RAW, and a black screen for that long reads as a hang.
struct RemoteImage: View {
    let path: String?
    let client: FnOSClient
    var contentMode: ContentMode = .fill
    /// A grid cell holds its shape while the picture loads; a viewer has
    /// nothing to hold and a grey slab behind a photograph reads as a bug.
    var holdsPlaceholder = true
    /// Shown while `path` is still arriving, cheapest rendition first and each
    /// one replaced by the next. The grid's own thumbnail is already decoded, so
    /// the first rung is on screen in one frame; a sharper rendition lands later
    /// and the original covers them both.
    var placeholders: [String] = []
    /// Show how far the original has got once it has taken longer than a blink.
    var showsProgress = false
    /// The broken-photo glyph for a picture that will not load and has nothing
    /// behind it. A cover card draws its own placeholder instead, so it turns
    /// this off rather than showing two badges for the same missing picture.
    var showsBrokenGlyph = true
    /// Longest edge to decode, in pixels. `nil` uses the screen's own size, which
    /// is the largest a picture here is ever drawn; a caller that draws smaller
    /// names that instead and the decode follows it down.
    var maxPixelSize: CGFloat? = nil

    @State private var image: UIImage?
    @State private var small: UIImage?
    @State private var failed = false
    @State private var meter = LoadMeter()

    var body: some View {
        ZStack {
            if holdsPlaceholder {
                Rectangle().fill(.quaternary.opacity(0.35))
            }
            if let small {
                picture(small)
                    // Hides the softness of a thumbnail stretched to a 1080p
                    // screen. More than this and the picture looks wrong before
                    // the original covers it.
                    .blur(radius: 1)
            }
            if let image {
                picture(image).transition(.opacity)
            } else if failed, small == nil, showsBrokenGlyph {
                // A failed original over a thumbnail already on screen stays
                // that thumbnail; only a picture with nothing behind it shows
                // the broken-photo icon.
                Image(systemName: "photo")
                    .font(.system(size: 26))
                    .foregroundStyle(.tertiary)
            }
            if showsProgress, image == nil, !failed {
                progressCapsule
                    // The delay lives in the transition, not in a timer: this is
                    // the one clock SwiftUI drives itself, so a warm picture
                    // that lands first takes the bar away before it is drawn.
                    .transition(.asymmetric(
                        insertion: .opacity.animation(.linear(duration: 0.01).delay(0.3)),
                        removal: .opacity.animation(.easeOut(duration: 0.12))
                    ))
            }
        }
        // A viewer crossfades the original over its own thumbnail in 0.2 s; a
        // grid keeps the spring it had.
        .animation(arrival, value: image != nil)
        .task(id: loadKey) { await load() }
    }

    /// Reloads when the size it was told to draw at changes, not only the path.
    private var loadKey: String { "\(path ?? "")@\(Int(maxPixelSize ?? 0))" }

    private func picture(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .aspectRatio(contentMode: contentMode)
            .clipped()
    }

    /// The original arriving over its own thumbnail is a crossfade, not a bounce.
    private var arrival: Animation {
        placeholders.isEmpty ? TVTheme.spring : .easeInOut(duration: 0.2)
    }

    /// A determinate bar, 220 by 8, in the bottom middle of the picture. Its
    /// insertion transition holds it back 0.3 s, so a warm original lands and
    /// takes it away before it is ever drawn: a bar shown for one frame is a
    /// flicker, not news. Until the first chunk arrives the empty track is on
    /// screen, which is the honest thing to show while the NAS renders.
    private var progressCapsule: some View {
        ZStack(alignment: .leading) {
            // The track is dark rather than translucent white: a white bar on a
            // bright photograph, which is most of this library, is no bar at all.
            Capsule().fill(.black.opacity(0.5))
            Capsule()
                .fill(.white.opacity(0.9))
                .frame(width: Self.capsuleWidth * (meter.fraction ?? 0))
        }
        .frame(width: Self.capsuleWidth, height: 8)
        // An outline rather than a lighter fill: it is what keeps the pill
        // readable against a photograph as dark as the pill itself.
        .overlay(Capsule().stroke(.white.opacity(0.32), lineWidth: 0.5))
        .animation(.linear(duration: 0.1), value: meter.fraction)
        .transition(.opacity)
        .padding(.bottom, 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
    }

    private static let capsuleWidth: CGFloat = 220

    private func load() async {
        image = nil
        small = nil
        failed = false
        meter.reset()
        guard let path else { return }

        if let hit = RemoteImages.shared.cached(path, maxPixelSize: maxPixelSize) {
            image = hit
            return
        }

        // The original is what the wait is about, so it starts before the
        // thumbnails do: the NAS renders it on the first request, and every
        // millisecond spent queueing a placeholder goes on top of that.
        var report: (@MainActor (Int64, Int64) -> Void)?
        if showsProgress {
            report = { received, expected in
                meter.fraction = Double(received) / Double(expected)
            }
        }
        let full = Task {
            await RemoteImages.shared.image(path, client: client,
                                            maxPixelSize: maxPixelSize,
                                            onProgress: report)
        }

        // The ladder of small renditions, drawn as each becomes available. The
        // first one is normally a cache hit, which is what makes the screen
        // show a picture instead of black on the very frame the viewer opens.
        for rendition in placeholders where rendition != path {
            // The next rendition is one the person has already moved past.
            if Task.isCancelled { return }
            if image != nil { break }
            if let hit = RemoteImages.shared.cached(rendition, maxPixelSize: maxPixelSize) {
                small = hit
            } else if let loaded = await RemoteImages.shared.image(rendition, client: client,
                                                                   maxPixelSize: maxPixelSize) {
                small = loaded
            }
        }

        let loaded = await full.value
        meter.reset()
        // The task is cancelled when `path` changes, and an awaited download
        // still returns when that happens: painting its picture here would put
        // the previous photograph on screen, and treating its nil as a failure
        // would put a broken-photo glyph on a picture that simply stopped being
        // wanted.
        guard !Task.isCancelled else { return }
        if let loaded { image = loaded } else { failed = true }
    }
}

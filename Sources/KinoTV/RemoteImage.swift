import Observation
import SwiftUI
import UIKit

/// A small in-memory image cache for tvOS.
///
/// This is not a port of `Sources/Kino/Store/Thumbnails.swift`: that one is built
/// on `NSImage` and AppKit, which tvOS does not have. The shape is deliberately
/// the same, so the two read as one codebase.
@MainActor
final class RemoteImages {
    static let shared = RemoteImages()

    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    private init() {
        // A day of thumbnails plus the few originals the viewer has visited.
        cache.countLimit = 400
        cache.totalCostLimit = 240 * 1024 * 1024
    }

    func cached(_ path: String) -> UIImage? { cache.object(forKey: path as NSString) }

    /// Both stages of a two-stage load come through here, keyed by their own
    /// path, so the thumbnail the grid already decoded is a cache hit in the
    /// viewer and never a second download.
    func image(
        _ path: String,
        client: FnOSClient,
        onProgress: (@MainActor (Int64, Int64) -> Void)? = nil
    ) async -> UIImage? {
        if let hit = cache.object(forKey: path as NSString) { return hit }
        // A cell asking for the same picture as the viewer joins the download
        // already running instead of starting a second one. The joiner gets no
        // progress: the one caller that shows it owns the first request.
        if let running = inFlight[path] { return await running.value }

        let task = Task<UIImage?, Never> { [cache] in
            guard let data = try? await client.imageData(path: path, onProgress: onProgress) else { return nil }
            // Decoding is done off the main actor: an original can be several
            // thousand pixels wide, and decoding it inline stalls the focus
            // animation that asked for it.
            let decoded = await Task.detached(priority: .utility) {
                UIImage(data: data)?.preparingForDisplay()
            }.value
            guard let decoded else { return nil }
            cache.setObject(decoded, forKey: path as NSString, cost: data.count)
            return decoded
        }
        inFlight[path] = task
        let result = await task.value
        inFlight[path] = nil
        return result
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
            } else if failed, small == nil {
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
        .task(id: path) { await load() }
    }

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

        if let hit = RemoteImages.shared.cached(path) {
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
            await RemoteImages.shared.image(path, client: client, onProgress: report)
        }

        // The ladder of small renditions, drawn as each becomes available. The
        // first one is normally a cache hit, which is what makes the screen
        // show a picture instead of black on the very frame the viewer opens.
        for rendition in placeholders where rendition != path {
            if image != nil { break }
            if let hit = RemoteImages.shared.cached(rendition) {
                small = hit
            } else if let loaded = await RemoteImages.shared.image(rendition, client: client) {
                small = loaded
            }
        }

        let loaded = await full.value
        meter.reset()
        if let loaded { image = loaded } else { failed = true }
    }
}

import AppKit
import ImageIO
import SwiftUI

/// Small in-memory image cache. A photo grid asks for the same thumbnail many
/// times while scrolling; without a cache every re-appearance hits the NAS.
///
/// Two things keep it honest. The cost it reports to `NSCache` is the decoded
/// bitmap, not the bytes that came over the wire: a 12 MP original is ~4 MB as a
/// JPEG and ~48 MB decoded, and the limit it is charged against is a memory
/// budget, so the compressed size under-counted by more than ten times and a few
/// full-size originals could empty a 900-thumbnail cache. And the decode runs off
/// the main actor: a full-size decode on the thread that draws a scrolling grid
/// is exactly the stutter this cache exists to prevent.
@MainActor
final class Thumbnails {
    static let shared = Thumbnails()

    private let cache = NSCache<NSString, NSImage>()
    private var inFlight: [String: Task<NSImage?, Never>] = [:]

    private init() {
        cache.countLimit = 900
        cache.totalCostLimit = 320 * 1024 * 1024
    }

    /// A cache key that carries the size the picture was decoded at, so a grid
    /// tile and the full-screen copy of the same photo are two entries instead of
    /// one serving the other at the wrong size.
    private static func key(_ path: String, _ maxPixelSize: CGFloat?) -> String {
        "\(path)@\(Int(maxPixelSize ?? 0))"
    }

    func cached(_ path: String, maxPixelSize: CGFloat? = nil) -> NSImage? {
        cache.object(forKey: Self.key(path, maxPixelSize) as NSString)
    }

    /// The picture at `path`, downloaded once and shared by everyone asking.
    ///
    /// `maxPixelSize` is the longest edge to decode, in pixels; `nil` decodes at
    /// the picture's own size. Naming a size is the difference between a 12 MP
    /// original costing 48 MB to show in a 900-pixel cell and costing the cell.
    func image(_ path: String, client: FnOSClient, maxPixelSize: CGFloat? = nil) async -> NSImage? {
        let key = Self.key(path, maxPixelSize)
        if let hit = cache.object(forKey: key as NSString) { return hit }
        if let task = inFlight[key] { return await task.value }

        // Inherits the main actor: the decode is the only part handed off, and
        // the `NSImage` and the cache write stay here.
        let task = Task<NSImage?, Never> { [cache] in
            guard let data = try? await client.imageData(path) else { return nil }
            let decoded = await Task.detached(priority: .userInitiated) {
                Self.decode(data, maxPixelSize: maxPixelSize)
            }.value
            guard let decoded else { return nil }
            cache.setObject(decoded, forKey: key as NSString, cost: Self.cost(decoded))
            return decoded
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }

    // MARK: - Decoding

    /// Turns one file's bytes into a decoded bitmap, on whatever thread calls it.
    ///
    /// ImageIO rather than `NSImage(data:)`, for two reasons. `NSImage(data:)`
    /// defers the decode to the first draw, and the first draw is on the main
    /// thread no matter where the object was built, so the work would leak back
    /// here anyway. And ImageIO decodes straight to the size that will be drawn
    /// instead of decoding at full size and shrinking afterwards.
    private nonisolated static func decode(_ data: Data, maxPixelSize: CGFloat?) -> NSImage? {
        let open: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, open as CFDictionary) else {
            return nil
        }
        // `nil` means "its own size": the longest edge of the file, so both paths
        // go through the same call, decode once, and apply the orientation.
        let cg: CGImage?
        if let maxPixelSize {
            cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions(maxPixelSize))
        } else if let edge = longestEdge(of: source) {
            cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions(edge))
        } else {
            let eager: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
            cg = CGImageSourceCreateImageAtIndex(source, 0, eager as CFDictionary)
        }
        guard let cg else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// The options for one downsample.
    ///
    /// `CreateThumbnailFromImageAlways` refuses the small EXIF thumbnail most
    /// camera files carry — decoding that one and stretching it is soft — and
    /// `WithTransform` applies the orientation, so a portrait photo is not
    /// sideways just because this path is not `NSImage(data:)`.
    private nonisolated static func thumbnailOptions(_ pixels: CGFloat) -> CFDictionary {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(pixels.rounded())),
        ]
        return options as CFDictionary
    }

    /// The file's longest edge in pixels, before orientation is applied.
    private nonisolated static func longestEdge(of source: CGImageSource) -> CGFloat? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = props[kCGImagePropertyPixelWidth as String] as? Double,
              let height = props[kCGImagePropertyPixelHeight as String] as? Double,
              width > 0, height > 0
        else { return nil }
        return CGFloat(max(width, height))
    }

    // MARK: - Cost

    /// What one picture costs the cache: the bitmap it holds, not the file it
    /// came from.
    ///
    /// A 4000 × 3000 original is 4 MB on the NAS and 48 MB here (4000 × 3000 ×
    /// 4), and `totalCostLimit` is a memory budget, so the two are not
    /// interchangeable. `bytesPerRow * height` rather than `width * height * 4`
    /// because the row padding a decoder adds is memory this cache is holding.
    private nonisolated static func cost(_ image: NSImage) -> Int {
        // `NSImageRep.cgImage` is the method `cgImage(forProposedRect:context:hints:)`,
        // not a property: asked for a rect it does not have, a rep hands back the
        // bitmap it would draw.
        for rep in image.representations {
            if let cg = rep.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                return cg.bytesPerRow * cg.height
            }
        }
        for rep in image.representations {
            guard let bitmap = rep as? NSBitmapImageRep, bitmap.bytesPerRow > 0 else { continue }
            return bitmap.bytesPerRow * bitmap.pixelsHigh
        }
        // Nothing measurable: charge the 8-bit-per-channel bitmap the picture
        // would be, which can only over-estimate an unknown representation.
        let size = image.size
        return Int(max(size.width, 0) * max(size.height, 0) * 4)
    }
}

/// A thumbnail that fades in when it arrives and never swaps the layout while
/// loading — a grid that jumps is worse than a grid that arrives late.
struct Thumbnail: View {
    let path: String?
    let client: FnOSClient?
    var contentMode: ContentMode = .fill
    /// Longest edge to decode, in pixels; `nil` keeps the picture's own size.
    /// A grid tile passes a cell size, a viewer its window.
    var maxPixelSize: CGFloat? = nil

    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Rectangle().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.35))

            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .clipped()
                    .transition(.opacity)
            } else if failed {
                Image(systemName: "photo")
                    .font(.system(size: 18))
                    .foregroundStyle(.tertiary)
            }
        }
        .animation(Theme.spring, value: image != nil)
        .task(id: loadKey) {
            guard let path, let client else { return }
            if let hit = Thumbnails.shared.cached(path, maxPixelSize: maxPixelSize) {
                image = hit
                return
            }
            let loaded = await Thumbnails.shared.image(path, client: client, maxPixelSize: maxPixelSize)
            // The row can scroll away or the picture can change while this is
            // decoding: a cancelled load must not paint an older picture, and
            // must not call its absence a failure.
            guard !Task.isCancelled else { return }
            if let loaded { image = loaded } else { failed = true }
        }
    }

    /// Reloads when the size it was told to draw at changes, not only the path:
    /// a tile promoted to a viewer is the same photo at a new size.
    private var loadKey: String { "\(path ?? "")@\(Int(maxPixelSize ?? 0))" }
}

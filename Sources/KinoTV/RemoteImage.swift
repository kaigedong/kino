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

    func image(_ path: String, client: FnOSClient) async -> UIImage? {
        if let hit = cache.object(forKey: path as NSString) { return hit }
        if let running = inFlight[path] { return await running.value }

        let task = Task<UIImage?, Never> { [cache] in
            guard let data = try? await client.imageData(path) else { return nil }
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

/// A photograph from the NAS, with the layout held while it loads. A grid that
/// jumps as pictures arrive is worse than a grid that arrives late.
struct RemoteImage: View {
    let path: String?
    let client: FnOSClient
    var contentMode: ContentMode = .fill
    /// A grid cell holds its shape while the picture loads; a viewer has
    /// nothing to hold and a grey slab behind a photograph reads as a bug.
    var holdsPlaceholder = true

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if holdsPlaceholder {
                Rectangle().fill(.quaternary.opacity(0.35))
            }

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .clipped()
                    .transition(.opacity)
            } else if failed {
                Image(systemName: "photo")
                    .font(.system(size: 26))
                    .foregroundStyle(.tertiary)
            }
        }
        .animation(TVTheme.spring, value: image != nil)
        .task(id: path) {
            guard let path else { return }
            if let hit = RemoteImages.shared.cached(path) { image = hit; return }
            if let loaded = await RemoteImages.shared.image(path, client: client) {
                image = loaded
            } else {
                failed = true
            }
        }
    }
}

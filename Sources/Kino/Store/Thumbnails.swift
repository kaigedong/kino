import AppKit
import SwiftUI

/// Small in-memory image cache. A photo grid asks for the same thumbnail many
/// times while scrolling; without a cache every re-appearance hits the NAS.
@MainActor
final class Thumbnails {
    static let shared = Thumbnails()

    private let cache = NSCache<NSString, NSImage>()
    private var inFlight: [String: Task<NSImage?, Never>] = [:]

    private init() {
        cache.countLimit = 900
        cache.totalCostLimit = 320 * 1024 * 1024
    }

    func cached(_ path: String) -> NSImage? { cache.object(forKey: path as NSString) }

    func image(_ path: String, client: FnOSClient) async -> NSImage? {
        if let hit = cache.object(forKey: path as NSString) { return hit }
        if let task = inFlight[path] { return await task.value }

        let task = Task<NSImage?, Never> { [cache] in
            guard let data = try? await client.imageData(path) else { return nil }
            guard let img = NSImage(data: data) else { return nil }
            cache.setObject(img, forKey: path as NSString, cost: data.count)
            return img
        }
        inFlight[path] = task
        let result = await task.value
        inFlight[path] = nil
        return result
    }
}

/// A thumbnail that fades in when it arrives and never swaps the layout while
/// loading — a grid that jumps is worse than a grid that arrives late.
struct Thumbnail: View {
    let path: String?
    let client: FnOSClient?
    var contentMode: ContentMode = .fill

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
        .task(id: path) {
            guard let path, let client else { return }
            if let hit = Thumbnails.shared.cached(path) { image = hit; return }
            let loaded = await Thumbnails.shared.image(path, client: client)
            if let loaded { image = loaded } else { failed = true }
        }
    }
}

import CoreImage
import Observation
import SwiftUI
import UIKit

/// The photograph the highlight is resting on.
///
/// A photograph grid is the only thing that writes this, and it never writes nil:
/// a person who moves the highlight off the pictures and onto the tab bar has not
/// stopped looking at that photograph, and a backdrop that snapped back to black
/// the moment the highlight left the grid would be a screen that flickers black
/// every time a person reaches for another tab. The last picture stays until the
/// next one is focused.
@MainActor
@Observable
final class FocusAmbience {

    var photo: Photo?

    /// True while the screen showing is a page to read rather than a wall of
    /// pictures, which is 设置 and nothing else.
    ///
    /// The backdrop stops drawing the photograph under that tab. 设置 is where a
    /// person reads values, and a page of rows tinted with whichever picture the
    /// highlight last touched reads as a dirty screen rather than as a photograph
    /// continuing past its frame. The photograph is kept, not dropped: closing
    /// 设置 puts the same colour back without a reload.
    var suppressed = false

    /// What to fetch renditions with. `RootView` writes it once the library is
    /// ready — the backdrop cannot be handed a client at init time because the
    /// session is what the store is still fetching then.
    var client: FnOSClient?

    func focus(_ photo: Photo) {
        self.photo = photo
    }
}

/// Blurred backdrops, one per photograph and blur strength.
///
/// SwiftUI's `.blur` re-runs on every frame the layer is drawn for, and the
/// backdrop is redrawn while a highlight moves: a full-screen gaussian at radius
/// 90, sixty times a second, is the stutter this cache exists to prevent. The
/// blur is made once with Core Image, off the main actor, and what is drawn is a
/// plain `UIImage`.
///
/// Keyed by path *and* strength so 设置 → 模糊强度 can be changed without
/// throwing away work, and bounded because a blurred 960pt backdrop is 2 MB and
/// the TV has better uses for memory than every photograph a person ever saw.
@MainActor
final class AmbientBlurStore {
    static let shared = AmbientBlurStore()

    private var cache: [String: UIImage] = [:]
    /// Insertion order, oldest first: enough of an LRU for a grid a person walks
    /// along in one direction.
    private var order: [String] = []
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    /// Twelve backdrops is the one on screen, the one before it and the ones a
    /// few arrow presses ahead.
    private static let limit = 12

    /// Blurring a full-size rendition costs more than the backdrop is worth: the
    /// result is a wash of colour on a 1080p screen, so it is made at 960 on the
    /// long side and drawn at twice that. The radius is scaled with it, so 轻/中/强
    /// look the same at either size.
    private nonisolated static let workingSide: CGFloat = 960

    /// One context for the app: creating one per blur throws away its render
    /// pipeline and its GPU resources every time.
    private nonisolated static let context = CIContext(options: [.useSoftwareRenderer: false])

    func blurred(path: String, radius: Double, client: FnOSClient) async -> UIImage? {
        let key = "\(path)#\(Int(radius))"
        if let hit = cache[key] { return hit }
        // The grid can ask for the same photograph twice in one pass — a focus
        // move that lands back on the tile it came from — and the viewer asks for
        // the one the grid already blurred.
        if let running = inFlight[key] { return await running.value }

        let task = Task { () -> UIImage? in
            guard let source = await RemoteImages.shared.image(path, client: client) else {
                return nil
            }
            let made = await Task.detached(priority: .userInitiated) {
                Self.render(source, radius: radius)
            }.value
            if let made { cache[key] = made; remember(key) }
            return made
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }

    /// 设置 → 加载 → 清除图片缓存 throws away the pictures the blurred backdrops
    /// were made from, so it has to throw these away too or a person who pressed
    /// it would still be looking at something the app claims to have dropped.
    func clear() {
        cache.removeAll()
        order.removeAll()
    }

    private func remember(_ key: String) {
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > Self.limit {
            cache[order.removeFirst()] = nil
        }
    }

    /// The blur itself. Deliberately `nonisolated`: the gaussian is cheap — 0.3 to
    /// 0.9 ms for a 960-point working image, measured on this machine — but the
    /// decode in front of it is not, and neither belongs on the actor that is
    /// drawing a focus animation.
    private nonisolated static func render(_ image: UIImage, radius: Double) -> UIImage? {
        guard let source = CIImage(image: image) else { return nil }
        let extent = source.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let scale = min(1, workingSide / max(extent.width, extent.height))
        let scaled = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        // 饱和度 1.15: a blurred wash averages towards grey, and the point of this
        // layer is that the sides of an upright photograph carry its own colour.
        let coloured = scaled.applyingFilter("CIColorControls",
                                             parameters: [kCIInputSaturationKey: 1.15])
        // Clamped first, or the gaussian would average the transparent void past
        // the picture's edge and draw a dark rim around the screen.
        let blurred = coloured.clampedToExtent()
            .applyingFilter("CIGaussianBlur",
                            parameters: [kCIInputRadiusKey: radius * Double(scale)])
            .cropped(to: scaled.extent)
        guard let cgImage = context.createCGImage(blurred, from: scaled.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

/// The layer behind everything: the focused photograph, blurred, filling the
/// screen.
///
/// Two reasons this is not black. A photograph is not the shape of a television,
/// so an upright one is either cropped or pillarboxed; black bars beside it read
/// as a picture that failed to load, while the same picture washed out to its own
/// colours reads as the picture continuing past the frame. And a library is a
/// wall of pictures, not a spreadsheet on a dark page — the colour of the one
/// under the highlight is what makes the grid feel like it is about photographs.
///
/// `RootView` draws it under the whole app; the viewer draws its own with the
/// photograph it has walked to, because the viewer steps through pictures the
/// grid's highlight never touched.
struct AmbientBackdrop: View {
    /// Set by the viewer, which owns the photograph it is showing. Nil follows
    /// `FocusAmbience` — what the grid's highlight is on.
    var photo: Photo?

    @Environment(AppSettings.self) private var settings
    @Environment(FocusAmbience.self) private var ambience

    /// The blurred picture on screen and which photograph it was made from. Kept
    /// apart from `ambience.photo` on purpose: a focus move starts loading, and
    /// the backdrop should keep showing the previous colour until the next one is
    /// ready rather than blink through the bare gradient.
    @State private var shown: UIImage?
    @State private var shownKey: String?

    /// A blurred backdrop is a photograph magnified: at 1.0 the blur's own soft
    /// edge shows at the screen's border on some renditions.
    private static let zoom: CGFloat = 1.2

    /// 交叉淡入 0.5s.
    private static let crossfade: Animation = .easeInOut(duration: 0.5)

    private var source: Photo? { photo ?? ambience.photo }

    /// A viewer hands this view its own photograph, and a viewer is never a page
    /// to read — so the suppression only reaches the app-wide backdrop, the one
    /// that follows `FocusAmbience`.
    private var suppressed: Bool { photo == nil && ambience.suppressed }

    /// What the backdrop should be showing, or nil when it should not be showing
    /// anything (设置 → 外观 → 沉浸背景 is off, 设置 is on screen, or there is no
    /// photograph yet).
    private var wanted: (key: String, path: String, radius: Double)? {
        guard !suppressed,
              settings.immersiveBackdrop,
              let source, let client = ambience.client else { return nil }
        // The `m` rendition: sharp enough that a radius-30 blur is a colour and
        // not a mosaic, and small enough that it arrives in one LAN round trip.
        // Shared albums ship no `additional` block, hence the fallbacks.
        let path = source.thumbPath(.m, client)
            ?? source.thumbPath(.s, client)
            ?? source.originalPath(client)
        let radius = settings.blurStrength.radius
        return ("\(path)#\(Int(radius))", path, radius)
    }

    var body: some View {
        ZStack {
            if settings.immersiveBackdrop {
                ambient
            } else {
                // Off is the app as it was before this feature: a black canvas.
                Color.black
            }
        }
        .ignoresSafeArea()
        // Keyed on the rendering, not the photograph: changing 模糊强度 has to
        // make a new one, and walking back onto a photograph the viewer left must
        // be the cache hit the store already has.
        .task(id: wanted?.key) { await load() }
    }

    /// The gradient base, the blurred picture, the wash over it.
    private var ambient: some View {
        ZStack {
            // Behind the picture, and what a person sees before the first one is
            // focused. Not black: an empty backdrop that is the same colour as a
            // failed picture is a screen that looks broken.
            neutral

            if let shown {
                // The picture rides in an overlay on a clear rectangle rather
                // than being the backdrop's own body. An aspect-filled image
                // reports the size it would like to be, and as a ZStack child
                // that size grew the window's root stack — which pushed the
                // timeline's ScrollView down by half the difference and took the
                // tab bar with it. An overlay is proposed the parent's size and
                // cannot grow it.
                Color.clear
                    .overlay {
                        Image(uiImage: shown)
                            .resizable()
                            .scaledToFill()
                            .scaleEffect(Self.zoom)
                    }
                    .clipped()
                    // 上方压一层黑: a grid of tiles and a viewer's chrome are
                    // both drawn over this, and a bright photograph left
                    // undimmed turns white text into a guess. Lighter at the
                    // top, where the tab bar sits, heavier at the bottom.
                    .overlay {
                        LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.55)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    // The identity is the rendering: a new one fades in over the
                    // old, which is what makes a focus move a dissolve instead of
                    // a cut.
                    .id(shownKey)
                    .transition(.opacity)
                    // Faded rather than removed: `shown` is still the rendering
                    // for the photograph the grid is on, so coming back from
                    // 设置 is the same image fading in again, not a refetch.
                    .opacity(suppressed ? 0 : 1)
            }
        }
        .animation(Self.crossfade, value: shownKey)
        .animation(Self.crossfade, value: suppressed)
    }

    /// The underneath, on its own: 设置 gets this and nothing else, so the page
    /// keeps one colour no matter which photograph was focused last. #1A1F27 at
    /// its middle, the same deep blue-grey the gradient has always been — not
    /// black, which is the one colour this app's canvas deliberately is not.
    private var neutral: some View {
        LinearGradient(colors: [Color(red: 0.07, green: 0.09, blue: 0.12),
                                Color(red: 0.13, green: 0.16, blue: 0.21)],
                       startPoint: .top, endPoint: .bottom)
    }

    private func load() async {
        guard let wanted else { return }
        // A person holding ← walks the highlight along a row in about a hundred
        // milliseconds a tile. Without this pause every tile on the way is
        // fetched and blurred for a backdrop that is replaced before it is drawn;
        // nothing is lost by it, because a single press waits 90 ms.
        try? await Task.sleep(nanoseconds: 90_000_000)
        guard !Task.isCancelled, let client = ambience.client else { return }
        guard let image = await AmbientBlurStore.shared.blurred(path: wanted.path,
                                                               radius: wanted.radius,
                                                               client: client) else { return }
        // The highlight moved while this was being made; the next request is
        // already on its way and this one must not be the thing that lands last.
        guard !Task.isCancelled else { return }
        shown = image
        shownKey = wanted.key
    }
}

import Foundation
import Observation

/// The handful of decisions a person is allowed to make.
///
/// Everything here was a constant before this file existed, and every default is
/// that constant, so a build whose owner never opens 设置 behaves like the build
/// that had no settings screen at all. Two exceptions are deliberate and are
/// written down where they live: the position counter starts always-on and the
/// immersive backdrop starts on, both of which are the behaviour that was asked
/// for, not the one that shipped.
///
/// Where it is stored: `UserDefaults`. A sideloaded tvOS build loses its container
/// on the next install — `SessionVault` keeps the password in the keychain for
/// exactly that reason — but this screen only promises to survive a relaunch, and
/// `UserDefaults` does. None of these values is a secret, so nothing here belongs
/// in the keychain.
@MainActor
@Observable
final class AppSettings {

    /// 位置计数. `always` keeps the counter on screen; `fade` is the two-second
    /// fade the viewer had before this setting existed.
    enum CounterMode: String, CaseIterable, Identifiable {
        case always, fade

        var id: String { rawValue }

        var title: String {
            switch self {
            case .always: return "常显"
            case .fade: return "自动淡出"
            }
        }
    }

    /// 轮播画面. `fit` shows the whole photograph and lives with black pillars
    /// beside an upright one; `fill` covers the screen and crops.
    enum CarouselFit: String, CaseIterable, Identifiable {
        case fit, fill

        var id: String { rawValue }

        var title: String {
            switch self {
            case .fit: return "完整"
            case .fill: return "填满"
            }
        }
    }

    /// 模糊强度 — how heavy the layer behind the pictures is.
    ///
    /// The stored value is the name, and the number it means is here, so 设置's
    /// three words and the backdrop's three radii cannot disagree.
    enum BlurStrength: String, CaseIterable, Identifiable {
        case light, medium, strong

        var id: String { rawValue }

        var title: String {
            switch self {
            case .light: return "轻"
            case .medium: return "中"
            case .strong: return "强"
            }
        }

        /// A blur radius at the width the backdrop is drawn for.
        var radius: Double {
            switch self {
            case .light: return 30
            case .medium: return 60
            case .strong: return 90
            }
        }
    }

    /// What the pickers offer. The model owns the list so the screen's options and
    /// the value that gets stored cannot drift apart.
    static let columnChoices = [4, 5, 6, 7]
    /// ← → in a video: 5 is the frame-by-frame-ish nudge someone wants on a
    /// clip that is mostly still, 30 the jump over a talking head.
    static let seekChoices = [5, 10, 30]
    static let idleChoices = [3, 5, 10]
    /// How long one slideshow frame stays. The shipped value was a constant nine
    /// seconds and it read as long on a photograph the person had already seen.
    static let slideChoices = [4, 6, 8, 10, 15]

    // Reading happened in `init`, so the observers below never fire for a value
    // that came out of the defaults: a property set inside its own initializer
    // does not call `didSet`, which is what keeps a launch from writing the
    // defaults back over themselves.
    var columns: Int {
        didSet { defaults.set(columns, forKey: Key.columns) }
    }

    var counterMode: CounterMode {
        didSet { defaults.set(counterMode.rawValue, forKey: Key.counterMode) }
    }

    /// How far ← → jump in a video whose bar is open.
    var seekStep: Int {
        didSet { defaults.set(seekStep, forKey: Key.seekStep) }
    }

    /// 幻灯片: how many seconds one slideshow frame stays on screen. The deck
    /// picks the next photograph while the previous one is showing, so this is
    /// the time a person actually gets to look at it.
    var carouselSlideSeconds: Int {
        didSet { defaults.set(carouselSlideSeconds, forKey: Key.carouselSlideSeconds) }
    }

    var autoplayVideo: Bool {
        didSet { defaults.set(autoplayVideo, forKey: Key.autoplayVideo) }
    }

    var autoplayLive: Bool {
        didSet { defaults.set(autoplayLive, forKey: Key.autoplayLive) }
    }

    var carouselEnabled: Bool {
        didSet { defaults.set(carouselEnabled, forKey: Key.carouselEnabled) }
    }

    var carouselIdleMinutes: Int {
        didSet { defaults.set(carouselIdleMinutes, forKey: Key.carouselIdleMinutes) }
    }

    /// Which pool the slideshow draws from. 全部 stays the day-by-day walk of
    /// the timeline; the rest fetch one run and sample it, and 场景/人物/相册
    /// take the object from `carouselPick`.
    var carouselSource: CarouselSourceKind {
        didSet { defaults.set(carouselSource.rawValue, forKey: Key.carouselSource) }
    }

    /// 具体对象: the scene, person or album `carouselSource` names. Nil for the
    /// four sources that do not need one, and nil again while a 场景 → 人物
    /// switch is waiting for its own answer.
    ///
    /// Storage is three strings, through `CarouselPick.store` — one owner of the
    /// keys, so the settings screen, the launch path and the slideshow cannot
    /// read different records.
    var carouselPick: CarouselPick? {
        didSet {
            if let carouselPick {
                carouselPick.store(in: defaults)
            } else {
                CarouselPick.erase(from: defaults)
            }
        }
    }

    var carouselPrefersLandscape: Bool {
        didSet { defaults.set(carouselPrefersLandscape, forKey: Key.carouselPrefersLandscape) }
    }

    var carouselFit: CarouselFit {
        didSet { defaults.set(carouselFit.rawValue, forKey: Key.carouselFit) }
    }

    /// The focused photograph blurred behind the grid and the viewer. Off is the
    /// black canvas this app had before `AmbientBackdrop` existed.
    var immersiveBackdrop: Bool {
        didSet { defaults.set(immersiveBackdrop, forKey: Key.immersiveBackdrop) }
    }

    var blurStrength: BlurStrength {
        didSet { defaults.set(blurStrength.rawValue, forKey: Key.blurStrength) }
    }

    /// Load a tile's original from the NAS when the highlight lands on it, so the
    /// viewer opens on a warm picture. Off means the original is fetched when it
    /// is actually opened, which is slower but quieter on the NAS.
    var prefetchOriginals: Bool {
        didSet { defaults.set(prefetchOriginals, forKey: Key.prefetchOriginals) }
    }

    private let defaults: UserDefaults

    private enum Key {
        static let columns = "settings.columns"
        static let counterMode = "settings.counter"
        static let seekStep = "settings.seek"
        static let carouselSlideSeconds = "settings.carouselSlide"
        static let autoplayVideo = "settings.autoplayVideo"
        static let autoplayLive = "settings.autoplayLive"
        static let carouselEnabled = "settings.carousel"
        static let carouselIdleMinutes = "settings.carouselIdle"
        static let carouselSource = "settings.carouselSource"
        static let carouselPrefersLandscape = "settings.carouselLandscape"
        static let carouselFit = "settings.carouselFit"
        static let immersiveBackdrop = "settings.immersive"
        static let blurStrength = "settings.blurStrength"
        static let prefetchOriginals = "settings.prefetch"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        // A stored value that is no longer one of the choices — an older build's,
        // or one written by hand — falls back to the nearest legal value instead
        // of producing a grid with nine columns.
        columns = Self.nearest(defaults.object(forKey: Key.columns) as? Int,
                               in: Self.columnChoices, fallback: 6)
        // Read from the raw string, not `integer(forKey:)`: an absent key is 0,
        // and 0 is not a mode.
        counterMode = (defaults.string(forKey: Key.counterMode)
                        .flatMap(CounterMode.init(rawValue:))) ?? .always
        seekStep = Self.nearest(defaults.object(forKey: Key.seekStep) as? Int,
                                in: Self.seekChoices, fallback: 10)
        carouselSlideSeconds =
            Self.nearest(defaults.object(forKey: Key.carouselSlideSeconds) as? Int,
                         in: Self.slideChoices, fallback: 6)

        // `object(forKey:) as? Bool` rather than `bool(forKey:)`, for the same
        // reason: absent must read as the default, not as false.
        autoplayVideo = (defaults.object(forKey: Key.autoplayVideo) as? Bool) ?? true
        autoplayLive = (defaults.object(forKey: Key.autoplayLive) as? Bool) ?? true

        carouselEnabled = (defaults.object(forKey: Key.carouselEnabled) as? Bool) ?? true
        carouselIdleMinutes = Self.nearest(defaults.object(forKey: Key.carouselIdleMinutes) as? Int,
                                           in: Self.idleChoices, fallback: 5)
        // A value this build no longer knows — an older build's, or one written
        // by hand — falls back to 全部, which is the source every build has had.
        let source = (defaults.string(forKey: Key.carouselSource)
                        .flatMap(CarouselSourceKind.init(rawValue:))) ?? .all
        carouselSource = source
        // A pick that belongs to another kind is what a half-finished switch
        // leaves behind. It is dropped rather than corrected, so the settings
        // screen asks for the object instead of the slideshow showing the wrong
        // one.
        carouselPick = CarouselPick.stored(in: defaults)
            .flatMap { $0.kind == source && source.needsPick ? $0 : nil }
        carouselPrefersLandscape =
            (defaults.object(forKey: Key.carouselPrefersLandscape) as? Bool) ?? true
        carouselFit = (defaults.string(forKey: Key.carouselFit)
                        .flatMap(CarouselFit.init(rawValue:))) ?? .fit
        // On by default for the same reason as the counter: it is what was asked
        // for, not the plain black canvas it replaced. 中 is a blur that reads as
        // colour without turning the sides of a picture into a smear.
        immersiveBackdrop = (defaults.object(forKey: Key.immersiveBackdrop) as? Bool) ?? true
        blurStrength = (defaults.string(forKey: Key.blurStrength)
                        .flatMap(BlurStrength.init(rawValue:))) ?? .medium
        prefetchOriginals = (defaults.object(forKey: Key.prefetchOriginals) as? Bool) ?? true
    }

    /// The closest legal value, so a stale or hand-written number still yields a
    /// sane screen.
    private static func nearest(_ stored: Int?, in choices: [Int], fallback: Int) -> Int {
        guard let stored else { return fallback }
        return choices.min(by: { abs($0 - stored) < abs($1 - stored) }) ?? fallback
    }
}

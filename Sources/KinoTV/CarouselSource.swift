import Foundation

/// Which photographs the slideshow shows: 设置 → 轮播 → 来源.
///
/// Seven pools a person would rather watch on a TV than in a grid: everything,
/// the photographs they kept, the clips, the live photos, and one scene, one
/// person, one album by name. The pool is a parameter of the one slideshow
/// instead of seven screens, so the sampling, the landscape preference and
/// 画面 完整/填满 keep working on each.
///
/// Four of them are a filter the server already understands. 场景/人物/相册 name
/// an object instead, so they need a second answer — `CarouselPick`, the scene,
/// the person, the album — and they fetch through the endpoint that object lives
/// on rather than a filter:
///
/// - 场景 is `magic-search/do`. A scene was never a filter: the web app sends
///   the category name as a keyword, which is why `gallery/getList` has nothing
///   to offer for it.
/// - 人物 is `ai-person/photoLibrary/list`.
/// - 相册 is `album/baby/getList`, the only endpoint that really scopes to one
///   album. `gallery/getList?album_id=N` answers with the whole library.
///
/// 全部 is neither: it is a day-by-day walk of the timeline, which only
/// `TimelineStore` can do.
enum CarouselSourceKind: String, CaseIterable, Identifiable {
    case all
    case favorites
    case videos
    case live
    case scene
    case person
    case album

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .favorites: return "收藏"
        case .videos: return "视频"
        case .live: return "实况"
        case .scene: return "场景"
        case .person: return "人物"
        case .album: return "相册"
        }
    }

    /// Whether this source names one object rather than filtering the library.
    /// The 设置 row for 具体对象 exists exactly for these three, and a source
    /// without a pick has nothing to show — an empty slideshow, not 全部.
    var needsPick: Bool {
        switch self {
        case .scene, .person, .album: return true
        case .all, .favorites, .videos, .live: return false
        }
    }

    /// The run this source shows, in the form `TimelineStore.narrowedPhotos`
    /// takes. Nil means either 全部 or one of the picked sources: neither is a
    /// run of the library that a scope and a type can describe.
    ///
    /// 实况 goes through `file_type=live_photo`, which the server does honour:
    /// `media_category/list` reports 243 live photos under category 3 and
    /// `search/results` answers that token with 231 of them, every one carrying
    /// `additional.thumbnail.videoUrl`. Filtering the result again on that field
    /// is therefore a no-op rather than the only way in — the pool is checked
    /// once more in `matches` so a server that stopped filtering would show up as
    /// an empty slideshow instead of a slideshow of stills.
    var run: (scope: PhotoScope, type: PhotoTypeFilter)? {
        switch self {
        case .favorites: return (.favorites, .all)
        case .videos: return (.all, .video)
        case .live: return (.all, .live)
        case .all, .scene, .person, .album: return nil
        }
    }

    /// Whether a photograph in hand really belongs to this pool. Belt and braces
    /// on the pools the server filters, and the only filter 收藏 needs: that one
    /// arrives whole and is already narrowed by `is_collect`.
    ///
    /// The picked pools need no second opinion in the client: the server was
    /// asked for one album, one face, one keyword, and a list that came back
    /// wrong is a bug no chip on this screen could correct.
    func keeps(_ photo: Photo) -> Bool {
        switch self {
        case .all, .scene, .person, .album: return true
        case .favorites: return photo.isFavorite
        case .videos: return photo.isVideo
        case .live: return photo.isLivePhoto
        }
    }

    /// The source in force.
    ///
    /// 设置 → 轮播 → 来源 is the real entry and needs nothing more than a row of
    /// chips over `allCases` that writes `settings.carouselSource`; until it
    /// exists the answer is 全部. The DEBUG switch is the same verification aid
    /// as `KINO_TAB` and `KINO_IDLE`: a headless simulator cannot open a settings
    /// row and steer to a chip, and each pool has to be photographed on its own.
    static var selected: CarouselSourceKind {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["KINO_CAROUSEL_SOURCE"],
           let source = CarouselSourceKind(rawValue: raw) {
            return source
        }
        #endif
        return .all
    }
}

extension DayGroup {
    /// A day the slideshow assembled from a pool of photographs, which carries no
    /// timeline of its own. The label `12月7日 周一` comes out exactly as the one
    /// the timeline heads its days with, because it is the same label.
    init(capturing date: Date) {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        self.init(TimelineDay(year: parts.year ?? 1970,
                              month: parts.month ?? 1,
                              day: parts.day ?? 1,
                              itemCount: nil,
                              babyYear: nil,
                              babyMonth: nil,
                              babyDay: nil))
    }
}

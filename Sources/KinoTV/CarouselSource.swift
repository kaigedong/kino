import Foundation

/// Which photographs the slideshow shows: 设置 → 轮播 → 来源.
///
/// The library holds a few pools a person would rather watch on a TV than in a
/// grid: everything, the photographs they marked, the clips, the live photos.
/// The pool is a parameter of the one slideshow instead of four screens, so the
/// sampling, the landscape preference and 画面 完整/填满 keep working on each.
///
/// Two ways to fetch, because the server has two. `gallery/getList` ignores every
/// filter it is handed except the date window and `is_collect`, and
/// `search/results` is the only endpoint that really narrows. 全部 is neither: it
/// is a day-by-day walk of the timeline, which only `TimelineStore` can do.
enum CarouselSource: String, CaseIterable, Identifiable {
    case all
    case favorites
    case videos
    case live

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .favorites: return "收藏"
        case .videos: return "视频"
        case .live: return "实况"
        }
    }

    /// The run this source shows, in the form `TimelineStore.narrowedPhotos`
    /// takes. Nil is 全部: the whole library, one day at a time.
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
        case .all: return nil
        case .favorites: return (.favorites, .all)
        case .videos: return (.all, .video)
        case .live: return (.all, .live)
        }
    }

    /// Whether a photograph in hand really belongs to this pool. Belt and braces
    /// on the pools the server filters, and the only filter 收藏 needs: that one
    /// arrives whole and is already narrowed by `is_collect`.
    func keeps(_ photo: Photo) -> Bool {
        switch self {
        case .all: return true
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
    static var selected: CarouselSource {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["KINO_CAROUSEL_SOURCE"],
           let source = CarouselSource(rawValue: raw) {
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

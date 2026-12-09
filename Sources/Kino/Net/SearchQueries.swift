import Foundation

/// What a search box found, and which of the two search endpoints refused to
/// answer.
///
/// A source that answered with no rows is not a failure, and a source that did
/// not answer is not "no results". The screen has to tell those apart, so the
/// two are two fields rather than one.
struct SearchOutcome {
    var photos: [Photo] = []
    /// One message per endpoint that threw.
    var failures: [String] = []
}

/// The only endpoint here that actually filters.
///
/// Every filter parameter on `gallery/getList` — `file_type`, `category`,
/// `keyword`, and a dozen spellings tried — is accepted and silently ignored:
/// `code 0`, empty message, and the unfiltered first page back. That is worse
/// than an error, because a naive client reports it as working. Filtering lives
/// on this POST instead.
extension FnOSClient {

    struct SearchFilterSpec {
        let name: String
        let value: String
    }

    func mediaCategories() async throws -> [MediaCategory] {
        let page: MediaCategoryPage = try await get("/p/api/v1/media_category/list")
        return page.list ?? []
    }

    /// `file_type` values the server documents: photo, video, live_photo, gif,
    /// raw, screenshot.
    func search(
        keyword: String = "",
        filters: [SearchFilterSpec] = [],
        antiFilters: [String] = []
    ) async throws -> GalleryPage {
        try await post("/p/api/v2/search/results", json: [
            "keyword": keyword,
            "filters": filters.map { ["filterName": $0.name, "filterValue": $0.value] },
            "antiFilters": antiFilters,
        ])
    }

    /// What one search box can find, over both endpoints that search.
    ///
    /// Neither answers a person's question alone, measured on this server:
    ///
    /// - `search/results` with a `keyword` matches the **file name**.
    ///   「Screenshot」 → 1,428 rows, 「IMG」 → 1,282, 「VID」 → 311, but
    ///   「婚礼」 → 0 and 「猫」 → 0, because no file is called that. (The
    ///   「猫」 check in `tools/verify.swift` compares against the unfiltered
    ///   baseline and an empty list also differs from it, so it passes without
    ///   the search having found anything.)
    /// - `magic-search/do` matches **what the photograph is of**: 「婚礼」 →
    ///   638 rows, 「猫」 → 783, and it is the only path that answers a Chinese
    ///   scene name at all. It is also unreliable: 「蝴蝶」 and 「海边的日落」
    ///   came back `rpc call failed, code=50300` in one run (「蝴蝶」 answered 8
    ///   rows in a later one), so it cannot be the only path either.
    ///
    /// Both are asked at once and merged by id: a person types a file name as
    /// readily as a scene, and a box that answers only one of those is the fake
    /// entry a TV app is not allowed to have.
    func searchEverything(_ keyword: String) async -> SearchOutcome {
        async let named = Self.attempt { try await search(keyword: keyword) }
        async let described = Self.attempt { try await magicSearch(keyword) }
        let (byName, byMeaning) = await (named, described)

        var outcome = SearchOutcome()
        var seen = Set<Int>()
        for result in [byName, byMeaning] {
            switch result {
            case let .success(page):
                for photo in page.list ?? [] where seen.insert(photo.id).inserted {
                    outcome.photos.append(photo)
                }
            case let .failure(error):
                outcome.failures.append(
                    (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
        return outcome
    }

    /// One endpoint's answer, with a throw turned into a value: two searches run
    /// at once and either may fail without taking the other down.
    private static func attempt(
        _ body: () async throws -> GalleryPage
    ) async -> Result<GalleryPage, Error> {
        do {
            return .success(try await body())
        } catch {
            return .failure(error)
        }
    }
}

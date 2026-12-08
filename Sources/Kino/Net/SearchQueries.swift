import Foundation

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
}

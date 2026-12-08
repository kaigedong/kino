import Foundation

/// Album-scoped photo queries, in one place because the obvious endpoint is a
/// trap.
///
/// `gallery/getList?album_id=N` answers `code 0` and returns **the whole
/// library** for an album that belongs to someone else — the parameter is
/// silently dropped rather than refused. Plugging a share into it appears to
/// work and quietly shows every photo the account can see. The endpoint that
/// actually scopes to one album is `/p/api/v1/album/baby/getList`, whose name
/// suggests a growth album but which serves any album id, including one shared
/// by another account.
extension FnOSClient {

    /// A day-grouped index for one album. Returns nil rather than throwing when
    /// the server has no index for this album, which it answers with
    /// `code 400` — the caller then falls back to a flat listing.
    func albumTimeline(albumId: Int) async -> TimelinePage? {
        guard let page: TimelinePage = try? await get(
            "/p/api/v1/album/baby/timeline", [("albumId", "\(albumId)")])
        else { return nil }
        let days = page.list ?? []
        return days.isEmpty ? nil : page
    }

    /// Every photo in one album, paged. The window is deliberately wide: this
    /// endpoint takes a date range, and an album can span years.
    func albumPhotos(albumId: Int, limit: Int = 2000) async throws -> GalleryPage {
        try await get("/p/api/v1/album/baby/getList", [
            ("startTime", "2000:01:01 00:00:00"),
            ("endTime", "2030:12:31 23:59:59"),
            ("albumId", "\(albumId)"),
            ("offset", "0"), ("limit", "\(limit)"),
        ])
    }
}

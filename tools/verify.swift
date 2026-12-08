import Foundation
import AppKit

// Verifies the shipped data layer against a real fnOS server.
//
//   tools/verify.sh <base-url> <cookie-header>
//
// It exercises the same code the app uses: host trust for the self-signed
// certificate, the authx signer, envelope decoding, every model, and a
// thumbnail that has to decode into a real image.

let args = CommandLine.arguments
guard args.count == 3 else {
    print("usage: verify <base-url> <cookie-header>")
    exit(2)
}
let base = URL(string: args[1])!
let client = FnOSClient(base: base, cookie: args[2])

func step(_ name: String, _ body: () async throws -> String) async {
    do { print("  PASS  \(name)  — \(try await body())") }
    catch { print("  FAIL  \(name)  — \(error)") }
}

let sem = DispatchSemaphore(value: 0)
Task {
    await step("user/info") {
        let me: AccountInfo = try await client.userInfo()
        return "\(me.name ?? "?") · admin=\(me.isAdmin ?? false)"
    }

    await step("gallery/timeline") {
        let p: TimelinePage = try await client.galleryTimeline()
        return "\(p.list?.count ?? 0) 天"
    }

    var first: Photo?
    var newest: TimelineDay?
    await step("gallery/getList 某天") {
        let p: TimelinePage = try await client.galleryTimeline()
        guard let day = p.list?.first, let date = day.date else {
            throw FnOSError.server(code: -1, msg: "时间轴为空")
        }
        newest = day
        let page = try await client.gallery(
            from: FnOSDate.startOfDay(date), to: FnOSDate.endOfDay(date))
        let list = page.list ?? []
        first = list.first
        return "\(list.count) 张 · count=\(page.count ?? -1) · 首张 \(first?.width ?? 0)×\(first?.height ?? 0) \(first?.category ?? "")"
    }

    await step("缩略图 → 图像") {
        guard let p = first, let path = p.thumbPath(.s, client) else {
            throw FnOSError.server(code: -1, msg: "没有缩略图路径")
        }
        let data = try await client.imageData(path)
        guard let img = NSImage(data: data), img.size.width > 0 else {
            throw FnOSError.decoding("不是有效图像")
        }
        return "\(data.count) 字节 · \(Int(img.size.width))×\(Int(img.size.height)) · 服务端直给路径=\(p.additional?.thumbnail?.sUrl != nil)"
    }

    await step("album/list") {
        let p: AlbumListPage = try await client.albums()
        let a = p.list ?? []
        return "\(a.count) 个 · 首个 \(a.first?.name ?? "?") (\(a.first?.count ?? 0) 项)"
    }

    await step("ai-person/list") {
        let p: PersonPage = try await client.people()
        let a = p.list ?? []
        return "\(a.count) 人 · 首个 \(a.first?.displayName ?? "?") (\(a.first?.count ?? 0) 张)"
    }

    await step("ai-smart-rec/categories") {
        let p: SmartCategoryPage = try await client.smartCategories("scene")
        let a = p.list ?? []
        return "\(a.count) 个场景 · 首个 \(a.first?.displayName ?? "?") (\(a.first?.count ?? 0) 张)"
    }

    await step("explore/geos") {
        let p: PlacePage = try await client.places()
        let a = p.list ?? []
        return "\(a.count) 个地点 · 首个 \(a.first?.displayName ?? "?") (\(a.first?.count ?? 0) 张)"
    }

    await step("收藏往返（真实写操作）") {
        let page = try await client.gallery(limit: 1)
        guard let p = page.list?.first else { throw FnOSError.server(code: -1, msg: "没有照片") }
        try await client.setFavorite([p.id], on: true)
        let after = try await client.gallery(limit: 5, favoritesOnly: true)
        try await client.setFavorite([p.id], on: false)
        let back = try await client.gallery(limit: 5, favoritesOnly: true)
        return "收藏后 \(after.list?.count ?? 0) 张 → 取消后 \(back.list?.count ?? 0) 张（照片 \(p.id)）"
    }

    await step("AI 搜索 (POST 签名)") {
        let p = try await client.magicSearch("海边的日落")
        return "\(p.list?.count ?? 0) 张 · 返回 code 0"
    }

    await step("收藏 is_collect=1") {
        let p = try await client.gallery(limit: 5, favoritesOnly: true)
        return "\(p.list?.count ?? 0) 张"
    }

    await step("关键词搜索") {
        let p = try await client.gallery(limit: 5, keyword: "猫")
        return "\(p.list?.count ?? 0) 张 (关键词 猫)"
    }

    await step("普通相册照片 album_id") {
        let albums: AlbumListPage = try await client.albums()
        guard let a = albums.list?.first(where: { !$0.isBabyAlbum }) ?? albums.list?.first else {
            throw FnOSError.server(code: -1, msg: "没有相册")
        }
        let p = try await client.gallery(limit: 5, albumId: a.albumId)
        return "\(a.name) → \(p.list?.count ?? 0) 张"
    }

    await step("回收站") {
        let p = try await client.recycleBin(limit: 5)
        return "\(p.list?.count ?? 0) 项"
    }

    await step("share_link/list") {
        let p: ShareLinkPage = try await client.shareLinks()
        let a = p.list ?? []
        return "\(a.count) 条 · 首个 \(a.first?.name ?? "?")"
    }

    await step("album_grant/list_to_me") {
        let p: AlbumListPage = try await client.grants()
        return "\(p.list?.count ?? 0) 个分享"
    }

    sem.signal()
}
sem.wait()

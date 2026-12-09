import Foundation
import AppKit

// Verifies the shipped data layer against a real fnOS server.
//
//   tools/verify.sh <base-url> <cookie-header>
//
// It exercises the same code the app uses: host trust for the self-signed
// certificate, the authx signer, envelope decoding, every model, and a
// thumbnail that has to decode into a real image.
//
// Exits 1 when a check fails. The first version of this file printed FAIL and
// dropped the result, so the process always exited 0 and every "23/23 passed"
// printed over it proved nothing.
//
// Album ids are the one thing that cannot be discovered generically: the
// interesting cases are specific albums in a specific library. They are opt-in,
// so a plain run does not assert that a stranger's album still holds 3392
// photos. Unset means the check is reported as skipped.
//
//   VERIFY_GROWTH_ALBUM=<id>        growth album timeline
//   VERIFY_SHARED_ALBUM=<id>        someone else's shared album
//   VERIFY_SHARED_ALBUM_COUNT=<n>   exact photo count for that album, if known
//   VERIFY_PHOTO_ALBUM=<id>         one of your own ordinary albums

let args = CommandLine.arguments
guard args.count == 3 else {
    print("usage: verify <base-url> <cookie-header>")
    exit(2)
}
let base = URL(string: args[1])!
let client = FnOSClient(base: base, cookie: args[2])

/// An album id from the environment. A malformed value is a broken invocation,
/// not a check that quietly disappeared, so it stops the run.
func albumId(_ key: String) -> Int? {
    guard let raw = ProcessInfo.processInfo.environment[key], !raw.isEmpty else { return nil }
    guard let id = Int(raw), id > 0 else {
        print("\(key)=\(raw) is not a positive album id")
        exit(2)
    }
    return id
}

let growthAlbum = albumId("VERIFY_GROWTH_ALBUM")
let sharedAlbum = albumId("VERIFY_SHARED_ALBUM")
let sharedAlbumCount = albumId("VERIFY_SHARED_ALBUM_COUNT")
let photoAlbum = albumId("VERIFY_PHOTO_ALBUM")

var passed = 0
var failed = 0
var skipped = 0

func step(_ name: String, _ body: () async throws -> String) async {
    do {
        print("  PASS  \(name)  — \(try await body())")
        passed += 1
    } catch {
        print("  FAIL  \(name)  — \(error)")
        failed += 1
    }
}

/// A check that needs a real album id from the caller. Reported, not hidden: a
/// run that silently drops checks reads exactly like a run that passed.
func skip(_ name: String, _ why: String) {
    print("  SKIP  \(name)  — \(why)")
    skipped += 1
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
    await step("gallery/getList 某天") {
        let p: TimelinePage = try await client.galleryTimeline()
        guard let day = p.list?.first, let date = day.date else {
            throw FnOSError.server(code: -1, msg: "时间轴为空")
        }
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

    await step("关键词搜索（必须真的过滤，不能只比条数）") {
        let base = try await client.gallery(limit: 6)
        let hit = try await client.search(keyword: "猫")
        let baseIds = (base.list ?? []).map(\.id)
        let hitIds = (hit.list ?? []).map(\.id)
        // Comparing counts would have passed while the parameter was ignored;
        // the earlier version of this check did exactly that.
        guard hitIds != baseIds else {
            throw FnOSError.server(code: -1, msg: "结果与未过滤基线相同，搜索没有生效")
        }
        return "\(hitIds.count) 张，与基线不同"
    }

    await step("媒体类型列表") {
        let cats = try await client.mediaCategories()
        let names = cats.map { "\($0.displayName)\($0.count)" }.joined(separator: " ")
        return "\(cats.count) 类 · \(names)"
    }

    await step("智能分类：分类名当作 AI 关键词取照片") {
        let page: SmartCategoryPage = try await client.smartCategories("scene")
        guard let first = (page.list ?? []).first else {
            throw FnOSError.server(code: -1, msg: "没有场景分类")
        }
        let photos = try await client.magicSearch(first.displayName)
        let list = photos.list ?? []
        guard !list.isEmpty else {
            throw FnOSError.server(code: -1, msg: "AI 搜索没有返回照片")
        }
        let allHaveThumbs = list.allSatisfy { $0.additional?.thumbnail?.sUrl != nil }
        return "「\(first.displayName)」→ \(list.count) 张 · 全部有缩略图=\(allHaveThumbs)"
    }

    await step("媒体类型筛选 file_type=video") {
        let video = try await client.search(filters: [.init(name: "file_type", value: "video")])
        let list = video.list ?? []
        let allVideo = list.allSatisfy { $0.isVideo }
        return "\(list.count) 个，全部是视频=\(allVideo)"
    }

    await step("普通相册照片（必须真按相册过滤）") {
        let albums: AlbumListPage = try await client.albums()
        guard let a = albums.list?.first(where: { !$0.isBabyAlbum }) else {
            throw FnOSError.server(code: -1, msg: "没有普通相册")
        }
        let base = try await client.gallery(limit: 8)
        let page = try await client.albumPhotos(albumId: a.albumId, limit: 8)
        let baseIds = Set((base.list ?? []).map(\.id))
        let ids = (page.list ?? []).map(\.id)
        guard ids.contains(where: { !baseIds.contains($0) }) || ids.count != (base.list ?? []).count else {
            throw FnOSError.server(code: -1, msg: "与整库首屏相同，album_id 可能被忽略")
        }
        return "\(a.name) → \(ids.count) 张，与整库首屏不同"
    }

    await step("回收站") {
        let p = try await client.recycleBin(limit: 5)
        return "\(p.list?.count ?? 0) 项"
    }

    if let growthAlbum {
        await step("相册：时间轴（成长相册 \(growthAlbum)）") {
            guard let page = await client.albumTimeline(albumId: growthAlbum) else {
                throw FnOSError.server(code: -1, msg: "没有时间轴")
            }
            let days = page.list ?? []
            guard !days.isEmpty else { throw FnOSError.server(code: -1, msg: "时间轴为空") }
            return "\(days.count) 天 · 首日年龄 \(days.first?.ageLabel ?? "-")"
        }
    } else {
        skip("相册：时间轴（成长相册）", "未设 VERIFY_GROWTH_ALBUM")
    }

    if let sharedAlbum {
        await step("相册：时间轴（他人的共享相册 \(sharedAlbum)）") {
            guard let page = await client.albumTimeline(albumId: sharedAlbum) else {
                throw FnOSError.server(code: -1, msg: "没有时间轴")
            }
            return "\(page.list?.count ?? 0) 天"
        }

        let expectation = sharedAlbumCount.map { "应为他人的 \($0) 张" } ?? "不能是整库"
        await step("相册：照片（共享相册 \(sharedAlbum) \(expectation)）") {
            let page = try await client.albumPhotos(albumId: sharedAlbum, limit: 4000)
            let list = page.list ?? []
            guard !list.isEmpty else { throw FnOSError.server(code: -1, msg: "共享相册返回空") }
            // The bug this covers: `gallery/getList?album_id=` ignores the id and
            // answers with the whole library, so an album that comes back
            // identical to the library's first page is that bug.
            let baseIds = Set((try await client.gallery(limit: 8).list ?? []).map(\.id))
            let ids = list.map(\.id)
            guard ids.contains(where: { !baseIds.contains($0) }) else {
                throw FnOSError.server(code: -1, msg: "与整库首屏相同，album_id 可能被忽略")
            }
            guard Set(ids).count == ids.count else {
                throw FnOSError.server(code: -1, msg: "有重复 id")
            }
            if let sharedAlbumCount, list.count != sharedAlbumCount {
                throw FnOSError.server(code: -1, msg: "应为 \(sharedAlbumCount) 张，实际 \(list.count) 张")
            }
            return "\(list.count) 张 · \(Set(ids).count) 个不同 id · 首张 \(ids.first ?? -1) · 有缩略图字段=\(list.first?.additional?.thumbnail?.sUrl != nil)"
        }
    } else {
        skip("相册：时间轴（他人的共享相册）", "未设 VERIFY_SHARED_ALBUM")
        skip("相册：照片（共享相册不是整库）", "未设 VERIFY_SHARED_ALBUM")
    }

    if let photoAlbum {
        await step("相册：照片（自己的普通相册 \(photoAlbum)）") {
            let page = try await client.albumPhotos(albumId: photoAlbum, limit: 10)
            return "\(page.list?.count ?? 0) 张"
        }
    } else {
        skip("相册：照片（自己的普通相册）", "未设 VERIFY_PHOTO_ALBUM")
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

print("\n\(passed + failed + skipped) 项：\(passed) passed / \(failed) failed / \(skipped) skipped")
// A run that counted nothing is not a passing run either, so an empty harness
// cannot go green that way.
if failed > 0 || passed == 0 { exit(1) }

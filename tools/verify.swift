import Foundation
import AppKit

// Verifies the shipped data layer against a real fnOS server. Run with
// tools/verify.sh <base> <cookieName> <cookieValue>.
//
// It exercises the same code the app uses: host trust for the self-signed
// certificate, the authx signer, envelope decoding, model decoding, and a
// thumbnail download that has to produce a real image.

let args = CommandLine.arguments
guard args.count == 4 else {
    print("usage: verify <base-url> <cookie-name> <cookie-value>")
    exit(2)
}
let base = URL(string: args[1])!
let client = FnOSClient(base: base, token: args[3], cookieName: args[2])

func step(_ name: String, _ body: () async throws -> String) async {
    do {
        let note = try await body()
        print("  PASS  \(name)  — \(note)")
    } catch {
        print("  FAIL  \(name)  — \(error)")
    }
}

let sem = DispatchSemaphore(value: 0)
Task {
    let SID = "579144fcb339482792"

    await step("base 分享信息") {
        struct Base: Decodable { let name: String?; let albumId: Int?; let photoCount: Int?; let videoCount: Int? }
        let b: Base = try await client.get("/s/\(SID)/busapi/base")
        return "\(b.name ?? "?") · \(b.photoCount ?? 0) 照片 / \(b.videoCount ?? 0) 视频"
    }

    await step("成长时间轴") {
        let p: TimelinePage = try await client.get("/s/\(SID)/busapi/p/api/v1/album/baby/timeline", [("albumId", "21")])
        let days = p.list ?? []
        let ages = days.compactMap(\.ageLabel).prefix(3).joined(separator: ", ")
        return "\(days.count) 天 · 年龄样本 \(ages)"
    }

    var firstPhoto: Photo?
    await step("某天照片列表") {
        let p: GalleryPage = try await client.get("/s/\(SID)/busapi/p/api/v1/album/baby/getList", [
            ("startTime", "2026:12:06 00:00:00"), ("endTime", "2026:12:06 23:59:59"),
            ("albumId", "21"),
        ])
        let list = p.list ?? []
        firstPhoto = list.first
        guard let f = list.first else { throw FnOSError.server(code: -1, msg: "没有照片") }
        return "\(list.count) 张 · 首张 \(f.width ?? 0)×\(f.height ?? 0) \(f.fileType ?? "")"
    }

    await step("缩略图下载并解码为图像") {
        guard let p = firstPhoto, let path = client.thumbPath(p, .s) else {
            throw FnOSError.server(code: -1, msg: "没有可用的缩略图路径")
        }
        let data = try await client.imageData(path)
        guard let img = NSImage(data: data), img.size.width > 0 else {
            throw FnOSError.decoding("不是有效图像")
        }
        return "\(data.count) 字节 · \(Int(img.size.width))×\(Int(img.size.height))"
    }

    sem.signal()
}
sem.wait()

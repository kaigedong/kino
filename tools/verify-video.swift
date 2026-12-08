import AVFoundation
import Foundation

// Proves the video path end to end against the live server: the resource loader
// must be able to hand AVFoundation playable bytes through the host-trusting
// session, which a plain AVURLAsset could not.
//
//   tools/verify-video.sh <base-url> <cookie-header>

let args = CommandLine.arguments
guard args.count == 3 else { print("usage: verify-video <base-url> <cookie-header>"); exit(2) }
let client = FnOSClient(base: URL(string: args[1])!, cookie: args[2])

Task {
    do {
        // Smallest video on the first page: a 200 MB non-faststart file needs
        // its whole payload read before the duration resolves, which measures
        // the network rather than the playback path.
        let samples = try await withThrowingTaskGroup(of: GalleryPage.self) { group -> [GalleryPage] in
            for day in [(0, 1), (1, 2), (2, 3)] {
                _ = day
            }
            return []
        }
        _ = samples
        var pool: [Photo] = []
        for offset in [0, 100, 200] {
            let page = try await client.gallery(limit: 100, offset: offset)
            pool.append(contentsOf: (page.list ?? []).filter { $0.isVideo })
        }
        guard let video = pool.min(by: { ($0.fileSize ?? .max) < ($1.fileSize ?? .max) }) else {
            print("  SKIP  没有找到视频"); exit(0)
        }
        let path = video.videoPath(client)
        print("  video id=\(video.id) path=\(path)")

        let probe = try await client.streamRange(path: path, offset: 0, length: 1)
        print("  PASS  range 探测: total=\(probe.total) type=\(probe.contentType ?? "?")")

        let proxy = StreamProxy(client: client)
        guard proxy.start(), let url = proxy.url(for: path) else {
            print("  FAIL  代理无法启动"); exit(1)
        }
        print("  PASS  代理监听 127.0.0.1:\(proxy.port)")

        // Isolate the proxy from AVFoundation: if a plain HTTP client cannot get
        // bytes out of it, the player never will.
        var probeReq = URLRequest(url: url)
        probeReq.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        do {
            let (d, r) = try await URLSession.shared.data(for: probeReq)
            let http = r as? HTTPURLResponse
            print("  \((http?.statusCode ?? -1) == 206 ? "PASS" : "FAIL")  代理直连: status=\(http?.statusCode ?? -1) bytes=\(d.count) range=\(http?.value(forHTTPHeaderField: "Content-Range") ?? "?")")
        } catch {
            print("  FAIL  代理直连: \(error)")
        }
        let asset = AVURLAsset(url: url)
        let playable = try await asset.load(.isPlayable)
        let duration = try await asset.load(.duration)
        print("  \(playable ? "PASS" : "FAIL")  isPlayable=\(playable) duration=\(String(format: "%.1f", duration.seconds))s")

        let item = AVPlayerItem(asset: asset)
        // An item with no player attached is never prepared: AVFoundation only
        // starts loading once something is going to use it, so a bare item sits
        // at `.unknown` forever and the wait below can only time out.
        let player = AVPlayer(playerItem: item)
        player.play()
        let ready = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            var seen = false
            let obs = item.observe(\.status, options: [.initial, .new]) { it, _ in
                if it.status == .readyToPlay, !seen { seen = true; c.resume(returning: true) }
                if it.status == .failed, !seen { seen = true; c.resume(returning: false) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
                if !seen { seen = true; obs.invalidate(); c.resume(returning: false) }
            }
        }
        print("  \(ready ? "PASS" : "FAIL")  AVPlayerItem readyToPlay=\(ready) error=\(String(describing: item.error))")
    } catch {
        print("  FAIL  \(error)")
    }
    exit(0)
}
// Not `sem.wait()`: the item's twelve-second deadline above is queued on the
// main queue, and blocking the main thread here means it can never fire, so a
// player that never gets ready would hang the harness instead of failing it.
dispatchMain()

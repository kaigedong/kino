import Foundation
import Darwin

private enum VerificationFailure: LocalizedError {
    case usage
    case cookieUnavailable
    case uploadedPhotoNotFound(String)
    case countMismatch(expected: Int, actual: Int)
    case libraryNotRestored(expected: Int, actual: Int)

    var errorDescription: String? {
        switch self {
        case .usage: return "usage: verify-upload <jpeg-path>"
        case .cookieUnavailable: return "missing readable session cookie file"
        case let .uploadedPhotoNotFound(name): return "uploaded photo not found in today's gallery: \(name)"
        case let .countMismatch(expected, actual): return "gallery count expected \(expected), got \(actual)"
        case let .libraryNotRestored(expected, actual): return "gallery count after cleanup expected \(expected), got \(actual)"
        }
    }
}

@main
private struct UploadVerification {
    static func main() async {
        do {
            try await run()
        } catch {
            print("FAIL  \(error.localizedDescription)")
            exit(1)
        }
    }

    private static func run() async throws {
        guard CommandLine.arguments.count == 2 else { throw VerificationFailure.usage }
        let fileURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let environment = ProcessInfo.processInfo.environment
        guard let cookiePath = environment["KINO_COOKIE_FILE"], !cookiePath.isEmpty else {
            throw VerificationFailure.cookieUnavailable
        }
        guard let cookie = try? String(contentsOfFile: cookiePath, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !cookie.isEmpty
        else { throw VerificationFailure.cookieUnavailable }

        guard let baseText = environment["KINO_BASE"], !baseText.isEmpty else {
            throw VerificationFailure.cookieUnavailable
        }
        guard let base = URL(string: baseText), base.scheme != nil, base.host != nil else {
            throw FnOSError.badURL
        }
        let client = FnOSClient(base: base, cookie: cookie)
        let uploader = Uploader(client: client)
        let day = Calendar.current.startOfDay(for: Date())
        let start = FnOSDate.startOfDay(day)
        let end = FnOSDate.endOfDay(day)
        let name = fileURL.lastPathComponent

        let beforeCount = try await galleryCount(client: client, start: start, end: end)
        print("PASS  baseline today gallery count: \(beforeCount)")
        var photoToClean: Photo?
        var recycleAttempted = false
        do {
            var lastPercent = -1
            try await uploader.upload(fileURL: fileURL) { fraction in
                let percent = Int((fraction * 100).rounded())
                guard percent == 100 || percent >= lastPercent + 25 else { return }
                lastPercent = percent
                print("PROGRESS  upload \(percent)%")
            }
            print("PASS  multipart upload completed")

            let after = try await waitForPhoto(client: client, start: start, end: end, fileName: name)
            let afterCount = try await galleryCount(client: client, start: start, end: end)
            guard afterCount == beforeCount + 1 else {
                photoToClean = matchingPhoto(in: after, fileName: name)
                throw VerificationFailure.countMismatch(expected: beforeCount + 1, actual: afterCount)
            }
            guard let photo = matchingPhoto(in: after, fileName: name) else {
                throw VerificationFailure.uploadedPhotoNotFound(name)
            }
            photoToClean = photo
            print("PASS  today's gallery count rose by one: \(beforeCount) → \(afterCount), photo id \(photo.id)")

            recycleAttempted = true
            try await client.moveToTrash([photo.id])
            photoToClean = nil
            print("PASS  moved photo id \(photo.id) to recycle bin")

            let restoredCount = try await galleryCount(client: client, start: start, end: end)
            guard restoredCount == beforeCount else {
                throw VerificationFailure.libraryNotRestored(expected: beforeCount, actual: restoredCount)
            }
            print("PASS  active library count restored: \(restoredCount)")
        } catch {
            if !recycleAttempted {
                if photoToClean == nil {
                    photoToClean = try? await findPhoto(client: client, start: start, end: end, fileName: name)
                }
                if let photo = photoToClean {
                    recycleAttempted = true
                    do {
                        try await client.moveToTrash([photo.id])
                        print("CLEANUP  moved test photo id \(photo.id) to recycle bin")
                    } catch {
                        print("FAIL  cleanup of test photo id \(photo.id): \(error.localizedDescription)")
                    }
                }
            }
            throw error
        }
    }

    private static func galleryCount(client: FnOSClient, start: String, end: String) async throws -> Int {
        var total = 0
        var offset = 0
        while true {
            let page = try await client.gallery(from: start, to: end, limit: 600, offset: offset)
            if offset == 0, let count = page.count { return count }
            let items = page.list ?? []
            total += items.count
            if items.isEmpty || page.hasNext == false { return total }
            guard page.hasNext == true || items.count == 600 else { return total }
            offset += items.count
        }
    }

    private static func waitForPhoto(
        client: FnOSClient,
        start: String,
        end: String,
        fileName: String
    ) async throws -> GalleryPage {
        var lastPage: GalleryPage?
        for attempt in 0..<20 {
            let page = try await client.gallery(from: start, to: end, limit: 600)
            lastPage = page
            if matchingPhoto(in: page, fileName: fileName) != nil { return page }
            if attempt < 19 { try await Task.sleep(nanoseconds: 500_000_000) }
        }
        guard let lastPage else { throw VerificationFailure.uploadedPhotoNotFound(fileName) }
        return lastPage
    }

    private static func findPhoto(
        client: FnOSClient,
        start: String,
        end: String,
        fileName: String
    ) async throws -> Photo? {
        for attempt in 0..<10 {
            let page = try await client.gallery(from: start, to: end, limit: 600)
            if let photo = matchingPhoto(in: page, fileName: fileName) { return photo }
            if attempt < 9 { try await Task.sleep(nanoseconds: 500_000_000) }
        }
        return nil
    }

    private static func matchingPhoto(in page: GalleryPage, fileName: String) -> Photo? {
        page.list?.first { photo in
            photo.fileName == fileName || photo.filePath.map { URL(fileURLWithPath: $0).lastPathComponent } == fileName
        }
    }
}

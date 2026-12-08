import Foundation
import CryptoKit
import UniformTypeIdentifiers

private struct UploadPathResponse: Decodable {
    let upload: UploadTarget
}

private struct UploadTarget: Decodable {
    let path: String
    let quotaCurr: Int64?
    let quotaMax: Int64?
    let hasAccess: Bool
}

private struct UploadNoticeResponse: Decodable {
    let token: String?
    let secret: String?
}

private enum UploadFailure: LocalizedError {
    case invalidFile
    case noAccess
    case quotaExceeded
    case missingCredentials

    var errorDescription: String? {
        switch self {
        case .invalidFile: return "上传文件不可读"
        case .noAccess: return "没有照片库写入权限"
        case .quotaExceeded: return "照片库空间不足"
        case .missingCredentials: return "上传通知没有返回 token 和 secret"
        }
    }
}

struct Uploader {
    let client: FnOSClient

    init(client: FnOSClient) {
        self.client = client
    }

    func upload(fileURL: URL, progress: @escaping (Double) -> Void) async throws {
        let values = try fileURL.resourceValues(forKeys: [
            .isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
        ])
        guard values.isRegularFile == true,
              let fileSize = values.fileSize,
              let modifiedAt = values.contentModificationDate
        else { throw UploadFailure.invalidFile }

        let location: UploadPathResponse = try await client.get("/p/api/v2/photo/upload/path")
        guard location.upload.hasAccess else { throw UploadFailure.noAccess }
        if let quotaMax = location.upload.quotaMax,
           let quotaCurr = location.upload.quotaCurr,
           quotaMax >= 0,
           Int64(fileSize) > quotaMax - quotaCurr {
            throw UploadFailure.quotaExceeded
        }

        let fileName = fileURL.lastPathComponent
        let targetPath = Self.join(location.upload.path, fileName)
        let encodedPath = Self.encodeURI(targetPath)
        let notice: UploadNoticeResponse = try await client.post(
            "/p/api/v1/photo/upload/notice",
            json: ["files": [[
                "file_create_time": Self.fileCreateTime(modifiedAt),
                "original_name": fileName,
                "file_name": fileName,
            ]]]
        )
        guard let token = notice.token, !token.isEmpty,
              let secret = notice.secret, !secret.isEmpty
        else { throw UploadFailure.missingCredentials }

        let sign = try Self.trimSign(encodedPath: encodedPath, secret: secret)
        let boundary = "Kino-\(UUID().uuidString)"
        let bodyURL = try Self.makeMultipartFile(
            source: fileURL,
            fileName: fileName,
            contentType: Self.contentType(for: fileURL),
            boundary: boundary
        )
        defer { try? FileManager.default.removeItem(at: bodyURL) }

        guard let url = client.url("/upload") else { throw FnOSError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(client.cookie, forHTTPHeaderField: "Cookie")
        request.setValue(encodedPath, forHTTPHeaderField: "Trim-Path")
        request.setValue("1", forHTTPHeaderField: "Trim-Overwrite")
        request.setValue(String(Int64(floor(modifiedAt.timeIntervalSince1970))), forHTTPHeaderField: "Trim-Mtim")
        request.setValue(token, forHTTPHeaderField: "Trim-Token")
        request.setValue(sign, forHTTPHeaderField: "Trim-Sign")
        request.setValue("1", forHTTPHeaderField: "Trim-Flags")

        progress(0)
        let response = try await UploadSession(host: client.base.host, progress: progress)
            .send(request, bodyURL: bodyURL)
        guard (200..<300).contains(response.statusCode) else {
            throw response.statusCode == 401 ? FnOSError.unauthorized : FnOSError.http(response.statusCode)
        }
        progress(1)
    }

    private static func join(_ directory: String, _ fileName: String) -> String {
        let directory = directory.hasSuffix("/") ? String(directory.dropLast()) : directory
        return directory.isEmpty ? "/\(fileName)" : "\(directory)/\(fileName)"
    }

    private static func encodeURI(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'();,/?:@&=+$#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func fileCreateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.string(from: date)
    }

    private static func trimSign(encodedPath: String, secret: String) throws -> String {
        guard let keyData = Data(base64Encoded: secret) else { throw UploadFailure.missingCredentials }
        let signature = HMAC<SHA256>.authenticationCode(
            for: Data(encodedPath.utf8),
            using: SymmetricKey(data: keyData)
        )
        return Data(signature).base64EncodedString()
    }

    private static func contentType(for fileURL: URL) -> String {
        UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    private static func makeMultipartFile(
        source: URL,
        fileName: String,
        contentType: String,
        boundary: String
    ) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
        let bodyURL = directory.appendingPathComponent("kino-upload-\(UUID().uuidString).multipart")
        guard FileManager.default.createFile(atPath: bodyURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }

        do {
            let output = try FileHandle(forWritingTo: bodyURL)
            let input = try FileHandle(forReadingFrom: source)
            defer {
                try? input.close()
                try? output.close()
            }

            let escapedName = fileName
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"trim-upload-file\"; filename=\"\(escapedName)\"\r\nContent-Type: \(contentType)\r\n\r\n".utf8))
            while let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
            }
            try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
            return bodyURL
        } catch {
            try? FileManager.default.removeItem(at: bodyURL)
            throw error
        }
    }
}

private final class UploadSession: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    private let trust: HostTrust
    private let progress: (Double) -> Void
    private var continuation: CheckedContinuation<HTTPURLResponse, Error>?
    private var session: URLSession?

    init(host: String?, progress: @escaping (Double) -> Void) {
        self.trust = HostTrust(host: host)
        self.progress = progress
    }

    func send(_ request: URLRequest, bodyURL: URL) async throws -> HTTPURLResponse {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = true
            configuration.httpCookieAcceptPolicy = .always
            configuration.timeoutIntervalForRequest = 300
            self.session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            self.session?.uploadTask(with: request, fromFile: bodyURL).resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        trust.urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        progress(min(Double(totalBytesSent) / Double(totalBytesExpectedToSend), 0.99))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let continuation else { return }
        self.continuation = nil
        let response = task.response as? HTTPURLResponse
        if let error {
            continuation.resume(throwing: error)
        } else if let response {
            continuation.resume(returning: response)
        } else {
            continuation.resume(throwing: FnOSError.http(-1))
        }
        self.session?.finishTasksAndInvalidate()
        self.session = nil
    }
}

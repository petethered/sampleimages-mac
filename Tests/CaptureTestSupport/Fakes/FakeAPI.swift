import Foundation
@testable import CaptureCore

/// A scripted CaptureAPI. Each upload takes the next scripted result (the last one repeats).
public final class FakeAPI: CaptureAPI, @unchecked Sendable {
    public enum Upload { case ok(UploadResult), fail(APIError) }
    public let uploads: Locked<[Upload]>
    public let uploadedFilenames = Locked<[String]>([])
    public let fetched = Locked<[String]>([])
    public let shared = Locked<[(String, Bool)]>([])
    public let captureResult: Locked<Result<RemoteCapture, APIError>>

    public init(uploads: [Upload] = [.ok(UploadResult(capture: .sample(), existing: false))],
         capture: Result<RemoteCapture, APIError> = .success(.sample())) {
        self.uploads = Locked(uploads)
        captureResult = Locked(capture)
    }

    public var uploadCount: Int { uploadedFilenames.get().count }

    /// What signIn(…) answers.
    public let signInResult = Locked<Result<(token: String, emailVerified: Bool), APIError>>(.success(("token", true)))

    public func signIn(email: String, password: String, deviceName: String) async throws -> (token: String, emailVerified: Bool) {
        try signInResult.get().get()
    }

    public func upload(file: Data, mime: String, filename: String, meta: CaptureMeta) async throws -> UploadResult {
        uploadedFilenames.mutate { $0.append(filename) }
        let next = uploads.mutate { list -> Upload in list.count > 1 ? list.removeFirst() : list[0] }
        switch next {
        case .ok(let result): return result
        case .fail(let error): throw error
        }
    }

    /// Per-id answers for capture(_:); ids not here fall back to `captureResult`.
    public let byId = Locked<[String: Result<RemoteCapture, APIError>]>([:])

    public func capture(_ publicId: String) async throws -> RemoteCapture {
        fetched.mutate { $0.append(publicId) }
        if let scripted = byId.get()[publicId] { return try scripted.get() }
        return try captureResult.get().get()
    }

    public let deleted = Locked<[String]>([])
    /// What deleteCapture(_:) throws, if anything.
    public let deleteError = Locked<APIError?>(nil)

    public func deleteCapture(_ publicId: String) async throws {
        deleted.mutate { $0.append(publicId) }
        if let error = deleteError.get() { throw error }
    }

    public func setShared(_ publicId: String, _ shared: Bool) async throws -> RemoteCapture {
        self.shared.mutate { $0.append((publicId, shared)) }
        var c = try captureResult.get().get()
        c.shared = shared
        c.url = shared ? c.shareUrl : c.privateUrl
        return c
    }

    /// What me() answers.
    public let meResult = Locked<Result<(email: String, emailVerified: Bool), APIError>>(.success(("test@example.com", true)))

    public func me() async throws -> (email: String, emailVerified: Bool) { try meResult.get().get() }

    public let recent = Locked<[RemoteCapture]>([])
    public let downloads = Locked<[String: Data]>([:])
    public let downloaded = Locked<[URL]>([])
    public func realtimeToken() async throws -> RealtimeToken { throw APIError.unauthorized }
    public func recentCaptures(limit: Int) async throws -> [RemoteCapture] { Array(recent.get().prefix(limit)) }
    /// Download concurrency, to check the engine's limit.
    public let downloadDelay = Locked<Duration?>(nil)
    public let activeDownloads = Locked(0)
    public let peakDownloads = Locked(0)

    public func download(_ url: URL) async throws -> Data {
        downloaded.mutate { $0.append(url) }
        let active = activeDownloads.mutate { $0 += 1; return $0 }
        peakDownloads.mutate { $0 = max($0, active) }
        defer { activeDownloads.mutate { $0 -= 1 } }
        if let delay = downloadDelay.get() { try? await Task.sleep(for: delay) }
        guard let data = downloads.get()[url.absoluteString] else { throw APIError.rejected(status: 404, message: "gone") }
        return data
    }
}

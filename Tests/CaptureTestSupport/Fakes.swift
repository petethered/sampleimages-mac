import Foundation
@testable import CaptureCore

/// A lock-protected box for state shared with URLProtocol threads.
public final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    public init(_ value: Value) { self.value = value }
    public func get() -> Value { lock.withLock { value } }
    public func set(_ newValue: Value) { lock.withLock { value = newValue } }
    public func mutate<T>(_ body: (inout Value) -> T) -> T { lock.withLock { body(&value) } }
}

/// One canned HTTP answer, or a transport error.
public enum StubReply: Sendable {
    case http(status: Int, body: String, headers: [String: String] = [:])
    case failure(URLError.Code)
}

/// A recorded request, with the body read from the stream URLSession hands to protocols.
public struct RecordedRequest: Sendable {
    public let method: String
    public let path: String
    public let headers: [String: String]
    public let body: Data

    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
    public var json: [String: Any] {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    }
}

/// Routes each test's session to its own stub through an `X-Stub-ID` header,
/// so tests can run in parallel.
public final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let stubs = Locked<[String: Stub]>([:])

    public final class Stub: Sendable {
        public let replies: Locked<[StubReply]>
        public let requests = Locked<[RecordedRequest]>([])
        public init(_ replies: [StubReply]) { self.replies = Locked(replies) }
        public var last: RecordedRequest? { requests.get().last }
    }

    /// A session whose requests get `replies` in order (the last one repeats).
    public static func session(_ replies: StubReply...) -> (URLSession, Stub) {
        let id = UUID().uuidString
        let stub = Stub(replies)
        stubs.mutate { $0[id] = stub }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        config.httpAdditionalHeaders = ["X-Stub-ID": id]
        return (URLSession(configuration: config), stub)
    }

    public override class func canInit(with request: URLRequest) -> Bool { true }
    public override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    public override func stopLoading() {}

    public override func startLoading() {
        let headers = request.allHTTPHeaderFields ?? [:]
        guard let id = headers["X-Stub-ID"], let stub = Self.stubs.get()[id] else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        stub.requests.mutate {
            $0.append(RecordedRequest(method: request.httpMethod ?? "GET", path: request.url?.path ?? "",
                                      headers: headers, body: Self.readBody(request)))
        }
        let reply = stub.replies.mutate { replies -> StubReply in
            replies.count > 1 ? replies.removeFirst() : replies[0]
        }
        switch reply {
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .http(let status, let body, let extra):
            var fields = ["Content-Type": "application/json"]
            fields.merge(extra) { $1 }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private static func readBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

/// JSON for a success envelope wrapping `data`.
public func envelope(_ data: String, code: Int = 200) -> String {
    #"{"meta":{"code":\#(code),"timestamp":1797273334},"data":\#(data)}"#
}

/// JSON for an error envelope.
public func errorEnvelope(_ type: String, _ message: String = "message", code: Int) -> String {
    #"{"meta":{"code":\#(code),"timestamp":1797273334,"errorType":"\#(type)","errorMessage":"\#(message)"},"data":null,"error":"\#(message)"}"#
}

public let captureJSON = #"""
{"publicId":"7fKq2ZxN9mWb4RtY","kind":"screenshot","createdAt":1797273334,"uploadedAt":1797273335,
 "width":800,"height":600,"sizeBytes":1234,"mime":"image/png","shared":false,
 "url":"https://capture.sampleimages.com/i/7fKq2ZxN9mWb4RtY.png?t=abc",
 "shareUrl":"https://capture.sampleimages.com/i/7fKq2ZxN9mWb4RtY.png",
 "privateUrl":"https://capture.sampleimages.com/i/7fKq2ZxN9mWb4RtY.png?t=abc",
 "thumbUrl":"https://capture.sampleimages.com/i/7fKq2ZxN9mWb4RtY.thumb.webp?t=abc",
 "originalUrl":"https://capture.sampleimages.com/i/7fKq2ZxN9mWb4RtY.png?t=abc",
 "context":{"app":"Terminal","window":null,"url":null,"ocr":"","tags":[],"userTags":[],"notes":"","filename":null}}
"""#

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

    public func signIn(email: String, password: String, deviceName: String) async throws -> (token: String, emailVerified: Bool) {
        ("token", true)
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

    public func me() async throws -> (email: String, emailVerified: Bool) { ("test@example.com", true) }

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

extension RemoteCapture {
    public static func sample(id: String = "7fKq2ZxN9mWb4RtY", token: String = "abc", shared: Bool = false) -> RemoteCapture {
        let share = "https://capture.sampleimages.com/i/\(id).png"
        let priv = "\(share)?t=\(token)"
        return RemoteCapture(publicId: id, url: shared ? share : priv, shareUrl: share, privateUrl: priv, shared: shared, createdAt: 1_797_273_334)
    }
}

extension CaptureRecord {
    public static func sample(id: UUID = UUID(), createdAt: Date = Date(), status: UploadStatus = .queued,
                       pixelHash: String = UUID().uuidString, kind: CaptureKind = .screenshot,
                       source: CaptureSource = .clipboard, ocr: String = "", tags: [String] = [],
                       app: String? = "Terminal", window: String? = nil, url: String? = nil) -> CaptureRecord {
        CaptureRecord(id: id, createdAt: createdAt, kind: kind, source: source,
                      meta: CaptureMeta(kind: kind, createdAt: Int(createdAt.timeIntervalSince1970), app: app,
                                        window: window, url: url, ocr: ocr, tags: tags, filename: nil),
                      pixelHash: pixelHash, imageFile: "\(id.uuidString).png", thumbFile: "\(id.uuidString).jpg",
                      mime: "image/png", status: status)
    }
}

/// A fresh temporary directory, removed by the caller.
public func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "capture-tests-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// An in-memory token store for tests and previews.
public final class MemoryTokenStore: TokenStoring, @unchecked Sendable {
    private var token: String?
    private let lock = NSLock()
    public init(_ token: String? = nil) { self.token = token }
    public func read() -> String? { lock.withLock { token } }
    public func write(_ token: String) throws { lock.withLock { self.token = token } }
    public func delete() { lock.withLock { token = nil } }
}

public struct FakeFetcher: RemoteImageFetching {
    public let answers: [String: Result<Data, RemoteImageFetcher.Failure>]
    public init(answers: [String: Result<Data, RemoteImageFetcher.Failure>]) { self.answers = answers }
    public func fetch(_ url: URL) async throws -> Data { try answers[url.absoluteString, default: .failure(.unreachable)].get() }
}

public struct FakePromise: PromiseReceiving {
    public let name: String
    public let data: Data
    public init(name: String, data: Data) { self.name = name; self.data = data }
    public func startReceiving(into directory: URL, done: @escaping @Sendable ([URL]) -> Void) {
        let url = directory.appending(path: name)
        try? data.write(to: url)
        done([url])
    }
}

/// A browser download that never finishes.
public struct StalledPromise: PromiseReceiving {
    public init() {}
    public func startReceiving(into directory: URL, done: @escaping @Sendable ([URL]) -> Void) {}
}

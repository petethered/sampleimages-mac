import Foundation

/// How a capture was made, as the API stores it.
public enum CaptureKind: String, Codable, Sendable {
    case screenshot, clipboard
}

/// The context sent with an upload (swagger `CaptureMeta`).
public struct CaptureMeta: Codable, Sendable, Equatable {
    public var kind: CaptureKind
    public var createdAt: Int
    public var app: String?
    public var window: String?
    public var url: String?
    public var ocr: String
    public var tags: [String]
    public var filename: String?

    public init(kind: CaptureKind, createdAt: Int, app: String?, window: String?, url: String?,
                ocr: String, tags: [String], filename: String?) {
        self.kind = kind; self.createdAt = createdAt; self.app = app; self.window = window
        self.url = url; self.ocr = ocr; self.tags = tags; self.filename = filename
    }

    /// The API's field limits (swagger `CaptureMeta`). Anything longer gets a 400 `invalidField`.
    public enum Limit {
        public static let app = 200, window = 1000, url = 4000, ocr = 100_000
        public static let tagCount = 50, tagLength = 100, filename = 500
    }

    /// A copy cut down to the API's limits, so an upload is never rejected for length.
    public func truncated() -> CaptureMeta {
        var m = self
        m.app = app.map { String($0.prefix(Limit.app)) }
        m.window = window.map { String($0.prefix(Limit.window)) }
        m.url = url.map { String($0.prefix(Limit.url)) }
        m.ocr = String(ocr.prefix(Limit.ocr))
        m.tags = tags.prefix(Limit.tagCount).map { String($0.prefix(Limit.tagLength)) }
        m.filename = filename.map { String($0.prefix(Limit.filename)) }
        return m
    }
}

/// The parts of the API's `Capture` the app uses.
public struct RemoteCapture: Codable, Sendable, Equatable {
    public var publicId: String
    /// The account's default link: `shareUrl` when shared, otherwise `privateUrl`.
    public var url: String
    public var shareUrl: String
    public var privateUrl: String
    public var shared: Bool
    public var createdAt: Int
    /// Decoded when present (every API answer has them); optional so records saved before them still load.
    public var kind: CaptureKind?
    public var context: RemoteContext?

    public init(publicId: String, url: String, shareUrl: String, privateUrl: String, shared: Bool, createdAt: Int,
                kind: CaptureKind? = nil, context: RemoteContext? = nil) {
        self.publicId = publicId; self.url = url; self.shareUrl = shareUrl
        self.privateUrl = privateUrl; self.shared = shared; self.createdAt = createdAt
        self.kind = kind; self.context = context
    }
}

/// The parts of a capture's `context` a capture from elsewhere needs: enough for the menu,
/// search and the AI paste block.
public struct RemoteContext: Codable, Sendable, Equatable {
    public var app: String?
    public var window: String?
    public var url: String?
    public var ocr: String
    public var tags: [String]

    public init(app: String?, window: String?, url: String?, ocr: String, tags: [String]) {
        self.app = app; self.window = window; self.url = url; self.ocr = ocr; self.tags = tags
    }
}

public struct UploadResult: Sendable, Equatable {
    public var capture: RemoteCapture
    /// True when the server already had these bytes (200 instead of 201).
    public var existing: Bool
}

/// Everything that can go wrong talking to the API, in the terms the app acts on.
public enum APIError: Error, Equatable, Sendable {
    case unauthorized
    case emailNotVerified
    case tooLarge
    case unsupportedType
    case rateLimited(retryAfter: Int?)
    case invalidLogin
    case invalidField(String)
    /// Any other 4xx (`notFound`, `missingFile`, …). Retrying won't help.
    case rejected(status: Int, message: String)
    case server(Int)
    case network(String)

    /// Errors that retrying the same request can never fix.
    public var isPermanent: Bool {
        switch self {
        case .tooLarge, .unsupportedType, .invalidField, .rejected: true
        default: false
        }
    }
}

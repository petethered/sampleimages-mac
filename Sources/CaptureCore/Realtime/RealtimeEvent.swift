import Foundation

/// A change notice from the account's Ably channel. It names what changed and nothing
/// more; the app fetches the capture itself from the API.
public struct RealtimeEvent: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case created = "capture.created"
        case updated = "capture.updated"
        case deleted = "capture.deleted"
        case settings = "settings.updated"
    }

    public var kind: Kind
    public var publicId: String?

    public init(kind: Kind, publicId: String?) {
        self.kind = kind; self.publicId = publicId
    }

    /// The data of one message, or nil if it isn't an event this app knows.
    public static func parse(_ data: String) -> RealtimeEvent? {
        struct Wire: Decodable { let type: String; let publicId: String? }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: Data(data.utf8)),
              let kind = Kind(rawValue: wire.type) else { return nil }
        if kind == .settings { return RealtimeEvent(kind: kind, publicId: nil) }
        guard let id = wire.publicId, id.count == 16, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return RealtimeEvent(kind: kind, publicId: id)
    }
}

/// `GET /api/realtime/token?client=mac`: a 1-hour, subscribe-only token for the account's channel.
public struct RealtimeToken: Decodable, Sendable, Equatable {
    public var token: String
    /// Unix milliseconds, by Ably's clock.
    public var expires: Int
    /// Milliseconds the token lasts from when it was fetched; time refreshes from this with
    /// this Mac's clock. Optional only for an API from before it was added.
    public var ttl: Int?
    public var channel: String
    public var host: String

    public init(token: String, expires: Int, ttl: Int? = nil, channel: String, host: String) {
        self.token = token; self.expires = expires; self.ttl = ttl; self.channel = channel; self.host = host
    }
}

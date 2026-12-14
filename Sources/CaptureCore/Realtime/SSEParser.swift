import Foundation

/// One server-sent event.
public struct SSEMessage: Equatable, Sendable {
    public var id: String?
    public var event: String
    public var data: String

    public init(id: String?, event: String, data: String) {
        self.id = id; self.event = event; self.data = data
    }
}

/// Reads an SSE stream a line at a time (the `text/event-stream` format): `id:`, `event:`
/// and `data:` fields, a blank line ending each message, `:` lines being comments (Ably's
/// keepalives). The last `id` carries over, as the format specifies.
public struct SSEParser {
    private var lastId: String?
    private var event: String?
    private var data: [String] = []

    public init() {}

    public mutating func feed(line: String) -> SSEMessage? {
        if line.isEmpty {
            defer { event = nil; data = [] }
            guard !data.isEmpty else { return nil }
            return SSEMessage(id: lastId, event: event ?? "message", data: data.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }
        let (field, value) = Self.split(line)
        switch field {
        case "id": lastId = value
        case "event": event = value
        case "data": data.append(value)
        default: break
        }
        return nil
    }

    private static func split(_ line: String) -> (String, String) {
        guard let colon = line.firstIndex(of: ":") else { return (line, "") }
        var value = line[line.index(after: colon)...]
        if value.first == " " { value = value.dropFirst() }
        return (String(line[..<colon]), String(value))
    }
}

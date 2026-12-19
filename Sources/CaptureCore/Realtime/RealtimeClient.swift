import Foundation
import os

/// Delivers an SSE stream as lines. `URLSessionSSETransport` is the real one; tests script it.
public protocol SSETransport: Sendable {
    func lines(_ url: URL) async throws -> AsyncThrowingStream<String, Error>
}

public struct URLSessionSSETransport: SSETransport {
    /// Ably sends keepalives well inside this, so a silent minute and a half means the line is dead.
    static let idleTimeout: TimeInterval = 90

    /// Real lines are a few hundred bytes; one that never ends is a broken or hostile stream.
    static let defaultMaxLineBytes = 1_000_000

    private let session: URLSession
    private let maxLineBytes: Int

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = Self.idleTimeout
        config.timeoutIntervalForResource = 7 * 24 * 3600
        session = URLSession(configuration: config)
        maxLineBytes = Self.defaultMaxLineBytes
    }

    init(session: URLSession, maxLineBytes: Int = defaultMaxLineBytes) {
        self.session = session
        self.maxLineBytes = maxLineBytes
    }

    public func lines(_ url: URL) async throws -> AsyncThrowingStream<String, Error> {
        var request = URLRequest(url: url)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        // `lines` drops blank lines, which end SSE messages, so split by hand.
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var line = Data()
                    for try await byte in bytes {
                        if byte == UInt8(ascii: "\n") {
                            if line.last == UInt8(ascii: "\r") { line.removeLast() }
                            continuation.yield(String(decoding: line, as: UTF8.self))
                            line.removeAll(keepingCapacity: true)
                        } else {
                            line.append(byte)
                            if line.count > maxLineBytes { throw URLError(.dataLengthExceedsMaximum) }
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Listens on the account's Ably channel and hands each event to the app.
///
/// Reconnects by itself, with the same rules as the web app: a fresh token 60 s before the
/// old one expires or straight away on Ably's token errors (40140–40149); otherwise waits
/// 1, 2, 4 … 60 s, starting over after a connection that lasted a minute. A reconnect
/// within two minutes resumes from the last event (`lastEvent`). Stops when the account is
/// signed out (401); the app starts it again on sign-in.
public actor RealtimeClient {
    static let refreshEarly: TimeInterval = 60
    static let maxBackoff: Double = 60
    static let stableAfter: TimeInterval = 60
    static let resumeWithin: TimeInterval = 120
    /// A token error on a connection younger than this backs off instead of retrying at once.
    static let tokenRetryAfter: TimeInterval = 10

    private let api: CaptureAPI
    private let transport: SSETransport
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> Date
    private let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "realtime")

    public init(api: CaptureAPI, transport: SSETransport = URLSessionSSETransport(),
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.api = api; self.transport = transport; self.sleep = sleep; self.now = now
    }

    private enum Ending { case tokenExpired, failed }

    /// Runs until cancelled or signed out.
    public func run(onEvent: @escaping @Sendable (RealtimeEvent) async -> Void,
                    onConnect: @escaping @Sendable (_ isReconnect: Bool) async -> Void) async {
        var attempt = 0
        var connections = 0
        var lastEvent: (id: String, at: Date)?
        while !Task.isCancelled {
            let token: RealtimeToken
            do {
                token = try await api.realtimeToken()
            } catch APIError.unauthorized {
                log.info("realtime: signed out, stopping")
                return
            } catch {
                if await wait(&attempt) { continue } else { return }
            }

            // The host comes from the API's answer; the subscribe token only ever goes to Ably.
            guard Self.isAblyHost(token.host) else {
                log.error("realtime: the token named a host that isn't Ably; not connecting")
                if await wait(&attempt) { continue } else { return }
            }
            var url = "https://\(token.host)/sse?v=1.2&channels=\(Self.escape(token.channel))&accessToken=\(Self.escape(token.token))&enveloped=false"
            if let last = lastEvent, now().timeIntervalSince(last.at) < Self.resumeWithin {
                url += "&lastEvent=\(Self.escape(last.id))"
            }
            // Timed from the token's ttl by this Mac's clock, so a clock that's off can't cause a
            // refresh loop. Checked as lines arrive: Ably's keepalives come every ~15 s.
            let fetchedAt = now()
            let refreshAt = token.ttl.map { fetchedAt.addingTimeInterval(Double($0) / 1000 - Self.refreshEarly) }
                ?? Date(timeIntervalSince1970: Double(token.expires) / 1000 - Self.refreshEarly)
            let opened = now()
            var ending = Ending.failed
            do {
                guard let address = URL(string: url) else { throw URLError(.badURL) }
                let lines = try await transport.lines(address)
                await onConnect(connections > 0)
                connections += 1
                var parser = SSEParser()
                for try await line in lines {
                    if now() >= refreshAt { ending = .tokenExpired; break }
                    guard let message = parser.feed(line: line) else { continue }
                    if message.event == "error" {
                        ending = Self.isTokenError(message.data) ? .tokenExpired : .failed
                        break
                    }
                    if let id = message.id { lastEvent = (id, now()) }
                    if message.event == "message", let event = RealtimeEvent.parse(message.data) {
                        await onEvent(event)
                    }
                }
            } catch {
                log.info("realtime: stream ended: \(String(describing: type(of: error)), privacy: .public)")
            }
            if Task.isCancelled { return }
            let lived = now().timeIntervalSince(opened)
            if lived >= Self.stableAfter { attempt = 0 }
            switch ending {
            case .tokenExpired where lived >= Self.tokenRetryAfter: attempt = 0
            case .tokenExpired, .failed: if await !wait(&attempt) { return }
            }
        }
    }

    /// Backs off; false if cancelled while waiting.
    private func wait(_ attempt: inout Int) async -> Bool {
        let seconds = min(pow(2, Double(attempt)), Self.maxBackoff)
        attempt += 1
        do {
            try await sleep(.seconds(seconds))
            return true
        } catch {
            return false
        }
    }

    private static func isTokenError(_ data: String) -> Bool {
        struct Body: Decodable { let code: Int? }
        guard let code = (try? JSONDecoder().decode(Body.self, from: Data(data.utf8)))?.code else { return false }
        return (40140..<40150).contains(code)
    }

    static func isAblyHost(_ host: String) -> Bool {
        let host = host.lowercased()
        guard !host.isEmpty, host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else { return false }
        return host.hasSuffix(".ably.net") || host.hasSuffix(".ably.io") || host.hasSuffix(".ably-realtime.com")
    }

    private static func escape(_ s: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

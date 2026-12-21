import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

/// One scripted SSE connection: lines to deliver, clock moves, and how it ends.
enum SSEStep: Sendable { case line(String), advance(TimeInterval), fail }

/// Hands out scripted connections in order and records the URLs asked for.
final class ScriptedTransport: SSETransport, @unchecked Sendable {
    let connections: Locked<[[SSEStep]]>
    let urls = Locked<[URL]>([])
    let clock: Locked<Date>

    init(_ connections: [[SSEStep]], clock: Locked<Date>) {
        self.connections = Locked(connections)
        self.clock = clock
    }

    func lines(_ url: URL) async throws -> AsyncThrowingStream<String, Error> {
        urls.mutate { $0.append(url) }
        let steps = connections.mutate { list -> [SSEStep] in list.isEmpty ? [] : list.removeFirst() }
        let clock = self.clock
        let remaining = Locked(steps)
        // Step by step, as the client reads: a clock move happens between the lines around it.
        return AsyncThrowingStream(unfolding: {
            while let step = remaining.mutate({ $0.isEmpty ? nil : $0.removeFirst() }) {
                switch step {
                case .line(let line): return line
                case .advance(let seconds): clock.mutate { $0 = $0.addingTimeInterval(seconds) }
                case .fail: throw URLError(.networkConnectionLost)
                }
            }
            return nil
        })
    }
}

/// Tokens in order; once they run out, the account is signed out (which ends `run`).
final class TokenAPI: CaptureAPI, @unchecked Sendable {
    let issued = Locked(0)
    let limit: Int
    let lifetime: TimeInterval
    let clock: Locked<Date>
    /// How far Ably's clock is from this Mac's (expires is by Ably's clock).
    let skew: TimeInterval
    let host: String
    init(limit: Int, lifetime: TimeInterval = 3600, skew: TimeInterval = 0, host: String = "main.realtime.ably.net", clock: Locked<Date>) {
        self.limit = limit; self.lifetime = lifetime; self.skew = skew; self.host = host; self.clock = clock
    }
    func realtimeToken() async throws -> RealtimeToken {
        let n = issued.mutate { $0 += 1; return $0 }
        guard n <= limit else { throw APIError.unauthorized }
        let expires = Int((clock.get().timeIntervalSince1970 + lifetime + skew) * 1000)
        return RealtimeToken(token: "tok\(n)", expires: expires, ttl: Int(lifetime * 1000), channel: "capture:abc", host: host)
    }
    func signIn(email: String, password: String, deviceName: String) async throws -> (token: String, emailVerified: Bool) { ("t", true) }
    func upload(file: Data, mime: String, filename: String, meta: CaptureMeta) async throws -> UploadResult { throw APIError.unauthorized }
    func capture(_ publicId: String) async throws -> RemoteCapture { throw APIError.unauthorized }
    func setShared(_ publicId: String, _ shared: Bool) async throws -> RemoteCapture { throw APIError.unauthorized }
    func deleteCapture(_ publicId: String) async throws { throw APIError.unauthorized }
    func me() async throws -> (email: String, emailVerified: Bool) { ("t", true) }
    func recentCaptures(limit: Int) async throws -> [RemoteCapture] { [] }
    func download(_ url: URL) async throws -> Data { Data() }
}

struct RealtimeClientTests {
    let clock = Locked(Date(timeIntervalSince1970: 1_797_000_000))
    let created = #"data: {"type":"capture.created","publicId":"7fKq2ZxN9mWb4RtY"}"#

    /// Runs a client over the script until the tokens run out; returns what it did.
    private func run(_ connections: [[SSEStep]], tokens: Int, lifetime: TimeInterval = 3600, skew: TimeInterval = 0,
                     host: String = "main.realtime.ably.net")
        async -> (events: [RealtimeEvent], sleeps: [Double], urls: [URL], connects: [Bool], tokensIssued: Int) {
        let transport = ScriptedTransport(connections, clock: clock)
        let api = TokenAPI(limit: tokens, lifetime: lifetime, skew: skew, host: host, clock: clock)
        let sleeps = Locked<[Double]>([])
        let events = Locked<[RealtimeEvent]>([])
        let connects = Locked<[Bool]>([])
        let clock = self.clock
        let client = RealtimeClient(api: api, transport: transport,
                                    sleep: { d in
                                        let s = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
                                        sleeps.mutate { $0.append(s) }
                                        clock.mutate { $0 = $0.addingTimeInterval(s) }
                                    },
                                    now: { clock.get() })
        await client.run(onEvent: { e in events.mutate { $0.append(e) } },
                         onConnect: { again in connects.mutate { $0.append(again) } })
        return (events.get(), sleeps.get(), transport.urls.get(), connects.get(), api.issued.get())
    }

    @Test func neverConnectsToAHostThatIsntAbly() async {
        for host in ["evil.test", "ably.net.evil.test", "bad host/x", ""] {
            let result = await run([[.line(created)]], tokens: 2, host: host)
            #expect(result.urls.isEmpty, "\(host)")
            #expect(result.events.isEmpty)
        }
    }

    @Test func endlessLineEndsTheStream() async throws {
        let (session, _) = StubURLProtocol.session(.http(status: 200, body: String(repeating: "a", count: 3_000)))
        let transport = URLSessionSSETransport(session: session, maxLineBytes: 1_000)
        let lines = try await transport.lines(URL(string: "https://main.realtime.ably.net/sse")!)
        await #expect(throws: (any Error).self) { for try await _ in lines {} }
    }

    @Test func deliversParsedEvents() async {
        let r = await run([[.line("event: message"), .line(created), .line(""), .line(":keepalive"), .line("")]], tokens: 1)
        #expect(r.events == [RealtimeEvent(kind: .created, publicId: "7fKq2ZxN9mWb4RtY")])
        #expect(r.urls.first?.absoluteString == "https://main.realtime.ably.net/sse?v=1.2&channels=capture:abc&accessToken=tok1&enveloped=false")
    }

    @Test func tokenErrorFetchesNewTokenWithoutBackoff() async {
        let r = await run([[.line(":keepalive"), .advance(30), .line("event: error"), .line(#"data: {"code":40142,"statusCode":401}"#), .line("")], []], tokens: 2)
        // The only wait is after the script's last connection ends.
        #expect(r.sleeps == [1])
        #expect(r.urls.map(\.absoluteString).last?.contains("accessToken=tok2") == true)
    }

    @Test func tokenErrorRightAfterConnectingBacksOff() async {
        let err = [SSEStep.line("event: error"), .line(#"data: {"code":40142}"#), .line("")]
        let r = await run([err, err], tokens: 2)
        #expect(r.sleeps == [1, 2])
    }

    @Test func refreshIsTimedFromTtlNotAblysClock() async {
        // Ably's clock is an hour behind: by `expires` the token looks long dead.
        let r = await run([[.line(":keepalive"), .advance(60), .line(":keepalive"), .advance(8 * 60), .line(":keepalive"), .line(":keepalive")], []],
                          tokens: 2, lifetime: 600, skew: -3600)
        #expect(r.urls.count == 2)
        #expect(r.sleeps == [1])
    }

    @Test func networkErrorsBackOff1_2_4ThenCapAt60() async {
        let r = await run(Array(repeating: [.fail], count: 9), tokens: 9)
        #expect(r.sleeps == [1, 2, 4, 8, 16, 32, 60, 60, 60])
    }

    @Test func otherAblyErrorsBackOff() async {
        let r = await run([[.line("event: error"), .line(#"data: {"code":50000}"#), .line("")]], tokens: 1)
        #expect(r.sleeps == [1])
    }

    @Test func backoffResetsAfterAMinuteLive() async {
        let r = await run([[.fail], [.fail], [.line(":keepalive"), .advance(61), .fail]], tokens: 3)
        #expect(r.sleeps == [1, 2, 1])
    }

    @Test func reconnectsBeforeTokenExpiry() async {
        // A 10-minute token: by 9 minutes in, the next line triggers a fresh token, no backoff.
        let r = await run([[.line(":keepalive"), .advance(9 * 60), .line(":keepalive"), .line(":keepalive")], []], tokens: 2, lifetime: 600)
        #expect(r.tokensIssued == 3)
        #expect(r.sleeps == [1]) // only after the script's last connection ends
        #expect(r.urls.count == 2)
    }

    @Test func passesLastEventWhenResumingQuickly() async {
        let r = await run([[.line("id: ev-9"), .line(created), .line(""), .fail], []], tokens: 2)
        #expect(r.urls.last?.absoluteString.hasSuffix("&lastEvent=ev-9") == true)
    }

    @Test func noLastEventAfterTwoMinutesAway() async {
        let r = await run([[.line("id: ev-9"), .line(created), .line(""), .advance(130), .fail], []], tokens: 2)
        #expect(r.urls.last?.absoluteString.contains("lastEvent") == false)
    }

    @Test func unauthorizedStopsTheClient() async {
        let r = await run([], tokens: 0)
        #expect(r.urls.isEmpty)
        #expect(r.sleeps.isEmpty)
    }

    @Test func onConnectSaysWhetherItIsAReconnect() async {
        let r = await run([[.line(":keepalive"), .fail], [.line(":keepalive")]], tokens: 2)
        #expect(r.connects == [false, true])
    }
}

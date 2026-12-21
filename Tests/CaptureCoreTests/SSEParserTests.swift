import Testing
@testable import CaptureCore
import CaptureTestSupport

struct SSEParserTests {
    private func feed(_ lines: [String]) -> [SSEMessage] {
        var parser = SSEParser()
        return lines.compactMap { parser.feed(line: $0) }
    }

    @Test func parsesMessageWithId() {
        #expect(feed(["id: abc", "event: message", #"data: {"type":"capture.created"}"#, ""])
                == [SSEMessage(id: "abc", event: "message", data: #"{"type":"capture.created"}"#)])
    }

    @Test func defaultsToMessageEvent() {
        #expect(feed(["data: x", ""]) == [SSEMessage(id: nil, event: "message", data: "x")])
    }

    @Test func ignoresKeepaliveComments() {
        #expect(feed([":keepalive", "", ":keepalive", ""]).isEmpty)
    }

    @Test func joinsMultiLineData() {
        #expect(feed(["data: one", "data: two", ""]).first?.data == "one\ntwo")
    }

    @Test func errorEventKeepsName() {
        #expect(feed(["event: error", #"data: {"code":40142}"#, ""]).first?.event == "error")
    }

    @Test func blankLineWithoutDataEmitsNothing() {
        #expect(feed(["id: only-an-id", ""]).isEmpty)
    }

    @Test func fieldStateResetsBetweenMessages() {
        let messages = feed(["event: error", "data: a", "", "data: b", ""])
        #expect(messages.map(\.event) == ["error", "message"])
    }

    @Test func idCarriesAcrossLaterMessagesUntilChanged() {
        // Per the SSE spec the last event id persists; we only need the one on each message we act on.
        let messages = feed(["id: 1", "data: a", "", "data: b", ""])
        #expect(messages.map(\.id) == ["1", "1"])
    }
}

struct RealtimeEventTests {
    @Test func parsesCaptureEvents() {
        #expect(RealtimeEvent.parse(#"{"type":"capture.deleted","publicId":"7fKq2ZxN9mWb4RtY"}"#)
                == RealtimeEvent(kind: .deleted, publicId: "7fKq2ZxN9mWb4RtY"))
        #expect(RealtimeEvent.parse(#"{"type":"settings.updated"}"#) == RealtimeEvent(kind: .settings, publicId: nil))
    }

    @Test(arguments: ["nope", "{}", #"{"type":"capture.created"}"#, #"{"type":"capture.created","publicId":"../x"}"#, #"{"type":"other","publicId":"7fKq2ZxN9mWb4RtY"}"#])
    func rejectsBadEvents(_ data: String) {
        #expect(RealtimeEvent.parse(data) == nil)
    }
}

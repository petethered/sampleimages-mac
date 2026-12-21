import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

struct AIPasteFormatterTests {
    let utc = TimeZone(identifier: "UTC")!
    // 2026-12-14 09:57:00 UTC
    let when = Date(timeIntervalSince1970: 1_797_242_220)

    @Test func fullBlock() {
        let r = CaptureRecord.sample(createdAt: when, ocr: "Error 502 Bad Gateway …", tags: ["terminal", "error message"],
                                     app: "Terminal", window: "ssh user@host")
        let out = AIPasteFormatter.format(r, link: "https://capture.sampleimages.com/i/7fKq2ZxN9mWb4RtY.png?t=…", timeZone: utc)
        #expect(out == """
        Screenshot (Terminal — "ssh user@host", 2026-12-14 09:57):
        https://capture.sampleimages.com/i/7fKq2ZxN9mWb4RtY.png?t=…
        Text in image: "Error 502 Bad Gateway …"
        Tags: terminal, error message
        """)
    }

    @Test func noWindowNoQuotes() {
        let r = CaptureRecord.sample(createdAt: when, app: "Preview", window: nil)
        #expect(AIPasteFormatter.format(r, link: "L", timeZone: utc).hasPrefix("Screenshot (Preview, 2026-12-14 09:57):\nL"))
    }

    @Test func noAppOrWindowJustDate() {
        let r = CaptureRecord.sample(createdAt: when, app: nil, window: nil)
        #expect(AIPasteFormatter.format(r, link: "L", timeZone: utc) == "Screenshot (2026-12-14 09:57):\nL")
    }

    @Test func browserAddsPageLine() {
        let r = CaptureRecord.sample(createdAt: when, app: "Safari", window: "Docs", url: "https://example.com/a")
        #expect(AIPasteFormatter.format(r, link: "L", timeZone: utc) == """
        Screenshot (Safari — "Docs", 2026-12-14 09:57):
        L
        Page: https://example.com/a
        """)
    }

    @Test func ocrTrimmedTo500WithEllipsis() {
        let r = CaptureRecord.sample(createdAt: when, ocr: String(repeating: "word\n\n  ", count: 200))
        let line = AIPasteFormatter.format(r, link: "L", timeZone: utc).components(separatedBy: "\n")[2]
        let quoted = line.dropFirst("Text in image: \"".count).dropLast()
        #expect(quoted.count == 501)
        #expect(quoted.hasSuffix("…"))
        #expect(!quoted.contains("  ") && !quoted.contains("\n"))
    }

    @Test func emptyOcrAndTagsOmitLines() {
        let r = CaptureRecord.sample(createdAt: when, ocr: "  \n ", tags: [], app: "Terminal")
        #expect(AIPasteFormatter.format(r, link: "L", timeZone: utc) == "Screenshot (Terminal, 2026-12-14 09:57):\nL")
    }

    @Test func atMostEightTags() {
        let r = CaptureRecord.sample(createdAt: when, tags: (1...12).map { "t\($0)" }, app: nil)
        #expect(AIPasteFormatter.format(r, link: "L", timeZone: utc).hasSuffix("Tags: t1, t2, t3, t4, t5, t6, t7, t8"))
    }

    @Test func clipboardKindSaysImage() {
        let r = CaptureRecord.sample(createdAt: when, kind: .clipboard, app: nil)
        #expect(AIPasteFormatter.format(r, link: "L", timeZone: utc).hasPrefix("Image ("))
    }
}

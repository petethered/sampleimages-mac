import AppKit
import Testing
@testable import CaptureCore
@testable import CapturePlatform
import CaptureTestSupport

@MainActor
struct ClipboardWriterTests {
    @Test func markedAsSelf() {
        let pasteboard = NSPasteboard(name: .init("capture-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let reported = Locked<[Int]>([])
        let writer = ClipboardWriter(pasteboard: pasteboard) { c in reported.mutate { $0.append(c) } }
        writer.copyString("hello")
        #expect(pasteboard.types?.contains(ClipboardWriter.selfType) == true)
        #expect(pasteboard.string(forType: .string) == "hello")
        #expect(reported.get() == [pasteboard.changeCount])
        writer.copyImage(Fixtures.encode(Fixtures.blocks(), as: .png))
        #expect(pasteboard.types?.contains(.png) == true)
        #expect(pasteboard.types?.contains(ClipboardWriter.selfType) == true)
        #expect(reported.get().last == pasteboard.changeCount)
    }

    @Test func eachWriteBumpsChangeCountOnce() {
        let pasteboard = NSPasteboard(name: .init("capture-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let writer = ClipboardWriter(pasteboard: pasteboard) { _ in }
        let before = pasteboard.changeCount
        writer.copyString("a")
        #expect(pasteboard.changeCount == before + 1)
        writer.copyImage(Fixtures.encode(Fixtures.blocks(), as: .png))
        #expect(pasteboard.changeCount == before + 2)
    }
}

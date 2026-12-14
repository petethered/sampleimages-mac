import AppKit
import Foundation
import Testing
@testable import CaptureCore

@MainActor
struct PasteboardWatcherTests {
    let pasteboard = NSPasteboard(name: .init("capture-tests-\(UUID().uuidString)"))
    let settings = AppSettings(defaults: UserDefaults(suiteName: "capture-tests-\(UUID().uuidString)")!)
    let png = Fixtures.encode(Fixtures.blocks(), as: .png)

    private func watcher(_ seen: Locked<[Data]>) -> PasteboardWatcher {
        PasteboardWatcher(pasteboard: pasteboard, settings: settings, frontmost: { nil },
                          onImage: { data in seen.mutate { $0.append(data) } })
    }

    @Test func emitsOnNewImage() {
        let seen = Locked<[Data]>([])
        let w = watcher(seen)
        w.poll()
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        w.poll()
        w.poll()
        #expect(seen.get().count == 1)
        #expect(seen.get().first == png)
        pasteboard.releaseGlobally()
    }

    @Test func ignoresWhatWasThereAtStart() {
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        let seen = Locked<[Data]>([])
        let w = watcher(seen)
        w.poll()
        #expect(seen.get().isEmpty)
        pasteboard.releaseGlobally()
    }

    @Test func ignoresSelfWrite() {
        let seen = Locked<[Data]>([])
        let w = watcher(seen)
        let writer = ClipboardWriter(pasteboard: pasteboard) { w.ignore(changeCount: $0) }
        writer.copyImage(png)
        w.poll()
        writer.copyString("https://capture.sampleimages.com/i/x.png")
        w.poll()
        #expect(seen.get().isEmpty)
        pasteboard.releaseGlobally()
    }

    @Test func ignoresWhilePaused() {
        let seen = Locked<[Data]>([])
        let w = watcher(seen)
        settings.paused = true
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        w.poll()
        settings.paused = false
        w.poll()
        #expect(seen.get().isEmpty)
        pasteboard.releaseGlobally()
    }

    @Test func ignoresConcealedImage() {
        let seen = Locked<[Data]>([])
        let w = watcher(seen)
        pasteboard.clearContents()
        pasteboard.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        pasteboard.setData(png, forType: .png)
        w.poll()
        #expect(seen.get().isEmpty)
        pasteboard.releaseGlobally()
    }

    @Test func readsImageFileURL() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "photo.png")
        try png.write(to: file)
        let seen = Locked<[Data]>([])
        let w = watcher(seen)
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL])
        w.poll()
        for _ in 0..<40 where seen.get().isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(seen.get().first == png)
        pasteboard.releaseGlobally()
    }
}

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
}


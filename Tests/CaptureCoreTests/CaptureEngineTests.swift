import AppKit
import Foundation
import Testing
@testable import CaptureCore

struct FakeAnalyzer: ImageAnalyzing {
    func analyze(_ image: CGImage) async -> ImageAnalysis { ImageAnalysis(ocr: "Error 502", tags: ["terminal"]) }
}

/// An engine wired to fakes: temp store, scripted API, private pasteboard, settable clock.
@MainActor
final class EngineHarness {
    let root = tempDir()
    let pasteboard = NSPasteboard(name: .init("capture-tests-\(UUID().uuidString)"))
    let settings = AppSettings(defaults: UserDefaults(suiteName: "capture-tests-\(UUID().uuidString)")!)
    let now = Locked(Date(timeIntervalSince1970: 1_797_000_000))
    let api: FakeAPI
    let store: LocalStore
    let queue: UploadQueue
    var engine: CaptureEngine!

    init(api: FakeAPI = FakeAPI()) {
        self.api = api
        store = LocalStore(root: root)
        let now = self.now
        queue = UploadQueue(store: store, api: api, clock: { now.get() }, sleep: { _ in })
        engine = CaptureEngine(
            settings: settings, store: store, queue: queue, api: api, analyzer: FakeAnalyzer(),
            context: ContextProvider(scripts: FakeScripts(reply: nil), windowTitle: { _ in "ssh user@host" }),
            writer: ClipboardWriter(pasteboard: pasteboard) { _ in },
            clock: { now.get() }, settle: { _ in })
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    let terminal = FrontApp(name: "Terminal", bundleID: "com.apple.Terminal", pid: 1)
    let png = Fixtures.encode(Fixtures.blocks(seed: 4), as: .png)

    func upload() async {
        let engine = self.engine!
        await queue.drain { r in await engine.recordDidChange(r) }
    }

    func advance(_ seconds: TimeInterval) { now.mutate { $0 = $0.addingTimeInterval(seconds) } }
    var clipboardString: String? { pasteboard.string(forType: .string) }

    /// Puts an uploaded record in the store whose links were fetched `age` seconds ago.
    func uploadedRecord(age: TimeInterval, remote: RemoteCapture) async throws -> CaptureRecord {
        var r = CaptureRecord.sample(createdAt: now.get(), status: .uploaded)
        r.remote = remote
        r.remoteFetchedAt = now.get().addingTimeInterval(-age)
        try await store.add(r, image: png, thumb: Data())
        await engine.reload()
        return r
    }
}

@MainActor
struct CaptureEngineTests {
    @Test func clipboardImageQueued() async {
        let h = EngineHarness()
        await h.engine.ingest(h.png, source: .clipboard, frontmost: h.terminal, filename: nil)
        #expect(h.engine.records.count == 1)
        let r = h.engine.records[0]
        #expect(r.status == .queued)
        #expect(r.kind == .clipboard)
        #expect(r.meta.app == "Terminal")
        #expect(r.meta.window == "ssh user@host")
        #expect(r.meta.ocr == "Error 502")
        #expect(r.meta.tags == ["terminal"])
        #expect(r.meta.kind == .clipboard)
        #expect(r.meta.createdAt == 1_797_000_000)
        #expect(FileManager.default.fileExists(atPath: h.store.thumbURL(for: r).path))
    }

    @Test func screenshotMarkedClipboardImageIsScreenshot() async {
        let h = EngineHarness()
        let shot = Fixtures.encode(Fixtures.blocks(seed: 5), as: .png, userComment: "Screenshot")
        await h.engine.ingest(shot, source: .clipboard, frontmost: h.terminal, filename: nil)
        #expect(h.engine.records.first?.kind == .screenshot)
        #expect(h.engine.records.first?.meta.kind == .screenshot)
    }

    @Test func folderAndHotkeyAreScreenshots() async {
        let h = EngineHarness()
        await h.engine.ingest(h.png, source: .folder, frontmost: nil, filename: "Screenshot 1.png")
        await h.engine.ingest(Fixtures.encode(Fixtures.blocks(seed: 9), as: .png), source: .hotkey, frontmost: nil, filename: nil)
        #expect(h.engine.records.allSatisfy { $0.kind == .screenshot })
        #expect(h.engine.records.contains { $0.meta.filename == "Screenshot 1.png" })
    }

    @Test func duplicatePixelsNotReingested() async {
        let h = EngineHarness()
        let image = Fixtures.blocks(seed: 6)
        await h.engine.ingest(Fixtures.encode(image, as: .png), source: .clipboard, frontmost: nil, filename: nil)
        await h.engine.ingest(Fixtures.encode(image, as: .tiff), source: .clipboard, frontmost: nil, filename: nil)
        #expect(h.engine.records.count == 1)
    }

    @Test func notAnImageIgnored() async {
        let h = EngineHarness()
        await h.engine.ingest(Data("hello".utf8), source: .clipboard, frontmost: nil, filename: nil)
        #expect(h.engine.records.isEmpty)
    }

    @Test func hotkeyCopiesURLWhenUploadedInTime() async {
        let h = EngineHarness()
        await h.engine.ingest(h.png, source: .hotkey, frontmost: h.terminal, filename: nil)
        h.advance(10)
        await h.upload()
        #expect(h.clipboardString == RemoteCapture.sample().url)
        #expect(h.engine.hudMessage == "✓ Link copied")
        #expect(h.engine.records.first?.copyURLWhenUploadedBy == nil)
    }

    @Test func scrollingLinkCopiedAfterLongUpload() async {
        let h = EngineHarness()
        await h.engine.ingest(h.png, source: .hotkey, frontmost: h.terminal, filename: nil, copyLink: .whenUploaded(clipboardChangeCount: h.pasteboard.changeCount))
        h.advance(300)
        await h.upload()
        #expect(h.clipboardString == RemoteCapture.sample().url)
        #expect(h.engine.hudMessage == "✓ Link copied")
    }

    @Test func scrollingLinkNotCopiedAfterClipboardChanged() async {
        let h = EngineHarness()
        await h.engine.ingest(h.png, source: .hotkey, frontmost: h.terminal, filename: nil, copyLink: .whenUploaded(clipboardChangeCount: h.pasteboard.changeCount))
        h.pasteboard.clearContents()
        h.pasteboard.setString("other", forType: .string)
        await h.upload()
        #expect(h.clipboardString == "other")
        #expect(h.engine.hudMessage == "Link ready in SampleImages")
    }

    @Test func scrollingLinkNotCopiedAfterCopyDuringAnalysis() async {
        let h = EngineHarness()
        let atDone = h.pasteboard.changeCount
        // Copied after Done, while the tall image was still being read.
        h.pasteboard.clearContents()
        h.pasteboard.setString("other", forType: .string)
        await h.engine.ingest(h.png, source: .hotkey, frontmost: h.terminal, filename: nil,
                              copyLink: .whenUploaded(clipboardChangeCount: atDone))
        await h.upload()
        #expect(h.clipboardString == "other")
    }

    @Test func scrollingStillUploadingSaysItWillCopy() async throws {
        let h = EngineHarness()
        let id = try #require(await h.engine.ingest(h.png, source: .hotkey, frontmost: h.terminal, filename: nil,
                                                    copyLink: .whenUploaded(clipboardChangeCount: h.pasteboard.changeCount)))
        await h.engine.hotkeyDeadlinePassed(id)
        #expect(h.engine.hudMessage == "Uploading… the link will be copied when it's done")
    }

    @Test func hotkeyCopiesChosenKind() async {
        let h = EngineHarness()
        h.settings.controlShift4Copies = .shareLink
        await h.engine.ingest(h.png, source: .hotkey, frontmost: h.terminal, filename: nil)
        await h.upload()
        #expect(h.clipboardString == RemoteCapture.sample().shareUrl)
        #expect(h.api.shared.get().first?.1 == true)
    }

    @Test func hotkeyLateUploadDoesNotTouchClipboard() async {
        let h = EngineHarness()
        await h.engine.ingest(h.png, source: .hotkey, frontmost: h.terminal, filename: nil)
        h.pasteboard.clearContents()
        h.pasteboard.setString("something the user copied since", forType: .string)
        h.advance(61)
        await h.upload()
        #expect(h.clipboardString == "something the user copied since")
        #expect(h.engine.hudMessage == "Link ready in SampleImages")
    }

    @Test func hotkeyFailureLeavesClipboard() async {
        let h = EngineHarness(api: FakeAPI(uploads: [.fail(.tooLarge)]))
        await h.engine.ingest(h.png, source: .hotkey, frontmost: h.terminal, filename: nil)
        await h.upload()
        #expect(h.clipboardString == nil)
        #expect(h.engine.hudMessage == "⚠ Upload failed: retry")
    }

    @Test func clipboardUploadDoesNotCopy() async {
        let h = EngineHarness()
        await h.engine.ingest(h.png, source: .clipboard, frontmost: h.terminal, filename: nil)
        await h.upload()
        #expect(h.clipboardString == nil)
        #expect(h.engine.records.first?.status == .uploaded)
    }

    @Test func copyURLUsesFreshLinkWithoutFetching() async throws {
        let h = EngineHarness()
        let r = try await h.uploadedRecord(age: 3600, remote: .sample(token: "fresh"))
        await h.engine.copyURL(r.id)
        #expect(h.clipboardString == RemoteCapture.sample(token: "fresh").url)
        #expect(h.api.fetched.get().isEmpty)
        #expect(h.engine.hudMessage == "✓ Link copied")
    }

    @Test func copyURLRefreshesStaleLink() async throws {
        let h = EngineHarness(api: FakeAPI(capture: .success(.sample(token: "new"))))
        let r = try await h.uploadedRecord(age: 2 * 86_400, remote: .sample(token: "old"))
        await h.engine.copyURL(r.id)
        #expect(h.api.fetched.get() == ["7fKq2ZxN9mWb4RtY"])
        #expect(h.clipboardString == RemoteCapture.sample(token: "new").url)
        #expect(await h.store.record(id: r.id)?.remote?.privateUrl.hasSuffix("t=new") == true)
    }

    @Test func copyURLOfflineNearExpiryRefuses() async throws {
        let h = EngineHarness(api: FakeAPI(capture: .failure(.network("notConnectedToInternet"))))
        let link = privateLink(expiry: h.now.get().addingTimeInterval(3 * 86_400))
        let remote = RemoteCapture(publicId: "7fKq2ZxN9mWb4RtY", url: link, shareUrl: "s", privateUrl: link, shared: false, createdAt: 1)
        let r = try await h.uploadedRecord(age: 27 * 86_400, remote: remote)
        await h.engine.copyURL(r.id)
        #expect(h.clipboardString == nil)
        #expect(h.engine.hudMessage == "Couldn't refresh the link: check your connection")
    }

    @Test func copyURLOfflineStillValidCopies() async throws {
        let h = EngineHarness(api: FakeAPI(capture: .failure(.network("notConnectedToInternet"))))
        let link = privateLink(expiry: h.now.get().addingTimeInterval(20 * 86_400))
        let remote = RemoteCapture(publicId: "7fKq2ZxN9mWb4RtY", url: link, shareUrl: "s", privateUrl: link, shared: false, createdAt: 1)
        let r = try await h.uploadedRecord(age: 2 * 86_400, remote: remote)
        await h.engine.copyURL(r.id)
        #expect(h.clipboardString == link)
    }

    @Test func copyShareMarksShared() async throws {
        let h = EngineHarness()
        let r = try await h.uploadedRecord(age: 60, remote: .sample())
        await h.engine.copyShareURL(r.id)
        #expect(h.api.shared.get().map(\.1) == [true])
        #expect(h.clipboardString == RemoteCapture.sample().shareUrl)
        #expect(await h.store.record(id: r.id)?.remote?.shared == true)
        // Always asks the server: the capture may have been unshared on the web since.
        await h.engine.copyShareURL(r.id)
        #expect(h.api.shared.get().count == 2)
    }

    @Test func copyAIPasteUsesFormatter() async throws {
        let h = EngineHarness()
        let r = try await h.uploadedRecord(age: 60, remote: .sample())
        await h.engine.copyAIPaste(r.id)
        #expect(h.clipboardString?.contains(RemoteCapture.sample().url) == true)
        #expect(h.clipboardString?.hasPrefix("Screenshot (Terminal") == true)
    }

    @Test func copyBeforeUploadDoesNothing() async {
        let h = EngineHarness()
        await h.engine.ingest(h.png, source: .clipboard, frontmost: nil, filename: nil)
        await h.engine.copyURL(h.engine.records[0].id)
        #expect(h.clipboardString == nil)
    }

    @Test func copyImagePutsPNG() async throws {
        let h = EngineHarness()
        await h.engine.ingest(h.png, source: .clipboard, frontmost: nil, filename: nil)
        await h.engine.copyImage(h.engine.records[0].id)
        #expect(h.pasteboard.data(forType: .png) == h.png)
        #expect(h.pasteboard.types?.contains(ClipboardWriter.selfType) == true)
    }

    @Test func searchMatchesAllTerms() async throws {
        let h = EngineHarness()
        var a = CaptureRecord.sample(createdAt: Date(timeIntervalSince1970: 1), ocr: "Bad Gateway", app: "Safari")
        a.status = .uploaded
        let b = CaptureRecord.sample(createdAt: Date(timeIntervalSince1970: 2), ocr: "All good", tags: ["error message"], app: "Terminal")
        try await h.store.add(a, image: Data(), thumb: Data())
        try await h.store.add(b, image: Data(), thumb: Data())
        await h.engine.reload()
        #expect(h.engine.search("gateway SAFARI").map(\.id) == [a.id])
        #expect(h.engine.search("error").map(\.id) == [b.id])
        #expect(h.engine.search("gateway terminal").isEmpty)
        #expect(h.engine.search("  ").map(\.id) == [b.id, a.id])
    }

    @Test func emptySearchGivesNewest20() async throws {
        let h = EngineHarness()
        for i in 0..<25 {
            try await h.store.add(.sample(createdAt: Date(timeIntervalSince1970: Double(i)), status: .uploaded), image: Data(), thumb: Data())
        }
        await h.engine.reload()
        #expect(h.engine.search("").count == 20)
    }

    @Test func pausedStillAllowsHotkey() async {
        let h = EngineHarness()
        h.settings.paused = true
        await h.engine.ingest(h.png, source: .hotkey, frontmost: nil, filename: nil)
        #expect(h.engine.records.count == 1)
    }

    @Test func duplicateHotkeyCopiesExistingLink() async {
        let h = EngineHarness()
        await h.engine.ingest(h.png, source: .clipboard, frontmost: nil, filename: nil)
        await h.upload()
        await h.engine.ingest(h.png, source: .hotkey, frontmost: nil, filename: nil)
        #expect(h.engine.records.count == 1)
        #expect(h.clipboardString == RemoteCapture.sample().url)
    }

    @Test func copyURLDeletedOnWebRefuses() async throws {
        let h = EngineHarness(api: FakeAPI(capture: .failure(.rejected(status: 404, message: "No such capture."))))
        let link = privateLink(expiry: h.now.get().addingTimeInterval(20 * 86_400))
        let remote = RemoteCapture(publicId: "7fKq2ZxN9mWb4RtY", url: link, shareUrl: "s", privateUrl: link, shared: false, createdAt: 1)
        let r = try await h.uploadedRecord(age: 2 * 86_400, remote: remote)
        await h.engine.copyURL(r.id)
        #expect(h.clipboardString == nil)
        #expect(h.engine.hudMessage == CaptureEngine.HUDMessage.deletedOnWeb)
    }

    @Test func copyURLSignedOutRefuses() async throws {
        let h = EngineHarness(api: FakeAPI(capture: .failure(.unauthorized)))
        let link = privateLink(expiry: h.now.get().addingTimeInterval(20 * 86_400))
        let remote = RemoteCapture(publicId: "7fKq2ZxN9mWb4RtY", url: link, shareUrl: "s", privateUrl: link, shared: false, createdAt: 1)
        let r = try await h.uploadedRecord(age: 2 * 86_400, remote: remote)
        await h.engine.copyURL(r.id)
        #expect(h.clipboardString == nil)
        #expect(h.engine.hudMessage == CaptureEngine.HUDMessage.signInToCopy)
    }

    @Test func shareFailureSaysSo() async throws {
        let h = EngineHarness(api: FakeAPI(capture: .failure(.network("notConnectedToInternet"))))
        let r = try await h.uploadedRecord(age: 60, remote: .sample())
        await h.engine.copyShareURL(r.id)
        #expect(h.clipboardString == nil)
        #expect(h.engine.hudMessage == CaptureEngine.HUDMessage.shareFailed)
    }

    @Test func concurrentDuplicateIngestsMakeOneRecord() async {
        let h = EngineHarness()
        async let a: UUID? = h.engine.ingest(h.png, source: .clipboard, frontmost: nil, filename: nil)
        async let b: UUID? = h.engine.ingest(h.png, source: .clipboard, frontmost: nil, filename: nil)
        _ = await (a, b)
        #expect(h.engine.records.count == 1)
    }

    @Test func hotkeyWhileSignedOutSaysSo() async {
        let h = EngineHarness()
        h.engine.signedIn = false
        await h.engine.ingest(h.png, source: .hotkey, frontmost: nil, filename: nil)
        #expect(h.engine.records.count == 1)
        #expect(h.engine.hudMessage == CaptureEngine.HUDMessage.signInForLink)
    }

    @Test func hotkeyHeldForVerificationSaysSo() async {
        let h = EngineHarness(api: FakeAPI(uploads: [.fail(.emailNotVerified)]))
        await h.engine.ingest(h.png, source: .hotkey, frontmost: nil, filename: nil)
        await h.upload()
        #expect(h.engine.hudMessage == CaptureEngine.HUDMessage.verifyForLink)
    }

    @Test func hotkeyStillUploadingAtDeadlineSaysSo() async {
        let h = EngineHarness()
        await h.engine.ingest(h.png, source: .hotkey, frontmost: nil, filename: nil)
        h.advance(61)
        await h.engine.hotkeyDeadlinePassed(h.engine.records[0].id)
        #expect(h.engine.hudMessage == CaptureEngine.HUDMessage.stillUploadingLink)
    }

    @Test func hotkeyDeadlineQuietOnceUploaded() async {
        let h = EngineHarness()
        await h.engine.ingest(h.png, source: .hotkey, frontmost: nil, filename: nil)
        await h.upload()
        h.advance(61)
        await h.engine.hotkeyDeadlinePassed(h.engine.records[0].id)
        #expect(h.engine.hudMessage == CaptureEngine.HUDMessage.linkCopied)
    }
}

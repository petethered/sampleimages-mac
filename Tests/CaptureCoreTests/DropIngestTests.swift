import AppKit
import Foundation
import Testing
@testable import CaptureCore

@MainActor
struct DropIngestTests {
    typealias HUD = CaptureEngine.HUDMessage

    func image(_ seed: Int, name: String? = nil, source: String? = nil) -> DroppedImage {
        DroppedImage(data: Fixtures.encode(Fixtures.blocks(seed: seed), as: .png), filename: name, sourceURL: source)
    }

    /// The uploaded link of the record with this file name.
    func url(_ h: EngineHarness, _ name: String) -> String? {
        h.engine.records.first { $0.meta.filename == name }?.remote?.url
    }

    @Test func oneDroppedImageCopiesItsLinkWhenUploaded() async {
        let h = EngineHarness()
        await h.engine.ingestDropped([image(1, name: "a.png")], skipped: 0, failedDownloads: 0, frontmost: nil)
        #expect(h.engine.hudMessage == HUD.uploadingWillCopy)
        #expect(h.clipboardString == nil)
        h.advance(5)
        await h.upload()
        #expect(h.clipboardString == RemoteCapture.sample().url)
        #expect(h.engine.hudMessage == "✓ Link copied")
    }

    @Test func severalImagesSayLinksWhileUploading() async {
        let h = EngineHarness()
        await h.engine.ingestDropped([image(1), image(2)], skipped: 0, failedDownloads: 0, frontmost: nil)
        #expect(h.engine.hudMessage == HUD.dropUploadingSeveral)
    }

    @Test func severalDroppedImagesCopyAllLinksInDropOrderOnce() async {
        let h = EngineHarness(api: FakeAPI(uploads: ["A", "B", "C"].map { .ok(UploadResult(capture: .sample(id: "id\($0)"), existing: false)) }))
        await h.engine.ingestDropped([image(1, name: "1.png"), image(2, name: "2.png"), image(3, name: "3.png")],
                                     skipped: 0, failedDownloads: 0, frontmost: nil)
        let before = h.pasteboard.changeCount
        await h.upload()
        let expected = ["1.png", "2.png", "3.png"].compactMap { url(h, $0) }
        #expect(expected.count == 3)
        #expect(Set(expected).count == 3)
        #expect(h.clipboardString == expected.joined(separator: "\n"))
        #expect(h.pasteboard.changeCount == before + 1)
        #expect(h.engine.hudMessage == "✓ 3 links copied")
    }

    @Test func alreadyCapturedImageCountsAsUploaded() async throws {
        let h = EngineHarness()
        let first = image(1, name: "a.png")
        await h.engine.ingest(first.data, source: .clipboard, frontmost: nil, filename: nil)
        await h.upload()
        h.pasteboard.clearContents()
        await h.engine.ingestDropped([first], skipped: 0, failedDownloads: 0, frontmost: nil)
        #expect(h.clipboardString == RemoteCapture.sample().url)
        #expect(h.engine.hudMessage == "✓ Link copied")
        #expect(h.engine.records.count == 1)
    }

    @Test func uploadAfterSixtySecondsCopiesNothingAndSaysLinksReady() async {
        let h = EngineHarness()
        await h.engine.ingestDropped([image(1)], skipped: 0, failedDownloads: 0, frontmost: nil)
        h.pasteboard.clearContents()
        h.pasteboard.setString("copied since", forType: .string)
        h.advance(61)
        await h.upload()
        #expect(h.clipboardString == "copied since")
        #expect(h.engine.hudMessage == HUD.linksReady)
    }

    @Test func oneFailureStillCopiesTheOthers() async {
        let h = EngineHarness(api: FakeAPI(uploads: [.fail(.tooLarge), .ok(UploadResult(capture: .sample(id: "good"), existing: false))]))
        await h.engine.ingestDropped([image(1, name: "1.png"), image(2, name: "2.png")], skipped: 0, failedDownloads: 0, frontmost: nil)
        await h.upload()
        let uploaded = h.engine.records.filter { $0.status == .uploaded }
        #expect(uploaded.count == 1)
        #expect(h.clipboardString == uploaded.first?.remote?.url)
        #expect(h.engine.hudMessage == "✓ Link copied")
    }

    @Test func allFailingCopiesNothing() async {
        let h = EngineHarness(api: FakeAPI(uploads: [.fail(.tooLarge)]))
        await h.engine.ingestDropped([image(1)], skipped: 0, failedDownloads: 0, frontmost: nil)
        await h.upload()
        #expect(h.clipboardString == nil)
        #expect(h.engine.hudMessage == HUD.uploadFailed)
    }

    @Test func noImagesSaysOnlyImages() async {
        let h = EngineHarness()
        await h.engine.ingestDropped([DroppedImage(data: Data("%PDF-1.4".utf8), filename: "a.pdf", sourceURL: nil)],
                                     skipped: 2, failedDownloads: 0, frontmost: nil)
        #expect(h.engine.records.isEmpty)
        #expect(h.engine.hudMessage == HUD.onlyImages)
    }

    @Test func failedDownloadWithNoImagesSaysCouldntDownload() async {
        let h = EngineHarness()
        await h.engine.ingestDropped([], skipped: 0, failedDownloads: 1, frontmost: nil)
        #expect(h.engine.hudMessage == HUD.downloadFailed)
    }

    @Test func droppedWhileSignedOutSaysSignInAndNeverCopies() async {
        let h = EngineHarness()
        h.engine.signedIn = false
        await h.engine.ingestDropped([image(1)], skipped: 0, failedDownloads: 0, frontmost: nil)
        #expect(h.engine.hudMessage == HUD.signInForLink)
        #expect(h.engine.records.count == 1)
        h.engine.signedIn = true
        await h.upload()
        #expect(h.clipboardString == nil)
    }

    @Test func heldForVerificationSaysVerifyAndNeverCopies() async {
        let h = EngineHarness(api: FakeAPI(uploads: [.fail(.emailNotVerified)]))
        await h.engine.ingestDropped([image(1)], skipped: 0, failedDownloads: 0, frontmost: nil)
        await h.upload()
        #expect(h.engine.hudMessage == HUD.verifyForLink)
        #expect(h.clipboardString == nil)
    }

    @Test func sourceURLBecomesTheContextURL() async {
        let h = EngineHarness()
        await h.engine.ingestDropped([image(1, name: "cat.png", source: "https://img.example.com/cat.png")],
                                     skipped: 0, failedDownloads: 0, frontmost: h.terminal)
        let r = h.engine.records[0]
        #expect(r.meta.url == "https://img.example.com/cat.png")
        #expect(r.meta.app == "Terminal")
    }

    @Test func droppedRecordsKeepFilenameAndSourceDropped() async {
        let h = EngineHarness()
        await h.engine.ingestDropped([image(1, name: "diagram.png")], skipped: 0, failedDownloads: 0, frontmost: nil)
        let r = h.engine.records[0]
        #expect(r.source == .dropped)
        #expect(r.meta.filename == "diagram.png")
        #expect(r.kind == .clipboard)
    }

    @Test func screenshotExifMakesKindScreenshot() async {
        let h = EngineHarness()
        let shot = Fixtures.encode(Fixtures.blocks(seed: 7), as: .png, userComment: "Screenshot")
        await h.engine.ingestDropped([DroppedImage(data: shot, filename: "Screenshot.png", sourceURL: nil)],
                                     skipped: 0, failedDownloads: 0, frontmost: nil)
        #expect(h.engine.records[0].kind == .screenshot)
    }

    @Test func dropDeadlinePassingWhileUploadingSaysLinksReady() async {
        let h = EngineHarness()
        await h.engine.ingestDropped([image(1)], skipped: 0, failedDownloads: 0, frontmost: nil)
        h.advance(61)
        await h.engine.expireDropBatches()
        #expect(h.engine.hudMessage == HUD.linksReady)
        await h.upload()
        #expect(h.clipboardString == nil)
    }
}

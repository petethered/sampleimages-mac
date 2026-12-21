import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import CaptureCore
@testable import CapturePlatform
import CaptureTestSupport

@MainActor
struct DropReaderTests {
    let pasteboard = NSPasteboard(name: .init("capture-drop-tests-\(UUID().uuidString)"))
    let dir = tempDir()
    let png = Fixtures.encode(Fixtures.blocks(seed: 1), as: .png)
    let tiff = Fixtures.encode(Fixtures.blocks(seed: 2), as: .tiff)

    func file(_ name: String, _ data: Data) -> URL {
        let url = dir.appending(path: name)
        try! data.write(to: url)
        return url
    }

    func put(_ items: [NSPasteboardItem]) {
        pasteboard.clearContents()
        pasteboard.writeObjects(items)
    }

    func fileItem(_ url: URL) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        return item
    }

    func images(_ items: [DropItem]) -> [DroppedImage] {
        items.compactMap { if case .image(let i) = $0 { i } else { nil } }
    }

    @Test func readsImageFilesInOrderWithNames() {
        put([fileItem(file("b.png", png)), fileItem(file("a.tiff", tiff))])
        let (items, skipped) = DropReader.items(from: pasteboard)
        #expect(skipped == 0)
        #expect(images(items).map(\.filename) == ["b.png", "a.tiff"])
        #expect(images(items).first?.data == png)
        #expect(images(items).allSatisfy { $0.sourceURL == nil })
    }

    @Test func readsRawPNGAndTIFFDataWithSourceURL() {
        let a = NSPasteboardItem()
        a.setData(png, forType: .png)
        a.setString("https://img.example.com/cat.png", forType: .URL)
        let b = NSPasteboardItem()
        b.setData(tiff, forType: .tiff)
        put([a, b])
        let found = images(DropReader.items(from: pasteboard).items)
        #expect(found.map(\.data) == [png, tiff])
        #expect(found.map(\.sourceURL) == ["https://img.example.com/cat.png", nil])
    }

    @Test func promiseItemsAreListedAsPromises() {
        let item = NSPasteboardItem()
        item.setData(Data("x".utf8), forType: NSPasteboard.PasteboardType(NSFilePromiseReceiver.readableDraggedTypes[0]))
        item.setString("https://img.example.com/promised.png", forType: .URL)
        put([item])
        let (items, _) = DropReader.items(from: pasteboard)
        #expect(items.count == 1)
        guard case .promise(let index, let source) = items[0] else { Issue.record("not a promise"); return }
        #expect(index == 0)
        #expect(source == "https://img.example.com/promised.png")
    }

    @Test func promisesAreNumberedByEveryItemThatCarriesOne() {
        let promiseType = NSPasteboard.PasteboardType(NSFilePromiseReceiver.readableDraggedTypes[0])
        let first = NSPasteboardItem()
        first.setData(png, forType: .png)
        first.setData(Data("x".utf8), forType: promiseType)
        let second = NSPasteboardItem()
        second.setData(Data("y".utf8), forType: promiseType)
        put([first, second])
        let (items, _) = DropReader.items(from: pasteboard)
        guard case .promise(let index, _) = items.last else { Issue.record("second isn't a promise"); return }
        #expect(index == 1)
    }

    @Test func acceptsByTypeAloneWithoutReading() {
        let item = NSPasteboardItem()
        item.setString("hello", forType: .string)
        put([item])
        #expect(!DropReader.mightAccept(pasteboard))
        put([fileItem(file("a.png", png))])
        #expect(DropReader.mightAccept(pasteboard))
    }

    @Test func dataURLIsDecoded() {
        let item = NSPasteboardItem()
        item.setString("data:image/png;base64,\(png.base64EncodedString())", forType: .URL)
        put([item])
        let found = images(DropReader.items(from: pasteboard).items)
        #expect(found.first?.data == png)
        #expect(found.first?.sourceURL == nil)
    }

    @Test func httpURLBecomesRemote() {
        let item = NSPasteboardItem()
        item.setString("https://img.example.com/dog.jpg", forType: .URL)
        put([item])
        let (items, _) = DropReader.items(from: pasteboard)
        guard case .remote(let url) = items.first else { Issue.record("not remote"); return }
        #expect(url.absoluteString == "https://img.example.com/dog.jpg")
    }

    @Test func skipsPDFsFoldersTextAndOtherSchemes() {
        let folder = dir.appending(path: "folder")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = NSPasteboardItem()
        text.setString("hello", forType: .string)
        let ftp = NSPasteboardItem()
        ftp.setString("ftp://x.example/a.png", forType: .URL)
        let js = NSPasteboardItem()
        js.setString("javascript:alert(1)", forType: .URL)
        put([fileItem(file("doc.pdf", Data("%PDF-1.4".utf8))), fileItem(folder), text, ftp, js])
        let (items, skipped) = DropReader.items(from: pasteboard)
        #expect(items.isEmpty)
        #expect(skipped == 5)
    }

    @Test func mixedDropKeepsOrder() {
        let remote = NSPasteboardItem()
        remote.setString("https://img.example.com/2.png", forType: .URL)
        put([fileItem(file("1.png", png)), fileItem(file("x.pdf", Data("%PDF".utf8))), remote])
        let (items, skipped) = DropReader.items(from: pasteboard)
        #expect(skipped == 1)
        #expect(items.count == 2)
        if case .image(let first) = items[0] { #expect(first.filename == "1.png") } else { Issue.record("first isn't the file") }
        if case .remote = items[1] {} else { Issue.record("second isn't remote") }
    }

    @Test func neverModifiesTheSourceFile() throws {
        let url = file("keep.png", png)
        let before = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        put([fileItem(url)])
        _ = DropReader.items(from: pasteboard)
        let after = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        #expect(before == after)
        #expect(try Data(contentsOf: url) == png)
    }
}


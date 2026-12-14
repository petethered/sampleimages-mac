import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import CaptureCore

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

struct FakeFetcher: RemoteImageFetching {
    let answers: [String: Result<Data, RemoteImageFetcher.Failure>]
    func fetch(_ url: URL) async throws -> Data { try answers[url.absoluteString, default: .failure(.unreachable)].get() }
}

struct FakePromise: PromiseReceiving {
    let name: String
    let data: Data
    func receive(into directory: URL) async throws -> [URL] {
        let url = directory.appending(path: name)
        try data.write(to: url)
        return [url]
    }
}

struct DropLoaderTests {
    let png = Fixtures.encode(Fixtures.blocks(seed: 3), as: .png)

    @Test func downloadsRemoteItemsKeepingTheirAddressAndOrder() async {
        let local = DroppedImage(data: Data([1]), filename: "a.png", sourceURL: nil)
        let fetcher = FakeFetcher(answers: ["https://img.example.com/b.png": .success(png)])
        let result = await DropLoader.load([.image(local), .remote(URL(string: "https://img.example.com/b.png")!)], promises: [], fetcher: fetcher)
        #expect(result.images.map(\.filename) == ["a.png", "b.png"])
        #expect(result.images[1].sourceURL == "https://img.example.com/b.png")
        #expect(result.images[1].data == png)
        #expect(result.failedDownloads == 0)
    }

    @Test func failedDownloadsAreCounted() async {
        let result = await DropLoader.load([.remote(URL(string: "https://img.example.com/gone.png")!)], promises: [], fetcher: FakeFetcher(answers: [:]))
        #expect(result.images.isEmpty)
        #expect(result.failedDownloads == 1)
    }

    @Test func nonImageDownloadIsSkipped() async {
        let fetcher = FakeFetcher(answers: ["https://x.example/page": .failure(.notImage)])
        let result = await DropLoader.load([.remote(URL(string: "https://x.example/page")!)], promises: [], fetcher: fetcher)
        #expect(result.skipped == 1)
        #expect(result.failedDownloads == 0)
    }

    @Test func promisedFilesAreReadAndTheirFolderRemoved() async throws {
        let promise = FakePromise(name: "photo.png", data: png)
        let result = await DropLoader.load([.promise(index: 0, sourceURL: "https://img.example.com/photo.png")], promises: [promise], fetcher: FakeFetcher(answers: [:]))
        #expect(result.images.map(\.filename) == ["photo.png"])
        #expect(result.images.first?.data == png)
        #expect(result.images.first?.sourceURL == "https://img.example.com/photo.png")
        let left = FileManager.default.enumerator(at: DropLoader.promiseRoot, includingPropertiesForKeys: nil)?
            .compactMap { ($0 as? URL)?.lastPathComponent } ?? []
        #expect(!left.contains("photo.png"))
    }

    @Test func promisedNonImageIsSkipped() async {
        let promise = FakePromise(name: "notes.txt", data: Data("hi".utf8))
        let result = await DropLoader.load([.promise(index: 0, sourceURL: nil)], promises: [promise], fetcher: FakeFetcher(answers: [:]))
        #expect(result.images.isEmpty)
        #expect(result.skipped == 1)
    }
}

struct RemoteImageFetcherTests {
    @Test func onlyPublicAddressesCount() {
        for ip in ["127.0.0.1", "10.1.2.3", "172.16.0.1", "192.168.1.1", "169.254.169.254", "100.64.0.1", "0.0.0.0",
                   "224.0.0.1", "::1", "::", "fc00::1", "fe80::1", "::ffff:127.0.0.1", "::ffff:10.0.0.1", "not-an-ip"] {
            #expect(!RemoteImageFetcher.isPublic(ip), "\(ip)")
        }
        #expect(RemoteImageFetcher.isPublic("93.184.216.34"))
        #expect(RemoteImageFetcher.isPublic("2606:2800:220:1::"))
    }

    @Test func refusesSchemesPortsCredentialsAndLongURLs() async {
        let fetcher = RemoteImageFetcher(resolver: { _ in ["93.184.216.34"] })
        for address in ["ftp://x.example/a.png", "file:///etc/passwd", "https://u:p@x.example/a.png",
                        "https://x.example:8443/a.png", "https://x.example/" + String(repeating: "a", count: 4000)] {
            await #expect(throws: RemoteImageFetcher.Failure.refused, "\(address)") {
                try await fetcher.fetch(URL(string: address)!)
            }
        }
    }

    @Test func refusesHostsResolvingToPrivateAddresses() async {
        let fetcher = RemoteImageFetcher(resolver: { host in host == "sneaky.example" ? ["93.184.216.34", "10.0.0.5"] : [] })
        await #expect(throws: RemoteImageFetcher.Failure.refused) { try await fetcher.fetch(URL(string: "https://sneaky.example/a.png")!) }
        await #expect(throws: RemoteImageFetcher.Failure.refused) { try await fetcher.fetch(URL(string: "http://127.0.0.1/a.png")!) }
        await #expect(throws: RemoteImageFetcher.Failure.unreachable) { try await fetcher.fetch(URL(string: "https://nowhere.example/a.png")!) }
    }

    @Test func recognisesImageBytes() {
        #expect(RemoteImageFetcher.looksLikeImage(Fixtures.encode(Fixtures.blocks(seed: 1), as: .png)))
        #expect(RemoteImageFetcher.looksLikeImage(Data([0xFF, 0xD8, 0xFF, 0xE0])))
        #expect(RemoteImageFetcher.looksLikeImage(Data("RIFF\0\0\0\0WEBPVP8 ".utf8)))
        #expect(!RemoteImageFetcher.looksLikeImage(Data("<!doctype html>".utf8)))
    }
}

import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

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
        let promise = PendingPromise(FakePromise(name: "photo.png", data: png))
        let result = await DropLoader.load([.promise(index: 0, sourceURL: "https://img.example.com/photo.png")], promises: [promise], fetcher: FakeFetcher(answers: [:]))
        #expect(result.images.map(\.filename) == ["photo.png"])
        #expect(result.images.first?.data == png)
        #expect(result.images.first?.sourceURL == "https://img.example.com/photo.png")
        #expect(!FileManager.default.fileExists(atPath: promise.folder.path))
    }

    @Test func promisedNonImageIsSkipped() async {
        let promise = PendingPromise(FakePromise(name: "notes.txt", data: Data("hi".utf8)))
        let result = await DropLoader.load([.promise(index: 0, sourceURL: nil)], promises: [promise], fetcher: FakeFetcher(answers: [:]))
        #expect(result.images.isEmpty)
        #expect(result.skipped == 1)
    }

    @Test func promisedImageWithoutAnExtensionIsKept() async {
        let promise = PendingPromise(FakePromise(name: "photo", data: png))
        let result = await DropLoader.load([.promise(index: 0, sourceURL: nil)], promises: [promise], fetcher: FakeFetcher(answers: [:]))
        #expect(result.images.count == 1)
    }

    @Test func aStalledPromiseTimesOutAsAFailedDownload() async {
        let promise = PendingPromise(StalledPromise())
        let result = await DropLoader.load([.promise(index: 0, sourceURL: nil)], promises: [promise],
                                           fetcher: FakeFetcher(answers: [:]), promiseTimeout: .milliseconds(50))
        #expect(result.images.isEmpty)
        #expect(result.failedDownloads == 1)
        #expect(!FileManager.default.fileExists(atPath: promise.folder.path))
    }
}


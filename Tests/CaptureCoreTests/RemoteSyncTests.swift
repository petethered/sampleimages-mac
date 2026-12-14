import Foundation
import Testing
@testable import CaptureCore

/// Captures made elsewhere (another Mac, the web) arriving over the realtime channel.
@MainActor
struct RemoteSyncTests {
    let h = EngineHarness()

    /// A capture as the API returns it, with context, whose private link serves `image`.
    func remote(_ id: String, image: Data, app: String = "Figma", createdAt: Int = 1_797_000_100) -> RemoteCapture {
        var c = RemoteCapture.sample(id: id)
        c.createdAt = createdAt
        c.kind = .screenshot
        c.context = RemoteContext(app: app, window: "Board", url: nil, ocr: "Sprint plan", tags: ["diagram"])
        h.api.byId.mutate { $0[id] = .success(c) }
        h.api.downloads.mutate { $0[c.privateUrl] = image }
        return c
    }

    func otherImage(_ seed: Int) -> Data { Fixtures.encode(Fixtures.blocks(seed: seed), as: .png) }

    func created(_ id: String) -> RealtimeEvent { RealtimeEvent(kind: .created, publicId: id) }

    func records() async -> [CaptureRecord] { await h.store.records() }

    @Test func createdFromAnotherMacAddsRecordWithImageAndThumb() async throws {
        let c = remote("AAAAAAAAAAAAAAAA", image: otherImage(7))
        await h.engine.apply(created(c.publicId))
        await h.engine.waitForRemoteWork()
        let all = await records()
        #expect(all.count == 1)
        let r = try #require(all.first)
        #expect(r.source == .remote)
        #expect(r.status == .uploaded)
        #expect(r.remote?.publicId == c.publicId)
        #expect(r.meta.app == "Figma")
        #expect(FileManager.default.fileExists(atPath: h.store.imageURL(for: r).path))
        #expect(FileManager.default.fileExists(atPath: h.store.thumbURL(for: r).path))
        #expect(h.engine.records.count == 1)
    }

    @Test func createdForKnownPublicIdDoesNothing() async throws {
        _ = try await h.uploadedRecord(age: 0, remote: .sample(id: "BBBBBBBBBBBBBBBB"))
        await h.engine.apply(created("BBBBBBBBBBBBBBBB"))
        await h.engine.waitForRemoteWork()
        #expect(await records().count == 1)
        #expect(h.api.downloaded.get().isEmpty)
    }

    @Test func ownUploadEchoBeforeResponseMakesOneRecord() async throws {
        // This Mac is still uploading these pixels when the server's event arrives.
        h.api.uploads.set([.ok(UploadResult(capture: .sample(id: "CCCCCCCCCCCCCCCC"), existing: false))])
        await h.engine.ingest(h.png, source: .clipboard, frontmost: h.terminal, filename: nil)
        _ = remote("CCCCCCCCCCCCCCCC", image: h.png)
        await h.engine.apply(created("CCCCCCCCCCCCCCCC"))
        await h.engine.waitForRemoteWork()
        await h.upload()
        let all = await records()
        #expect(all.count == 1)
        #expect(all.first?.source == .clipboard)
        #expect(all.first?.remote?.publicId == "CCCCCCCCCCCCCCCC")
    }

    @Test func uploadSuccessRemovesDuplicateRemoteRecord() async throws {
        // The remote copy landed first (different pixels on the wire, same capture on the server).
        let c = remote("DDDDDDDDDDDDDDDD", image: otherImage(9))
        await h.engine.apply(created(c.publicId))
        await h.engine.waitForRemoteWork()
        h.api.uploads.set([.ok(UploadResult(capture: .sample(id: "DDDDDDDDDDDDDDDD"), existing: true))])
        await h.engine.ingest(h.png, source: .clipboard, frontmost: h.terminal, filename: nil)
        await h.upload()
        let all = await records()
        #expect(all.count == 1)
        #expect(all.first?.source == .clipboard)
    }

    @Test func updatedRefreshesLinksAndShared() async throws {
        let r = try await h.uploadedRecord(age: 3600, remote: .sample(id: "EEEEEEEEEEEEEEEE"))
        h.api.byId.mutate { $0["EEEEEEEEEEEEEEEE"] = .success(.sample(id: "EEEEEEEEEEEEEEEE", token: "fresh", shared: true)) }
        await h.engine.apply(RealtimeEvent(kind: .updated, publicId: "EEEEEEEEEEEEEEEE"))
        await h.engine.waitForRemoteWork()
        let updated = await h.store.record(id: r.id)
        #expect(updated?.remote?.shared == true)
        #expect(updated?.remote?.privateUrl.hasSuffix("?t=fresh") == true)
        #expect(updated?.remoteFetchedAt == h.now.get())
    }

    @Test func deletedRemovesRecordAndFiles() async throws {
        let r = try await h.uploadedRecord(age: 0, remote: .sample(id: "FFFFFFFFFFFFFFFF"))
        let image = h.store.imageURL(for: r)
        #expect(FileManager.default.fileExists(atPath: image.path))
        await h.engine.apply(RealtimeEvent(kind: .deleted, publicId: "FFFFFFFFFFFFFFFF"))
        await h.engine.waitForRemoteWork()
        #expect(await records().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: image.path))
        #expect(h.engine.records.isEmpty)
        #expect(image.path.hasPrefix(h.root.path))
    }

    @Test func deletedUnknownIsIgnored() async throws {
        _ = try await h.uploadedRecord(age: 0, remote: .sample(id: "GGGGGGGGGGGGGGGG"))
        await h.engine.apply(RealtimeEvent(kind: .deleted, publicId: "HHHHHHHHHHHHHHHH"))
        await h.engine.waitForRemoteWork()
        #expect(await records().count == 1)
    }

    @Test func notFoundWhileFetchingIsIgnored() async throws {
        h.api.byId.mutate { $0["IIIIIIIIIIIIIIII"] = .failure(.rejected(status: 404, message: "gone")) }
        await h.engine.apply(created("IIIIIIIIIIIIIIII"))
        await h.engine.waitForRemoteWork()
        #expect(await records().isEmpty)
    }

    @Test func catchUpAddsOnlyMissingNewerCaptures() async throws {
        let known = try await h.uploadedRecord(age: 0, remote: .sample(id: "JJJJJJJJJJJJJJJJ"))
        let oldest = Int(known.createdAt.timeIntervalSince1970)
        let newer = remote("KKKKKKKKKKKKKKKK", image: otherImage(11), createdAt: oldest + 60)
        let older = remote("LLLLLLLLLLLLLLLL", image: otherImage(12), createdAt: oldest - 60)
        var knownRemote = RemoteCapture.sample(id: "JJJJJJJJJJJJJJJJ")
        knownRemote.createdAt = oldest
        h.api.recent.set([newer, knownRemote, older])
        await h.engine.catchUp()
        await h.engine.waitForRemoteWork()
        let ids = await records().compactMap(\.remote?.publicId)
        #expect(Set(ids) == ["JJJJJJJJJJJJJJJJ", "KKKKKKKKKKKKKKKK"])
    }

    @Test func catchUpOnAnEmptyStoreTakesTheNewest() async throws {
        h.api.recent.set([remote("MMMMMMMMMMMMMMMM", image: otherImage(13))])
        await h.engine.catchUp()
        await h.engine.waitForRemoteWork()
        #expect(await records().count == 1)
    }

    @Test func atMostTwoDownloadsAtOnce() async throws {
        h.api.downloadDelay.set(.milliseconds(40))
        let ids = ["NNNNNNNNNNNNNNN1", "NNNNNNNNNNNNNNN2", "NNNNNNNNNNNNNNN3", "NNNNNNNNNNNNNNN4", "NNNNNNNNNNNNNNN5"]
        for (i, id) in ids.enumerated() { _ = remote(id, image: otherImage(20 + i)) }
        for id in ids { await h.engine.apply(created(id)) }
        await h.engine.waitForRemoteWork()
        #expect(h.api.peakDownloads.get() <= 2)
        #expect(await records().count == 5)
    }

    @Test func remoteContextFeedsAIPasteAndSearch() async throws {
        let c = remote("OOOOOOOOOOOOOOOO", image: otherImage(30))
        await h.engine.apply(created(c.publicId))
        await h.engine.waitForRemoteWork()
        #expect(h.engine.search("sprint").count == 1)
        let r = try #require(await records().first)
        await h.engine.copyAIPaste(r.id)
        #expect(h.clipboardString?.hasPrefix(#"Screenshot (Figma — "Board", "#) == true)
        #expect(h.clipboardString?.contains(#"Text in image: "Sprint plan""#) == true)
    }

    @Test func remoteRecordsSayWhereTheyCameFrom() async throws {
        let c = remote("PPPPPPPPPPPPPPPP", image: otherImage(31))
        await h.engine.apply(created(c.publicId))
        await h.engine.waitForRemoteWork()
        #expect(try #require(await records().first).source == .remote)
    }
}

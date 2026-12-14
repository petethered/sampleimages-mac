import Foundation
import Testing
@testable import CaptureCore

struct LocalStoreTests {
    @Test func persistsAcrossReload() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let record = CaptureRecord.sample(ocr: "hello")
        try await LocalStore(root: root).add(record, image: Data("img".utf8), thumb: Data("th".utf8))

        let reloaded = LocalStore(root: root)
        let records = await reloaded.records()
        #expect(records.map(\.id) == [record.id])
        #expect(records.first?.meta.ocr == "hello")
        let imageURL = await reloaded.imageURL(for: record)
        #expect(try Data(contentsOf: imageURL) == Data("img".utf8))
    }

    @Test func newestFirst() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalStore(root: root)
        let old = CaptureRecord.sample(createdAt: Date(timeIntervalSince1970: 100))
        let new = CaptureRecord.sample(createdAt: Date(timeIntervalSince1970: 200))
        try await store.add(new, image: Data(), thumb: Data())
        try await store.add(old, image: Data(), thumb: Data())
        #expect(await store.records().map(\.id) == [new.id, old.id])
    }

    @Test func prunesToFiftyKeepsUnuploaded() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalStore(root: root)
        let queued = CaptureRecord.sample(createdAt: Date(timeIntervalSince1970: 1), status: .queued)
        try await store.add(queued, image: Data("q".utf8), thumb: Data())
        var uploaded: [CaptureRecord] = []
        for i in 0..<55 {
            let r = CaptureRecord.sample(createdAt: Date(timeIntervalSince1970: Double(1000 + i)), status: .uploaded)
            uploaded.append(r)
            try await store.add(r, image: Data("i".utf8), thumb: Data("t".utf8))
        }
        let ids = Set(await store.records().map(\.id))
        #expect(ids.count == 51)
        #expect(ids.contains(queued.id))
        let pruned = uploaded.prefix(5)
        for r in pruned {
            #expect(!ids.contains(r.id))
            #expect(!FileManager.default.fileExists(atPath: await store.imageURL(for: r).path))
            #expect(!FileManager.default.fileExists(atPath: await store.thumbURL(for: r).path))
        }
        #expect(FileManager.default.fileExists(atPath: await store.imageURL(for: queued).path))
    }

    @Test func findsByPixelHash() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalStore(root: root)
        let r = CaptureRecord.sample(pixelHash: "abc123")
        try await store.add(r, image: Data(), thumb: Data())
        #expect(await store.record(withPixelHash: "abc123")?.id == r.id)
        #expect(await store.record(withPixelHash: "nope") == nil)
    }

    @Test func updatePersists() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let r = CaptureRecord.sample()
        try await LocalStore(root: root).add(r, image: Data(), thumb: Data())
        try await LocalStore(root: root).update(r.id) { $0.status = .failed("Too big") }
        #expect(await LocalStore(root: root).records().first?.status == .failed("Too big"))
    }

    @Test func queuedSurvivesRestart() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let r = CaptureRecord.sample(status: .uploading)
        try await LocalStore(root: root).add(r, image: Data(), thumb: Data())
        #expect(await LocalStore(root: root).records().first?.status == .queued)
    }
}

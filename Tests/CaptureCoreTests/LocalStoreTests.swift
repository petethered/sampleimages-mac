import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

struct LocalStoreTests {
    @Test func persistsAcrossReload() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let record = CaptureRecord.sample(ocr: "hello")
        try await LocalStore(root: root).add(record, image: Data("img".utf8), thumb: Data("th".utf8))

        let reloaded = LocalStore(root: root)
        let records = await reloaded.records()
        #expect(records.map(\.id) == [record.id])
        #expect(records.first?.meta.ocr == "hello")
        let imageURL = reloaded.imageURL(for: record)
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
            #expect(!FileManager.default.fileExists(atPath: store.imageURL(for: r).path))
            #expect(!FileManager.default.fileExists(atPath: store.thumbURL(for: r).path))
        }
        #expect(FileManager.default.fileExists(atPath: store.imageURL(for: queued).path))
    }

    @Test func unreadableRecordsAreSetAsideNotOverwritten() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let garbage = Data("{ not json".utf8)
        try garbage.write(to: root.appending(path: "records.json"))
        let store = LocalStore(root: root)
        #expect(await store.records().isEmpty)
        #expect(try Data(contentsOf: root.appending(path: "records.json.bad")) == garbage)
    }

    @Test func failedSaveChangesNothing() async throws {
        let root = tempDir(); defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        let store = LocalStore(root: root)
        var first: [CaptureRecord] = []
        for i in 0..<LocalStore.keep {
            let r = CaptureRecord.sample(createdAt: Date(timeIntervalSince1970: Double(1000 + i)), status: .uploaded)
            first.append(r)
            try await store.add(r, image: Data("i".utf8), thumb: Data("t".utf8))
        }
        // records.json can't be written any more; images/ and thumbs/ still can.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        let extra = CaptureRecord.sample(createdAt: Date(timeIntervalSince1970: 5000), status: .uploaded)
        await #expect(throws: (any Error).self) { try await store.add(extra, image: Data("x".utf8), thumb: Data("y".utf8)) }

        #expect(await store.records().count == LocalStore.keep)
        #expect(await store.record(id: extra.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: store.imageURL(for: extra).path))
        // The oldest would have been pruned; with the save failed its files are still there.
        #expect(FileManager.default.fileExists(atPath: store.imageURL(for: first[0]).path))
    }

    @Test func storeIsPrivateToTheUser() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalStore(root: root)
        let record = CaptureRecord.sample()
        try await store.add(record, image: Data("img".utf8), thumb: Data("th".utf8))
        func mode(_ url: URL) throws -> Int {
            (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int ?? 0) & 0o777
        }
        #expect(try mode(root) == 0o700)
        #expect(try mode(root.appending(path: "records.json")) == 0o600)
        #expect(try mode(store.imageURL(for: record)) == 0o600)
        #expect(try mode(store.thumbURL(for: record)) == 0o600)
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

import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

/// Deleting a capture from the menu: on the server first, then here. Never the screenshot folder.
@MainActor
struct DeleteCaptureTests {
    let h = EngineHarness()

    @Test func uploadedCaptureIsDeletedOnTheServerThenHere() async throws {
        let r = try await h.uploadedRecord(age: 0, remote: .sample(id: "DDDDDDDDDDDDDDDD"))
        let image = h.store.imageURL(for: r)
        #expect(await h.engine.delete(r.id))
        #expect(h.api.deleted.get() == ["DDDDDDDDDDDDDDDD"])
        #expect(await h.store.records().isEmpty)
        #expect(h.engine.records.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: image.path))
        #expect(image.path.hasPrefix(h.root.path))
    }

    @Test func alreadyGoneOnTheServerStillGoesHere() async throws {
        let r = try await h.uploadedRecord(age: 0, remote: .sample(id: "EEEEEEEEEEEEEEEE"))
        h.api.deleteError.set(.rejected(status: 404, message: "Not found"))
        #expect(await h.engine.delete(r.id))
        #expect(await h.store.records().isEmpty)
    }

    @Test func aFailedServerDeleteKeepsIt() async throws {
        let r = try await h.uploadedRecord(age: 0, remote: .sample(id: "FFFFFFFFFFFFFFFF"))
        h.api.deleteError.set(.network("offline"))
        #expect(await h.engine.delete(r.id) == false)
        #expect(await h.store.records().count == 1)
        #expect(h.engine.records.count == 1)
    }

    @Test func notYetUploadedIsOnlyDeletedHere() async throws {
        let r = CaptureRecord.sample(createdAt: h.now.get(), status: .failed("offline"))
        try await h.store.add(r, image: h.png, thumb: Data())
        await h.engine.reload()
        #expect(await h.engine.delete(r.id))
        #expect(h.api.deleted.get().isEmpty)
        #expect(await h.store.records().isEmpty)
    }

    @Test func theServerEchoDoesNotBringItBack() async throws {
        let r = try await h.uploadedRecord(age: 0, remote: .sample(id: "GGGGGGGGGGGGGGGG"))
        #expect(await h.engine.delete(r.id))
        await h.engine.apply(RealtimeEvent(kind: .created, publicId: "GGGGGGGGGGGGGGGG"))
        await h.engine.waitForRemoteWork()
        #expect(await h.store.records().isEmpty)
    }
}

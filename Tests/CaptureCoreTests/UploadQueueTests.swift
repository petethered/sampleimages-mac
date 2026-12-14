import Foundation
import Testing
@testable import CaptureCore

struct UploadQueueTests {
    /// A store with `count` queued records, oldest first in the returned array.
    private func storeWithQueued(_ count: Int, root: URL) async throws -> (LocalStore, [CaptureRecord]) {
        let store = LocalStore(root: root)
        var records: [CaptureRecord] = []
        for i in 0..<count {
            let r = CaptureRecord.sample(createdAt: Date(timeIntervalSince1970: Double(100 + i)))
            try await store.add(r, image: Data("img\(i)".utf8), thumb: Data())
            records.append(r)
        }
        return (store, records)
    }

    private func queue(_ store: LocalStore, _ api: FakeAPI, sleeps: Locked<[Duration]> = Locked([])) -> UploadQueue {
        UploadQueue(store: store, api: api, clock: { Date(timeIntervalSince1970: 5_000) },
                    sleep: { d in sleeps.mutate { $0.append(d) } })
    }

    @Test func uploadsInOrder() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let (store, records) = try await storeWithQueued(3, root: root)
        let api = FakeAPI()
        await queue(store, api).drain { _ in }
        #expect(api.uploadedFilenames.get() == records.map(\.imageFile))
        let statuses = await store.records().map(\.status)
        #expect(statuses.allSatisfy { $0 == .uploaded })
        let first = await store.records().first
        #expect(first?.remote == .sample())
        #expect(first?.remoteFetchedAt == Date(timeIntervalSince1970: 5_000))
    }

    @Test func backsOffThenSucceeds() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let (store, _) = try await storeWithQueued(1, root: root)
        let api = FakeAPI(uploads: [.fail(.network("timedOut")), .fail(.server(502)), .ok(UploadResult(capture: .sample(), existing: false))])
        let sleeps = Locked<[Duration]>([])
        await queue(store, api, sleeps: sleeps).drain { _ in }
        #expect(sleeps.get() == [.seconds(2), .seconds(4)])
        #expect(await store.records().first?.status == .uploaded)
    }

    @Test func backoffCapsAtFiveMinutesAndHonoursRetryAfter() {
        #expect(UploadQueue.backoff(attempt: 1, retryAfter: nil) == .seconds(2))
        #expect(UploadQueue.backoff(attempt: 10, retryAfter: nil) == .seconds(300))
        #expect(UploadQueue.backoff(attempt: 1, retryAfter: 30) == .seconds(30))
        #expect(UploadQueue.backoff(attempt: 1, retryAfter: 9_999) == .seconds(300))
    }

    @Test func emailNotVerifiedHolds() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let (store, _) = try await storeWithQueued(2, root: root)
        let api = FakeAPI(uploads: [.fail(.emailNotVerified)])
        await queue(store, api).drain { _ in }
        #expect(api.uploadCount == 1)
        let statuses = await store.records().map(\.status)
        #expect(statuses.contains(.held("Verify your email to upload")))
        #expect(statuses.contains(.queued))
    }

    @Test func heldGoesBackToQueuedOnWake() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let (store, _) = try await storeWithQueued(1, root: root)
        let api = FakeAPI(uploads: [.fail(.emailNotVerified), .ok(UploadResult(capture: .sample(), existing: false))])
        let q = queue(store, api)
        await q.drain { _ in }
        await q.wake()
        await q.drain { _ in }
        #expect(await store.records().first?.status == .uploaded)
    }

    @Test func unauthorizedStopsAndKeepsQueued() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let (store, _) = try await storeWithQueued(2, root: root)
        let api = FakeAPI(uploads: [.fail(.unauthorized)])
        let q = queue(store, api)
        await q.drain { _ in }
        #expect(api.uploadCount == 1)
        #expect(await q.signedOut)
        #expect(await store.records().allSatisfy { $0.status == .queued })
        await q.drain { _ in }
        #expect(api.uploadCount == 1)
        await q.resume()
        #expect(await !q.signedOut)
    }

    @Test func tooLargeFailsWithoutRetry() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let (store, _) = try await storeWithQueued(1, root: root)
        let api = FakeAPI(uploads: [.fail(.tooLarge)])
        await queue(store, api).drain { _ in }
        #expect(api.uploadCount == 1)
        guard case .failed = await store.records().first?.status else { Issue.record("expected failed"); return }
    }

    @Test func retryRequeuesFailed() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let (store, records) = try await storeWithQueued(1, root: root)
        let api = FakeAPI(uploads: [.fail(.unsupportedType), .ok(UploadResult(capture: .sample(), existing: false))])
        let q = queue(store, api)
        await q.drain { _ in }
        await q.retry(records[0].id)
        await q.drain { _ in }
        #expect(await store.records().first?.status == .uploaded)
    }

    @Test func reportsEachChange() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let (store, _) = try await storeWithQueued(1, root: root)
        let seen = Locked<[UploadStatus]>([])
        await queue(store, FakeAPI()).drain { r in seen.mutate { $0.append(r.status) } }
        #expect(seen.get() == [.uploading, .uploaded])
    }
}

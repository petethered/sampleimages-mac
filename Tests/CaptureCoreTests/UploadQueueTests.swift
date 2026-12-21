import Foundation
import Testing
@testable import CaptureCore
import CaptureTestSupport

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
        await q.requeueHeld()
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
        await q.resumeAfterSignIn()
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

struct UploadQueueReviewTests {
    @Test func kickCutsBackoffShort() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalStore(root: root)
        try await store.add(.sample(), image: Data("x".utf8), thumb: Data())
        let api = FakeAPI(uploads: [.fail(.network("timedOut")), .ok(UploadResult(capture: .sample(), existing: false))])
        // A real, long sleep: only a kick can end it in time.
        let q = UploadQueue(store: store, api: api, sleep: { try await Task.sleep(for: $0 * 1000) })
        let drained = Task { await q.drain { _ in } }
        try await Task.sleep(for: .milliseconds(200))
        await q.kick()
        let start = ContinuousClock.now
        await drained.value
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(await store.records().first?.status == .uploaded)
    }

    @Test func persistentServerErrorFailsAndQueueMovesOn() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalStore(root: root)
        let stuck = CaptureRecord.sample(createdAt: Date(timeIntervalSince1970: 1))
        let next = CaptureRecord.sample(createdAt: Date(timeIntervalSince1970: 2))
        try await store.add(stuck, image: Data("a".utf8), thumb: Data())
        try await store.add(next, image: Data("b".utf8), thumb: Data())
        let failures = Array(repeating: FakeAPI.Upload.fail(.server(500)), count: UploadQueue.maxServerAttempts)
        let api = FakeAPI(uploads: failures + [.ok(UploadResult(capture: .sample(), existing: false))])
        await UploadQueue(store: store, api: api, sleep: { _ in }).drain { _ in }
        guard case .failed = await store.record(id: stuck.id)?.status else { Issue.record("stuck record should fail"); return }
        #expect(await store.record(id: next.id)?.status == .uploaded)
    }

    @Test func networkErrorsDontCountTowardTheCap() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalStore(root: root)
        try await store.add(.sample(), image: Data("a".utf8), thumb: Data())
        let offline = Array(repeating: FakeAPI.Upload.fail(.network("notConnectedToInternet")), count: UploadQueue.maxServerAttempts + 5)
        let api = FakeAPI(uploads: offline + [.ok(UploadResult(capture: .sample(), existing: false))])
        await UploadQueue(store: store, api: api, sleep: { _ in }).drain { _ in }
        #expect(await store.records().first?.status == .uploaded)
    }

    @Test func requeueHeldPutsHeldBack() async throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalStore(root: root)
        try await store.add(.sample(status: .held("x")), image: Data(), thumb: Data())
        await UploadQueue(store: store, api: FakeAPI(), sleep: { _ in }).requeueHeld()
        #expect(await store.records().first?.status == .queued)
    }
}

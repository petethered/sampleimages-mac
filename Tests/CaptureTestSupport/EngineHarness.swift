import Foundation
@testable import CaptureCore

/// An engine wired to fakes: temp store, scripted API, recording clipboard, settable clock.
@MainActor
public final class EngineHarness {
    public let root = tempDir()
    public let clipboard = RecordingClipboard()
    public let settings = AppSettings(defaults: UserDefaults(suiteName: "capture-tests-\(UUID().uuidString)")!)
    public let now = Locked(Date(timeIntervalSince1970: 1_797_000_000))
    public let api: FakeAPI
    public let store: LocalStore
    public let queue: UploadQueue
    public var engine: CaptureEngine!

    /// `sleep` is the queue's: instant by default, for tests that drain it by hand. Anything that
    /// calls `queue.run` (the app model) needs one that waits, or its 5-minute ticker spins.
    public init(api: FakeAPI = FakeAPI(), sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in }) {
        self.api = api
        store = LocalStore(root: root)
        let now = self.now
        queue = UploadQueue(store: store, api: api, clock: { now.get() }, sleep: sleep)
        engine = CaptureEngine(
            settings: settings, store: store, queue: queue, api: api, analyzer: FakeAnalyzer(),
            contextProvider: ContextProvider(scripts: FakeScripts(reply: nil), windowTitle: { _ in "ssh user@host" }),
            writer: clipboard,
            clock: { now.get() }, settle: { _ in })
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    public let terminal = FrontApp(name: "Terminal", bundleID: "com.apple.Terminal", pid: 1)
    public let png = Fixtures.encode(Fixtures.blocks(seed: 4), as: .png)

    public func upload() async {
        let engine = self.engine!
        await queue.drain { r in await engine.recordDidChange(r) }
    }

    public func advance(_ seconds: TimeInterval) { now.mutate { $0 = $0.addingTimeInterval(seconds) } }
    public var clipboardString: String? { clipboard.string }

    /// Puts an uploaded record in the store whose links were fetched `age` seconds ago.
    public func uploadedRecord(age: TimeInterval, remote: RemoteCapture) async throws -> CaptureRecord {
        var r = CaptureRecord.sample(createdAt: now.get(), status: .uploaded)
        r.remote = remote
        r.remoteFetchedAt = now.get().addingTimeInterval(-age)
        try await store.add(r, image: png, thumb: Data())
        await engine.reload()
        return r
    }
}

import Foundation
import os

/// Captures made elsewhere (another Mac, the web), from the account's realtime channel:
/// adds, refreshes and removes them here. Fetching and downloading run in the background,
/// at most two downloads at once; deletes happen straight away.
@MainActor
final class RemoteSync {
    static let catchUpCount = 20
    private static let deletedMemory = 200

    private unowned let context: EngineContext
    /// Waits before acting on another device's `capture.created`, so this Mac's own upload
    /// (whose event can arrive before the upload's response) has landed first.
    private let settle: @Sendable (Duration) async -> Void
    /// Work started by realtime events, each removed when it finishes (tests wait on it).
    private var work: [UUID: Task<Void, Never>] = [:]
    /// Captures deleted recently, here or elsewhere, so a download already under way can't bring one back.
    private var deleted: [String] = []
    /// publicIds being fetched from elsewhere right now.
    private var fetching: Set<String> = []
    private let downloads = DownloadGate(limit: 2)
    private let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "engine")

    init(context: EngineContext, settle: @escaping @Sendable (Duration) async -> Void) {
        self.context = context
        self.settle = settle
    }

    func apply(_ event: RealtimeEvent) async {
        guard let publicId = event.publicId else { return }
        switch event.kind {
        case .created: track { await self.addRemote(publicId, known: nil, settleFirst: true) }
        case .updated: track { await self.refreshRemote(publicId) }
        case .deleted: await removeRemote(publicId)
        case .settings: break
        }
    }

    /// After (re)connecting, makes the account's newest captures match the server:
    /// adds the ones this Mac is missing (newer than the oldest it keeps, or any when it keeps
    /// none), refreshes the links and sharing of the ones it has, and removes uploaded ones the
    /// server no longer lists within that window (deleted while this Mac was away).
    func catchUp() async {
        let store = context.store
        guard let recent = try? await context.api.recentCaptures(limit: Self.catchUpCount) else { return }
        let records = await store.records()
        let listed = Dictionary(recent.map { ($0.publicId, $0) }, uniquingKeysWith: { a, _ in a })
        // The window the list speaks for: everything, if it came back short; otherwise from its oldest entry.
        let windowStart: Date? = recent.count < Self.catchUpCount ? nil
            : recent.map { Date(timeIntervalSince1970: TimeInterval($0.createdAt)) }.min()
        let now = context.now()
        for record in records {
            guard let publicId = record.remote?.publicId else { continue }
            if let fresh = listed[publicId] {
                if fresh.shared != record.remote?.shared || fresh.privateUrl != record.remote?.privateUrl {
                    _ = await context.save(fresh, for: record.id, at: now)
                }
            } else if windowStart.map({ record.createdAt >= $0 }) ?? true {
                try? await store.remove(record.id)
            }
        }
        let oldest = await store.records().last?.createdAt
        for capture in recent where !records.contains(where: { $0.remote?.publicId == capture.publicId }) {
            if let oldest, Date(timeIntervalSince1970: TimeInterval(capture.createdAt)) <= oldest { continue }
            track { await self.addRemote(capture.publicId, known: capture, settleFirst: false) }
        }
        await context.reload()
    }

    /// Waits for every fetch and download realtime events have started.
    func waitForRemoteWork() async {
        while let task = work.values.first {
            await task.value
        }
    }

    /// How many realtime jobs are still running.
    var pendingRemoteWork: Int { work.count }

    /// A capture was deleted here: a copy still downloading from elsewhere mustn't bring it back.
    func noteDeleted(_ publicId: String) {
        deleted.append(publicId)
        if deleted.count > Self.deletedMemory { deleted.removeFirst(deleted.count - Self.deletedMemory) }
    }

    /// This Mac's upload finished: a copy that arrived from elsewhere for the same capture goes.
    func dropRemoteCopies(of publicId: String, keeping id: UUID) async {
        for record in await context.store.records()
        where record.id != id && record.source == .remote && record.remote?.publicId == publicId {
            try? await context.store.remove(record.id)
        }
    }

    // MARK: - Private

    /// Runs `job` in the background until it finishes, keeping the engine alive meanwhile (as it
    /// did when this lived in the engine): `context` is unowned, and the job reads it across awaits.
    private func track(_ job: @escaping @MainActor () async -> Void) {
        let id = UUID()
        let engine = context
        work[id] = Task {
            defer { withExtendedLifetime(engine) {} }
            await job()
            self.work[id] = nil
        }
    }

    private func hasRecord(for publicId: String) async -> Bool {
        await context.store.records().contains { $0.remote?.publicId == publicId }
    }

    private func addRemote(_ publicId: String, known: RemoteCapture?, settleFirst: Bool) async {
        guard fetching.insert(publicId).inserted else { return }
        defer { fetching.remove(publicId) }
        if await hasRecord(for: publicId) { return }
        if settleFirst {
            await settle(CaptureEngine.echoSettle)
            if await hasRecord(for: publicId) { return }
        }
        let api = context.api
        let remote: RemoteCapture
        if let known {
            remote = known
        } else {
            do {
                remote = try await api.capture(publicId)
            } catch {
                return // deleted meanwhile, or offline: the next catch-up tries again
            }
        }
        guard let url = URL(string: remote.privateUrl) else { return }
        let bytes: Data
        do {
            bytes = try await downloads.run { try await api.download(url) }
        } catch {
            log.info("couldn't download a capture from elsewhere")
            return
        }
        // Decoding and thumbnailing are CPU work, and RemoteSync is main-actor: run them detached.
        let prepared = await Task.detached(priority: .utility) { () -> (NormalizedImage, Data)? in
            guard let image = try? ImageNormalizer.normalize(bytes) else { return nil }
            return (image, ImageNormalizer.thumbnail(image.data) ?? Data())
        }.value
        guard let (image, thumb) = prepared else { return }
        // These pixels are already here: this Mac's own capture, still uploading.
        if context.isIngesting(image.pixelHash) { return }
        if await context.store.record(withPixelHash: image.pixelHash) != nil { return }
        if await hasRecord(for: publicId) || deleted.contains(publicId) { return }

        let id = UUID()
        let remoteContext = remote.context
        let kind = remote.kind ?? .screenshot
        let meta = CaptureMeta(kind: kind, createdAt: remote.createdAt, app: remoteContext?.app, window: remoteContext?.window,
                               url: remoteContext?.url, ocr: remoteContext?.ocr ?? "", tags: remoteContext?.tags ?? [], filename: nil)
        let record = CaptureRecord(id: id, createdAt: Date(timeIntervalSince1970: TimeInterval(remote.createdAt)),
                                   kind: kind, source: .remote, meta: meta, pixelHash: image.pixelHash,
                                   imageFile: "\(id.uuidString).\(image.ext)", thumbFile: "\(id.uuidString).jpg",
                                   mime: image.mime, status: .uploaded, remote: remote, remoteFetchedAt: context.now())
        do {
            try await context.store.add(record, image: image.data, thumb: thumb)
        } catch {
            log.error("couldn't save a capture from elsewhere: \(LogText.describe(error), privacy: .public)")
            return
        }
        await context.reload()
    }

    private func refreshRemote(_ publicId: String) async {
        let ids = await context.store.records().filter { $0.remote?.publicId == publicId }.map(\.id)
        guard !ids.isEmpty, let remote = try? await context.api.capture(publicId) else { return }
        let now = context.now()
        for id in ids { _ = await context.save(remote, for: id, at: now) }
    }

    private func removeRemote(_ publicId: String) async {
        noteDeleted(publicId)
        for record in await context.store.records() where record.remote?.publicId == publicId {
            try? await context.store.remove(record.id)
        }
        await context.reload()
    }
}

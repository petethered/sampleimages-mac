import Foundation
import Observation
import os

/// The app's one entry point for captures: turns captured bytes into a stored, analysed,
/// queued capture, deletes and searches them, and hands the rest to its helpers: dropped
/// images to `DropBatcher`, the copy buttons and hotkey links to `LinkCopier`, and captures
/// made elsewhere to `RemoteSync`.
@MainActor
@Observable
public final class CaptureEngine {
    public static let hotkeyCopyWindow: TimeInterval = 60
    public static let recentCount = 20

    /// Newest first.
    public private(set) var records: [CaptureRecord] = []
    /// The latest message for the floating HUD.
    public private(set) var hudMessage: String?
    /// Bumps on every HUD message, so the same text twice still shows.
    public private(set) var hudMessageID = 0
    /// Set by the app from the account state; Control-Shift-4 says so when it can't upload.
    public var signedIn = true
    /// Pixel hashes being ingested right now, so two quick copies of one image make one capture.
    @ObservationIgnored private var inFlight: Set<String> = []

    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let store: LocalStore
    @ObservationIgnored let queue: UploadQueue
    @ObservationIgnored let api: CaptureAPI
    @ObservationIgnored private let analyzer: ImageAnalyzing
    @ObservationIgnored private let contextProvider: ContextProvider
    @ObservationIgnored let writer: ClipboardWriting
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let settle: @Sendable (Duration) async -> Void
    @ObservationIgnored private let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "engine")

    @ObservationIgnored private lazy var links = LinkCopier(context: self)
    @ObservationIgnored private lazy var drops = DropBatcher(context: self, links: links)
    @ObservationIgnored private lazy var remote = RemoteSync(context: self, settle: settle)

    public init(settings: AppSettings, store: LocalStore, queue: UploadQueue, api: CaptureAPI, analyzer: ImageAnalyzing,
                contextProvider: ContextProvider, writer: ClipboardWriting,
                clock: @escaping () -> Date = { Date() },
                settle: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.settings = settings; self.store = store; self.queue = queue; self.api = api; self.analyzer = analyzer
        self.contextProvider = contextProvider; self.writer = writer; self.clock = clock; self.settle = settle
    }

    /// How long a `capture.created` from elsewhere waits before it's fetched.
    public static let echoSettle: Duration = .seconds(3)

    public func reload() async {
        records = await store.records()
    }

    // MARK: - Capturing

    /// Stores, analyses and queues a new capture. The same pixels twice make one capture.
    /// Returns the record's id (new, or the existing one with the same pixels), or nil when
    /// the bytes aren't a usable image or the same image is being ingested right now.
    /// `copyLink` applies to `.hotkey` captures only.
    @discardableResult
    public func ingest(_ data: Data, source: CaptureSource, frontmost: FrontApp?, filename: String?,
                       sourceURL: String? = nil, copyLink: LinkCopy = .withinWindow) async -> UUID? {
        let now = clock()
        let normalized: NormalizedImage
        do {
            // The engine is main-actor; decoding and re-encoding are CPU work, so they run detached.
            normalized = try await Task.detached(priority: .userInitiated) { try ImageNormalizer.normalize(data) }.value
        } catch {
            log.info("ignored a capture that isn't a usable image")
            return nil
        }
        if let existing = await store.record(withPixelHash: normalized.pixelHash) {
            if source == .hotkey { await links.copyExistingForHotkey(existing) }
            return existing.id
        }
        guard inFlight.insert(normalized.pixelHash).inserted else { return nil }
        defer { inFlight.remove(normalized.pixelHash) }

        async let pendingContext = contextProvider.context(for: frontmost)
        let (thumb, analysis) = await Task.detached(priority: .userInitiated) { [analyzer] in
            let thumb = ImageNormalizer.thumbnail(normalized.data) ?? Data()
            let analysis = await ImageNormalizer.cgImage(normalized.data).asyncMap { await analyzer.analyze($0) } ?? .empty
            return (thumb, analysis)
        }.value
        let context = await pendingContext

        // Folder and Control-Shift-4 captures are screenshots by where they come from; the
        // clipboard and drops only when macOS marked the image as one.
        let kind: CaptureKind = (source == .folder || source == .hotkey || normalized.isScreenshot) ? .screenshot : .clipboard
        let id = UUID()
        let copyBy: Date? = switch (source, copyLink) {
        case (.hotkey, .withinWindow): now.addingTimeInterval(Self.hotkeyCopyWindow)
        case (.hotkey, .whenUploaded): .distantFuture // no deadline
        default: nil
        }
        let meta = CaptureMeta(kind: kind, createdAt: Int(now.timeIntervalSince1970), app: context.app,
                               window: context.window, url: sourceURL ?? context.url, ocr: analysis.ocr, tags: analysis.tags,
                               filename: filename).truncated()
        let record = CaptureRecord(id: id, createdAt: now, kind: kind, source: source, meta: meta,
                                   pixelHash: normalized.pixelHash, imageFile: "\(id.uuidString).\(normalized.ext)",
                                   thumbFile: "\(id.uuidString).jpg", mime: normalized.mime, status: .queued,
                                   copyURLWhenUploadedBy: copyBy,
                                   copyUnlessClipboardChangedFrom: source == .hotkey ? copyLink.clipboardChangeCount : nil)
        do {
            try await store.add(record, image: normalized.data, thumb: thumb)
        } catch {
            log.error("couldn't save a capture: \(LogText.describe(error), privacy: .public)")
            return nil
        }
        await reload()
        await queue.kick()
        if source == .hotkey { await links.startHotkeyFeedback(id) }
        return id
    }

    // MARK: - Dropped images

    /// Images dropped on the menu-bar icon or the menu. Each becomes a capture; once all have
    /// uploaded, their links are copied together, one per line in drop order, if that
    /// happens within the same 60 s as Control-Shift-4. Images already captured count as
    /// uploaded straight away.
    public func ingestDropped(_ images: [DroppedImage], skipped: Int, failedDownloads: Int, frontmost: FrontApp?) async {
        var ids: [UUID] = []
        for image in images {
            if let id = await ingest(image.data, source: .dropped, frontmost: frontmost, filename: image.filename,
                                     sourceURL: image.sourceURL), !ids.contains(id) {
                ids.append(id)
            }
        }
        await drops.start(ids, failedDownloads: failedDownloads)
    }

    /// Batches whose 60 s are up stop waiting: their links stay in the menu.
    func expireDropBatches() async { await drops.expire() }

    /// The copy window closed: if the upload hasn't finished, say where the link will be.
    public func hotkeyDeadlinePassed(_ id: UUID) async { await links.hotkeyDeadlinePassed(id) }

    /// Called by the upload queue whenever a record changes.
    public func recordDidChange(_ record: CaptureRecord) async {
        if record.status == .uploaded, let publicId = record.remote?.publicId {
            await remote.dropRemoteCopies(of: publicId, keeping: record.id)
        }
        await reload()
        if drops.isWaiting(on: record.id) { await drops.settle() }
        await links.recordDidChange(record)
    }

    // MARK: - Copy buttons

    /// Copies the image itself (as PNG), so pasting locally works as before.
    public func copyImage(_ id: UUID) async { await links.copyImage(id) }
    public func copyURL(_ id: UUID) async { await links.copy(.defaultLink, id: id) }
    public func copyShareURL(_ id: UUID) async { await links.copy(.shareLink, id: id) }
    public func copyAIPaste(_ id: UUID) async { await links.copy(.aiPaste, id: id) }

    func save(_ remote: RemoteCapture, for id: UUID, at now: Date) async -> CaptureRecord? {
        let updated = try? await store.update(id) {
            $0.remote = remote
            $0.remoteFetchedAt = now
        }
        await reload()
        return updated ?? nil
    }

    /// Shows a message in the HUD.
    public func announce(_ message: String) {
        hudMessage = message
        hudMessageID += 1
    }

    // MARK: - Realtime (captures made elsewhere)

    /// Acts on a change notice from the account's channel.
    public func apply(_ event: RealtimeEvent) async { await remote.apply(event) }

    static var catchUpCount: Int { RemoteSync.catchUpCount }

    /// After (re)connecting, makes the account's newest captures match the server.
    public func catchUp() async { await remote.catchUp() }

    /// Waits for every fetch and download realtime events have started.
    public func waitForRemoteWork() async { await remote.waitForRemoteWork() }

    /// How many realtime jobs are still running.
    var pendingRemoteWork: Int { remote.pendingRemoteWork }

    // MARK: - Deleting

    /// Deletes a capture: on the server first (if it was uploaded), then from this Mac's store.
    /// A capture already gone on the server still goes here. If the server can't be reached it
    /// stays, and the answer is false. Only the store's own copies are removed, never anything
    /// in the screenshot folder; the server's echo can't bring it back (`RemoteSync.noteDeleted`).
    public func delete(_ id: UUID) async -> Bool {
        guard let record = await store.records().first(where: { $0.id == id }) else { return true }
        if let publicId = record.remote?.publicId {
            do {
                try await api.deleteCapture(publicId)
            } catch APIError.rejected(status: 404, _) {
                // Already deleted elsewhere.
            } catch {
                log.error("couldn't delete a capture: \(LogText.describe(error), privacy: .public)")
                return false
            }
            remote.noteDeleted(publicId)
        }
        try? await store.remove(id)
        await reload()
        return true
    }

    // MARK: - Search

    /// Every term must appear (case-insensitive) in the OCR text, tags, app, window or page address.
    /// An empty query gives the newest 20.
    public func search(_ query: String) -> [CaptureRecord] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return Array(records.prefix(Self.recentCount)) }
        return records.filter { r in
            let haystack = ([r.meta.ocr, r.meta.app ?? "", r.meta.window ?? "", r.meta.url ?? ""] + r.meta.tags)
                .joined(separator: "\n").lowercased()
            return terms.allSatisfy(haystack.contains)
        }
    }
}

extension CaptureEngine: EngineContext {
    func now() -> Date { clock() }
    func isIngesting(_ pixelHash: String) -> Bool { inFlight.contains(pixelHash) }
}

extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async -> T) async -> T? {
        switch self {
        case .some(let value): await transform(value)
        case .none: nil
        }
    }
}

import AppKit
import Foundation
import Observation
import os

/// When a hotkey capture's link goes on the clipboard.
public enum LinkCopy: Sendable, Equatable {
    /// If the upload finishes within `CaptureEngine.hotkeyCopyWindow` (Control-Shift-4).
    case withinWindow
    /// Whenever the upload finishes, unless the clipboard has changed since it had this change
    /// count (taken when the user finished: a scrolling capture, whose OCR and upload can take
    /// longer than the window).
    case whenUploaded(clipboardChangeCount: Int)
}

extension LinkCopy {
    var clipboardChangeCount: Int? {
        if case .whenUploaded(let count) = self { count } else { nil }
    }
}

/// Ties the pieces together: turns captured bytes into a stored, analysed, queued capture,
/// and carries out the copy buttons.
@MainActor
@Observable
public final class CaptureEngine {
    public static let hotkeyCopyWindow: TimeInterval = 60
    public static let recentCount = 20

    public enum HUDMessage {
        public static let linkCopied = "✓ Link copied"
        public static let shareCopied = "✓ Share URL copied"
        public static let aiCopied = "✓ Copied for AI paste"
        public static let imageCopied = "✓ Image copied"
        public static let linkReady = "Link ready in SampleImages"
        public static let uploadFailed = "⚠ Upload failed: retry"
        public static let stillUploading = "Still uploading…"
        public static let refreshFailed = "Couldn't refresh the link: check your connection"
        public static let shareFailed = "Couldn't share it: check your connection"
        public static let deletedOnWeb = "This capture was deleted on the web."
        public static let signInToCopy = "Sign in again to copy links."
        public static let signInForLink = "Sign in to upload: the link will be in SampleImages"
        public static let verifyForLink = "Verify your email to upload: the link will be in SampleImages"
        public static let stillUploadingLink = "Still uploading: the link will be in SampleImages"
        public static let uploadingWillCopy = "Uploading… the link will be copied when it's done"
        public static let dropUploadingSeveral = "Uploading… the links will be copied when they're done"
        public static let onlyImages = "Only images can be uploaded"
        public static let linksReady = "Links ready in SampleImages"
        public static let downloadFailed = "Couldn't download that image"
        public static func linksCopied(_ n: Int) -> String { n == 1 ? linkCopied : "✓ \(n) links copied" }
    }

    /// Images dropped together: their links are copied together once all have uploaded.
    private struct DropBatch {
        var ids: [UUID]
        let deadline: Date
    }
    @ObservationIgnored private var dropBatches: [UUID: DropBatch] = [:]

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

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let store: LocalStore
    @ObservationIgnored private let queue: UploadQueue
    @ObservationIgnored private let api: CaptureAPI
    @ObservationIgnored private let analyzer: ImageAnalyzing
    @ObservationIgnored private let contextProvider: ContextProvider
    @ObservationIgnored private let writer: ClipboardWriter
    @ObservationIgnored private let clock: () -> Date
    /// Waits before acting on another device's `capture.created`, so this Mac's own upload
    /// (whose event can arrive before the upload's response) has landed first.
    @ObservationIgnored private let settle: @Sendable (Duration) async -> Void
    /// Work started by realtime events, each removed when it finishes (tests wait on it).
    @ObservationIgnored private var remoteWork: [UUID: Task<Void, Never>] = [:]
    /// Captures deleted elsewhere recently, so a download already under way can't bring one back.
    @ObservationIgnored private var deletedRemote: [String] = []
    private static let deletedMemory = 200
    /// publicIds being fetched from elsewhere right now.
    @ObservationIgnored private var fetchingRemote: Set<String> = []
    @ObservationIgnored private let downloads = DownloadGate(limit: 2)
    @ObservationIgnored private let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "engine")

    public init(settings: AppSettings, store: LocalStore, queue: UploadQueue, api: CaptureAPI, analyzer: ImageAnalyzing,
                context: ContextProvider, writer: ClipboardWriter,
                clock: @escaping () -> Date = { Date() },
                settle: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.settings = settings; self.store = store; self.queue = queue; self.api = api; self.analyzer = analyzer
        self.contextProvider = context; self.writer = writer; self.clock = clock; self.settle = settle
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
            if source == .hotkey { await copyExistingForHotkey(existing) }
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
        if source == .hotkey { await startHotkeyFeedback(id) }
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
        guard !ids.isEmpty else {
            if failedDownloads > 0 { announce(HUDMessage.downloadFailed) } else { announce(HUDMessage.onlyImages) }
            return
        }
        let queueSignedOut = await queue.signedOut
        if !signedIn || queueSignedOut {
            announce(HUDMessage.signInForLink)
            return
        }
        let batchID = UUID()
        dropBatches[batchID] = DropBatch(ids: ids, deadline: clock().addingTimeInterval(Self.hotkeyCopyWindow))
        await settleDropBatches()
        guard dropBatches[batchID] != nil else { return }
        announce(ids.count == 1 ? HUDMessage.uploadingWillCopy : HUDMessage.dropUploadingSeveral)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.hotkeyCopyWindow))
            await self?.expireDropBatches()
        }
    }

    /// Batches whose 60 s are up stop waiting: their links stay in the menu.
    func expireDropBatches() async {
        let now = clock()
        let expired = dropBatches.filter { $0.value.deadline < now }
        guard !expired.isEmpty else { return }
        for id in expired.keys { dropBatches[id] = nil }
        announce(HUDMessage.linksReady)
    }

    /// Copies the links of every batch whose images have all uploaded; drops failed images
    /// from their batch, and whole batches that wait on email verification.
    private func settleDropBatches() async {
        for (batchID, batch) in dropBatches {
            var remaining: [CaptureRecord] = []
            var failed = false
            var held = false
            for id in batch.ids {
                guard let record = await store.record(id: id) else { continue }
                switch record.status {
                case .failed: failed = true
                case .held: held = true
                default: remaining.append(record)
                }
            }
            // The awaits above let another settle run: act only if this batch still waits.
            guard dropBatches[batchID] != nil else { continue }
            if held {
                dropBatches[batchID] = nil
                announce(HUDMessage.verifyForLink)
                continue
            }
            dropBatches[batchID]?.ids = remaining.map(\.id)
            if remaining.isEmpty {
                dropBatches[batchID] = nil
                if failed { announce(HUDMessage.uploadFailed) }
                continue
            }
            guard remaining.allSatisfy({ $0.status == .uploaded }) else {
                if failed { announce(HUDMessage.uploadFailed) }
                continue
            }
            dropBatches[batchID] = nil
            guard clock() <= batch.deadline else {
                announce(HUDMessage.linksReady)
                continue
            }
            var links: [String] = []
            for record in remaining {
                if let link = try? await freshRemote(record.id).url { links.append(link) }
            }
            guard !links.isEmpty else {
                announce(HUDMessage.refreshFailed)
                continue
            }
            writer.copyString(links.joined(separator: "\n"))
            announce(HUDMessage.linksCopied(links.count))
        }
    }

    /// The record's links, refreshed from the API first when they're close to expiring.
    /// When the refresh fails only because the network is down and the stored link is still
    /// safe to hand out, the stored one is used; otherwise the error is thrown.
    private func freshRemote(_ id: UUID) async throws -> RemoteCapture {
        guard let record = await store.record(id: id), var remote = record.remote else { throw APIError.network("not uploaded") }
        let now = clock()
        guard LinkPolicy.needsRefresh(fetchedAt: record.remoteFetchedAt, now: now) else { return remote }
        do {
            remote = try await api.capture(remote.publicId)
            _ = await save(remote, for: id, at: now)
        } catch {
            guard Self.isTransient(error), LinkPolicy.safeToCopy(remote.url, shared: remote.shared, now: now) else { throw error }
        }
        return remote
    }

    /// Tells the user straight away when a Control-Shift-4 link can't arrive in time,
    /// and checks back when the 60 s copy window closes.
    private func startHotkeyFeedback(_ id: UUID) async {
        let queueSignedOut = await queue.signedOut
        if !signedIn || queueSignedOut {
            announce(HUDMessage.signInForLink)
            return
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.hotkeyCopyWindow))
            await self?.hotkeyDeadlinePassed(id)
        }
    }

    /// The copy window closed: if the upload hasn't finished, say where the link will be.
    public func hotkeyDeadlinePassed(_ id: UUID) async {
        guard let record = await store.record(id: id), record.copyURLWhenUploadedBy != nil else { return }
        switch record.status {
        case .queued, .uploading:
            announce(record.copyUnlessClipboardChangedFrom == nil ? HUDMessage.stillUploadingLink : HUDMessage.uploadingWillCopy)
        case .uploaded, .failed, .held: break
        }
    }

    /// Control-Shift-4 on something already captured: copy its link now, or when it uploads.
    private func copyExistingForHotkey(_ existing: CaptureRecord) async {
        if existing.status == .uploaded {
            await copy(settings.controlShift4Copies, id: existing.id)
        } else {
            let deadline = clock().addingTimeInterval(Self.hotkeyCopyWindow)
            _ = try? await store.update(existing.id) { $0.copyURLWhenUploadedBy = deadline }
            await reload()
            await queue.kick()
        }
    }

    /// Called by the upload queue whenever a record changes.
    public func recordDidChange(_ record: CaptureRecord) async {
        if record.status == .uploaded, let publicId = record.remote?.publicId {
            await dropRemoteCopies(of: publicId, keeping: record.id)
        }
        await reload()
        if dropBatches.values.contains(where: { $0.ids.contains(record.id) }) { await settleDropBatches() }
        guard let deadline = record.copyURLWhenUploadedBy else { return }
        switch record.status {
        case .uploaded:
            await clearCopyDeadline(record.id)
            let clipboardChanged = record.copyUnlessClipboardChangedFrom.map { $0 != writer.changeCount } ?? false
            if clock() <= deadline, !clipboardChanged {
                await copy(settings.controlShift4Copies, id: record.id)
            } else {
                announce(HUDMessage.linkReady)
            }
        case .failed:
            await clearCopyDeadline(record.id)
            announce(HUDMessage.uploadFailed)
        case .held:
            announce(HUDMessage.verifyForLink)
        case .queued, .uploading:
            break
        }
    }

    private func clearCopyDeadline(_ id: UUID) async {
        _ = try? await store.update(id) { $0.copyURLWhenUploadedBy = nil }
        await reload()
    }

    // MARK: - Copy buttons

    /// Copies the image itself (as PNG), so pasting locally works as before.
    public func copyImage(_ id: UUID) async {
        guard let record = await store.record(id: id) else { return }
        let url = store.imageURL(for: record)
        let mime = record.mime
        let png = await Task.detached(priority: .userInitiated) { () -> Data? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            if mime == "image/png" { return data }
            return ImageNormalizer.cgImage(data).flatMap { ImageNormalizer.encode($0, as: .png) }
        }.value
        guard let png else { return }
        writer.copyImage(png)
        announce(HUDMessage.imageCopied)
    }

    public func copyURL(_ id: UUID) async { await copy(.defaultLink, id: id) }
    public func copyShareURL(_ id: UUID) async { await copy(.shareLink, id: id) }
    public func copyAIPaste(_ id: UUID) async { await copy(.aiPaste, id: id) }

    private func copy(_ kind: CopyKind, id: UUID) async {
        guard var record = await store.record(id: id) else { return }
        guard record.status == .uploaded, var remote = record.remote else {
            announce(HUDMessage.stillUploading)
            return
        }
        let now = clock()
        if kind == .shareLink {
            // Always ask the server: it may have been unshared or deleted on the web since.
            do {
                remote = try await api.setShared(remote.publicId, true)
                record = await save(remote, for: id, at: now) ?? record
            } catch {
                announce(Self.message(for: error, fallback: HUDMessage.shareFailed))
                return
            }
            writer.copyString(remote.shareUrl)
            announce(HUDMessage.shareCopied)
            return
        }
        do {
            // Only being offline (or a server hiccup) justifies falling back to the stored link.
            remote = try await freshRemote(id)
            record = await store.record(id: id) ?? record
        } catch {
            announce(Self.message(for: error, fallback: HUDMessage.refreshFailed))
            return
        }
        if kind == .aiPaste {
            writer.copyString(AIPasteFormatter.format(record, link: remote.url, timeZone: .current))
            announce(HUDMessage.aiCopied)
        } else {
            writer.copyString(remote.url)
            announce(HUDMessage.linkCopied)
        }
    }

    private static func isTransient(_ error: Error) -> Bool {
        switch error as? APIError {
        case .network, .server, .rateLimited: true
        default: false
        }
    }

    private static func message(for error: Error, fallback: String) -> String {
        switch error as? APIError {
        case .unauthorized: HUDMessage.signInToCopy
        case .rejected(404, _): HUDMessage.deletedOnWeb
        default: fallback
        }
    }

    private func save(_ remote: RemoteCapture, for id: UUID, at now: Date) async -> CaptureRecord? {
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

    /// Acts on a change notice from the account's channel. Fetching and downloading run in
    /// the background, at most two downloads at once; deletes happen straight away.
    public func apply(_ event: RealtimeEvent) async {
        guard let publicId = event.publicId else { return }
        switch event.kind {
        case .created: track { await self.addRemote(publicId, known: nil, settleFirst: true) }
        case .updated: track { await self.refreshRemote(publicId) }
        case .deleted: await removeRemote(publicId)
        case .settings: break
        }
    }

    static let catchUpCount = 20

    /// After (re)connecting, makes the account's newest captures match the server:
    /// adds the ones this Mac is missing (newer than the oldest it keeps, or any when it keeps
    /// none), refreshes the links and sharing of the ones it has, and removes uploaded ones the
    /// server no longer lists within that window (deleted while this Mac was away).
    public func catchUp() async {
        guard let recent = try? await api.recentCaptures(limit: Self.catchUpCount) else { return }
        let records = await store.records()
        let listed = Dictionary(recent.map { ($0.publicId, $0) }, uniquingKeysWith: { a, _ in a })
        // The window the list speaks for: everything, if it came back short; otherwise from its oldest entry.
        let windowStart: Date? = recent.count < Self.catchUpCount ? nil
            : recent.map { Date(timeIntervalSince1970: TimeInterval($0.createdAt)) }.min()
        let now = clock()
        for record in records {
            guard let publicId = record.remote?.publicId else { continue }
            if let fresh = listed[publicId] {
                if fresh.shared != record.remote?.shared || fresh.privateUrl != record.remote?.privateUrl {
                    _ = await save(fresh, for: record.id, at: now)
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
        await reload()
    }

    /// Waits for every fetch and download realtime events have started.
    public func waitForRemoteWork() async {
        while let task = remoteWork.values.first {
            await task.value
        }
    }

    /// How many realtime jobs are still running.
    var pendingRemoteWork: Int { remoteWork.count }

    private func track(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        remoteWork[id] = Task {
            await work()
            self.remoteWork[id] = nil
        }
    }

    private func hasRecord(for publicId: String) async -> Bool {
        await store.records().contains { $0.remote?.publicId == publicId }
    }

    private func addRemote(_ publicId: String, known: RemoteCapture?, settleFirst: Bool) async {
        guard fetchingRemote.insert(publicId).inserted else { return }
        defer { fetchingRemote.remove(publicId) }
        if await hasRecord(for: publicId) { return }
        if settleFirst {
            await settle(Self.echoSettle)
            if await hasRecord(for: publicId) { return }
        }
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
        let api = self.api
        let bytes: Data
        do {
            bytes = try await downloads.run { try await api.download(url) }
        } catch {
            log.info("couldn't download a capture from elsewhere")
            return
        }
        let prepared = await Task.detached(priority: .utility) { () -> (NormalizedImage, Data)? in
            guard let image = try? ImageNormalizer.normalize(bytes) else { return nil }
            return (image, ImageNormalizer.thumbnail(image.data) ?? Data())
        }.value
        guard let (image, thumb) = prepared else { return }
        // These pixels are already here: this Mac's own capture, still uploading.
        if inFlight.contains(image.pixelHash) { return }
        if await store.record(withPixelHash: image.pixelHash) != nil { return }
        if await hasRecord(for: publicId) || deletedRemote.contains(publicId) { return }

        let id = UUID()
        let context = remote.context
        let kind = remote.kind ?? .screenshot
        let meta = CaptureMeta(kind: kind, createdAt: remote.createdAt, app: context?.app, window: context?.window,
                               url: context?.url, ocr: context?.ocr ?? "", tags: context?.tags ?? [], filename: nil)
        let record = CaptureRecord(id: id, createdAt: Date(timeIntervalSince1970: TimeInterval(remote.createdAt)),
                                   kind: kind, source: .remote, meta: meta, pixelHash: image.pixelHash,
                                   imageFile: "\(id.uuidString).\(image.ext)", thumbFile: "\(id.uuidString).jpg",
                                   mime: image.mime, status: .uploaded, remote: remote, remoteFetchedAt: clock())
        do {
            try await store.add(record, image: image.data, thumb: thumb)
        } catch {
            log.error("couldn't save a capture from elsewhere: \(LogText.describe(error), privacy: .public)")
            return
        }
        await reload()
    }

    private func refreshRemote(_ publicId: String) async {
        let ids = await store.records().filter { $0.remote?.publicId == publicId }.map(\.id)
        guard !ids.isEmpty, let remote = try? await api.capture(publicId) else { return }
        let now = clock()
        for id in ids { _ = await save(remote, for: id, at: now) }
    }

    private func removeRemote(_ publicId: String) async {
        deletedRemote.append(publicId)
        if deletedRemote.count > Self.deletedMemory { deletedRemote.removeFirst(deletedRemote.count - Self.deletedMemory) }
        for record in await store.records() where record.remote?.publicId == publicId {
            try? await store.remove(record.id)
        }
        await reload()
    }

    /// This Mac's upload finished: a copy that arrived from elsewhere for the same capture goes.
    private func dropRemoteCopies(of publicId: String, keeping id: UUID) async {
        for record in await store.records() where record.id != id && record.source == .remote && record.remote?.publicId == publicId {
            try? await store.remove(record.id)
        }
    }

    // MARK: - Deleting

    /// Deletes a capture: on the server first (if it was uploaded), then from this Mac's store.
    /// A capture already gone on the server still goes here. If the server can't be reached it
    /// stays, and the answer is false. Only the store's own copies are removed, never anything
    /// in the screenshot folder; the server's echo can't bring it back (`deletedRemote`).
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
            deletedRemote.append(publicId)
            if deletedRemote.count > Self.deletedMemory { deletedRemote.removeFirst(deletedRemote.count - Self.deletedMemory) }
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

extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async -> T) async -> T? {
        switch self {
        case .some(let value): await transform(value)
        case .none: nil
        }
    }
}

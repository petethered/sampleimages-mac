import AppKit
import Foundation
import Observation
import os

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
        public static let linkReady = "Link ready in Capture"
        public static let uploadFailed = "⚠ Upload failed: retry"
        public static let stillUploading = "Still uploading…"
        public static let refreshFailed = "Couldn't refresh the link: check your connection"
        public static let shareFailed = "Couldn't share it: check your connection"
        public static let deletedOnWeb = "This capture was deleted on the web."
        public static let signInToCopy = "Sign in again to copy links."
        public static let signInForLink = "Sign in to upload: the link will be in Capture"
        public static let verifyForLink = "Verify your email to upload: the link will be in Capture"
        public static let stillUploadingLink = "Still uploading: the link will be in Capture"
    }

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
    @ObservationIgnored private let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "engine")

    public init(settings: AppSettings, store: LocalStore, queue: UploadQueue, api: CaptureAPI, analyzer: ImageAnalyzing,
                context: ContextProvider, writer: ClipboardWriter,
                clock: @escaping () -> Date = { Date() }) {
        self.settings = settings; self.store = store; self.queue = queue; self.api = api; self.analyzer = analyzer
        self.contextProvider = context; self.writer = writer; self.clock = clock
    }

    public func reload() async {
        records = await store.records()
    }

    // MARK: - Capturing

    /// Stores, analyses and queues a new capture. The same pixels twice make one capture.
    public func ingest(_ data: Data, source: CaptureSource, frontmost: FrontApp?, filename: String?) async {
        let now = clock()
        let normalized: NormalizedImage
        do {
            normalized = try await Task.detached(priority: .userInitiated) { try ImageNormalizer.normalize(data) }.value
        } catch {
            log.info("ignored a capture that isn't a usable image")
            return
        }
        if let existing = await store.record(withPixelHash: normalized.pixelHash) {
            if source == .hotkey { await copyExistingForHotkey(existing) }
            return
        }
        guard inFlight.insert(normalized.pixelHash).inserted else { return }
        defer { inFlight.remove(normalized.pixelHash) }

        async let pendingContext = contextProvider.context(for: frontmost)
        let (thumb, analysis) = await Task.detached(priority: .userInitiated) { [analyzer] in
            let thumb = ImageNormalizer.thumbnail(normalized.data) ?? Data()
            let analysis = await ImageNormalizer.cgImage(normalized.data).asyncMap { await analyzer.analyze($0) } ?? .empty
            return (thumb, analysis)
        }.value
        let context = await pendingContext

        let kind: CaptureKind = (source != .clipboard || normalized.isScreenshot) ? .screenshot : .clipboard
        let id = UUID()
        let meta = CaptureMeta(kind: kind, createdAt: Int(now.timeIntervalSince1970), app: context.app,
                               window: context.window, url: context.url, ocr: analysis.ocr, tags: analysis.tags,
                               filename: filename).truncated()
        let record = CaptureRecord(id: id, createdAt: now, kind: kind, source: source, meta: meta,
                                   pixelHash: normalized.pixelHash, imageFile: "\(id.uuidString).\(normalized.ext)",
                                   thumbFile: "\(id.uuidString).jpg", mime: normalized.mime, status: .queued,
                                   copyURLWhenUploadedBy: source == .hotkey ? now.addingTimeInterval(Self.hotkeyCopyWindow) : nil)
        do {
            try await store.add(record, image: normalized.data, thumb: thumb)
        } catch {
            log.error("couldn't save a capture: \(error.localizedDescription, privacy: .public)")
            return
        }
        await reload()
        await queue.kick()
        if source == .hotkey { await startHotkeyFeedback(id) }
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
        case .queued, .uploading: announce(HUDMessage.stillUploadingLink)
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
        await reload()
        guard let deadline = record.copyURLWhenUploadedBy else { return }
        switch record.status {
        case .uploaded:
            await clearCopyDeadline(record.id)
            if clock() <= deadline {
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
        let url = await store.imageURL(for: record)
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
        if LinkPolicy.needsRefresh(fetchedAt: record.remoteFetchedAt, now: now) {
            do {
                remote = try await api.capture(remote.publicId)
                record = await save(remote, for: id, at: now) ?? record
            } catch {
                // Only being offline (or a server hiccup) justifies falling back to the stored link.
                guard Self.isTransient(error), LinkPolicy.safeToCopy(remote.url, shared: remote.shared, now: now) else {
                    announce(Self.message(for: error, fallback: HUDMessage.refreshFailed))
                    return
                }
            }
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

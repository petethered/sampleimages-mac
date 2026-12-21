import Foundation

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

/// The copy buttons, and the link a Control-Shift-4 capture puts on the clipboard: picks
/// what to copy, refreshes a link close to expiring, and says what happened in the HUD.
@MainActor
final class LinkCopier {
    private unowned let context: EngineContext

    init(context: EngineContext) {
        self.context = context
    }

    // MARK: - Copy buttons

    /// Copies the image itself (as PNG), so pasting locally works as before.
    func copyImage(_ id: UUID) async {
        guard let record = await context.store.record(id: id) else { return }
        let url = context.store.imageURL(for: record)
        let mime = record.mime
        let png = await Task.detached(priority: .userInitiated) { () -> Data? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            if mime == "image/png" { return data }
            return ImageNormalizer.cgImage(data).flatMap { ImageNormalizer.encode($0, as: .png) }
        }.value
        guard let png else { return }
        context.writer.copyImage(png)
        context.announce(HUDMessage.imageCopied)
    }

    func copy(_ kind: CopyKind, id: UUID) async {
        guard var record = await context.store.record(id: id) else { return }
        guard record.status == .uploaded, var remote = record.remote else {
            context.announce(HUDMessage.stillUploading)
            return
        }
        let now = context.now()
        if kind == .shareLink {
            // Always ask the server: it may have been unshared or deleted on the web since.
            do {
                remote = try await context.api.setShared(remote.publicId, true)
                record = await context.save(remote, for: id, at: now) ?? record
            } catch {
                context.announce(Self.message(for: error, fallback: HUDMessage.shareFailed))
                return
            }
            context.writer.copyString(remote.shareUrl)
            context.announce(HUDMessage.shareCopied)
            return
        }
        do {
            // Only being offline (or a server hiccup) justifies falling back to the stored link.
            remote = try await freshRemote(id)
            record = await context.store.record(id: id) ?? record
        } catch {
            context.announce(Self.message(for: error, fallback: HUDMessage.refreshFailed))
            return
        }
        if kind == .aiPaste {
            context.writer.copyString(AIPasteFormatter.format(record, link: remote.url, timeZone: .current))
            context.announce(HUDMessage.aiCopied)
        } else {
            context.writer.copyString(remote.url)
            context.announce(HUDMessage.linkCopied)
        }
    }

    /// The record's links, refreshed from the API first when they're close to expiring.
    /// When the refresh fails only because the network is down and the stored link is still
    /// safe to hand out, the stored one is used; otherwise the error is thrown.
    func freshRemote(_ id: UUID) async throws -> RemoteCapture {
        guard let record = await context.store.record(id: id), var remote = record.remote else {
            throw APIError.network("not uploaded")
        }
        let now = context.now()
        guard LinkPolicy.needsRefresh(fetchedAt: record.remoteFetchedAt, now: now) else { return remote }
        do {
            remote = try await context.api.capture(remote.publicId)
            _ = await context.save(remote, for: id, at: now)
        } catch {
            guard Self.isTransient(error), LinkPolicy.safeToCopy(remote.url, shared: remote.shared, now: now) else { throw error }
        }
        return remote
    }

    // MARK: - Control-Shift-4

    /// Tells the user straight away when a Control-Shift-4 link can't arrive in time,
    /// and checks back when the 60 s copy window closes.
    func startHotkeyFeedback(_ id: UUID) async {
        let queueSignedOut = await context.queue.signedOut
        if !context.signedIn || queueSignedOut {
            context.announce(HUDMessage.signInForLink)
            return
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(CaptureEngine.hotkeyCopyWindow))
            await self?.hotkeyDeadlinePassed(id)
        }
    }

    /// The copy window closed: if the upload hasn't finished, say where the link will be.
    func hotkeyDeadlinePassed(_ id: UUID) async {
        guard let record = await context.store.record(id: id), record.copyURLWhenUploadedBy != nil else { return }
        switch record.status {
        case .queued, .uploading:
            context.announce(record.copyUnlessClipboardChangedFrom == nil ? HUDMessage.stillUploadingLink : HUDMessage.uploadingWillCopy)
        case .uploaded, .failed, .held: break
        }
    }

    /// Control-Shift-4 on something already captured: copy its link now, or when it uploads.
    func copyExistingForHotkey(_ existing: CaptureRecord) async {
        if existing.status == .uploaded {
            await copy(context.settings.controlShift4Copies, id: existing.id)
        } else {
            let deadline = context.now().addingTimeInterval(CaptureEngine.hotkeyCopyWindow)
            _ = try? await context.store.update(existing.id) { $0.copyURLWhenUploadedBy = deadline }
            await context.reload()
            await context.queue.kick()
        }
    }

    /// A record changed: if it's a Control-Shift-4 capture waiting for its link, copy the link
    /// (in time, and unless the clipboard changed meanwhile) or say where it is.
    func recordDidChange(_ record: CaptureRecord) async {
        guard let deadline = record.copyURLWhenUploadedBy else { return }
        switch record.status {
        case .uploaded:
            await clearCopyDeadline(record.id)
            let clipboardChanged = record.copyUnlessClipboardChangedFrom.map { $0 != context.writer.changeCount } ?? false
            if context.now() <= deadline, !clipboardChanged {
                await copy(context.settings.controlShift4Copies, id: record.id)
            } else {
                context.announce(HUDMessage.linkReady)
            }
        case .failed:
            await clearCopyDeadline(record.id)
            context.announce(HUDMessage.uploadFailed)
        case .held:
            context.announce(HUDMessage.verifyForLink)
        case .queued, .uploading:
            break
        }
    }

    private func clearCopyDeadline(_ id: UUID) async {
        _ = try? await context.store.update(id) { $0.copyURLWhenUploadedBy = nil }
        await context.reload()
    }

    // MARK: - Errors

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
}

import Foundation

/// Images dropped together on the menu-bar icon or the menu: their links are copied
/// together, one per line in drop order, once all have uploaded, if that happens within the
/// same 60 s as Control-Shift-4.
@MainActor
final class DropBatcher {
    private struct Batch {
        var ids: [UUID]
        let deadline: Date
    }

    private unowned let context: EngineContext
    private let links: LinkCopier
    private var batches: [UUID: Batch] = [:]

    init(context: EngineContext, links: LinkCopier) {
        self.context = context
        self.links = links
    }

    /// Starts a batch for the captures a drop made (`ids`, in drop order), or says why it can't.
    func start(_ ids: [UUID], failedDownloads: Int) async {
        guard !ids.isEmpty else {
            context.announce(failedDownloads > 0 ? HUDMessage.downloadFailed : HUDMessage.onlyImages)
            return
        }
        let queueSignedOut = await context.queue.signedOut
        if !context.signedIn || queueSignedOut {
            context.announce(HUDMessage.signInForLink)
            return
        }
        let batchID = UUID()
        batches[batchID] = Batch(ids: ids, deadline: context.now().addingTimeInterval(CaptureEngine.hotkeyCopyWindow))
        await settle()
        guard batches[batchID] != nil else { return }
        context.announce(ids.count == 1 ? HUDMessage.uploadingWillCopy : HUDMessage.dropUploadingSeveral)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(CaptureEngine.hotkeyCopyWindow))
            await self?.expire()
        }
    }

    /// Whether a batch is waiting on this capture.
    func isWaiting(on id: UUID) -> Bool {
        batches.values.contains { $0.ids.contains(id) }
    }

    /// Batches whose 60 s are up stop waiting: their links stay in the menu.
    func expire() async {
        let now = context.now()
        let expired = batches.filter { $0.value.deadline < now }
        guard !expired.isEmpty else { return }
        for id in expired.keys { batches[id] = nil }
        context.announce(HUDMessage.linksReady)
    }

    /// Copies the links of every batch whose images have all uploaded; drops failed images
    /// from their batch, and whole batches that wait on email verification.
    func settle() async {
        for (batchID, batch) in batches {
            var remaining: [CaptureRecord] = []
            var failed = false
            var held = false
            for id in batch.ids {
                guard let record = await context.store.record(id: id) else { continue }
                switch record.status {
                case .failed: failed = true
                case .held: held = true
                default: remaining.append(record)
                }
            }
            // The awaits above let another settle run: act only if this batch still waits.
            guard batches[batchID] != nil else { continue }
            if held {
                batches[batchID] = nil
                context.announce(HUDMessage.verifyForLink)
                continue
            }
            batches[batchID]?.ids = remaining.map(\.id)
            if remaining.isEmpty {
                batches[batchID] = nil
                if failed { context.announce(HUDMessage.uploadFailed) }
                continue
            }
            guard remaining.allSatisfy({ $0.status == .uploaded }) else {
                if failed { context.announce(HUDMessage.uploadFailed) }
                continue
            }
            batches[batchID] = nil
            guard context.now() <= batch.deadline else {
                context.announce(HUDMessage.linksReady)
                continue
            }
            var found: [String] = []
            for record in remaining {
                if let link = try? await links.freshRemote(record.id).url { found.append(link) }
            }
            guard !found.isEmpty else {
                context.announce(HUDMessage.refreshFailed)
                continue
            }
            context.writer.copyString(found.joined(separator: "\n"))
            context.announce(HUDMessage.linksCopied(found.count))
        }
    }
}

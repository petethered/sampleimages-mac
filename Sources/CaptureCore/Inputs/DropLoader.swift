import AppKit
import Foundation
import os

/// Receives a file promise. NSFilePromiseReceiver conforms; tests use fakes.
public protocol PromiseReceiving: Sendable {
    /// Starts receiving straight away and calls `done` once, with the files received (none on failure).
    func startReceiving(into directory: URL, done: @escaping @Sendable ([URL]) -> Void)
}

// Safe because a receiver is only handed from the drop (main actor) to DropLoader, which calls
// `startReceiving` once and touches nothing else on it; AppKit drives the transfer on its own queue.
extension NSFilePromiseReceiver: @retroactive @unchecked Sendable {}
extension NSFilePromiseReceiver: PromiseReceiving {
    public func startReceiving(into directory: URL, done: @escaping @Sendable ([URL]) -> Void) {
        let expected = max(fileNames.count, 1)
        // Safe because both are only touched inside `lock`, from AppKit's callbacks.
        let lock = NSLock()
        nonisolated(unsafe) var urls: [URL] = []
        nonisolated(unsafe) var calls = 0
        receivePromisedFiles(atDestination: directory, options: [:], operationQueue: OperationQueue()) { url, error in
            let finished: [URL]? = lock.withLock {
                calls += 1
                if error == nil { urls.append(url) }
                return calls == expected ? urls : nil
            }
            if let finished { done(finished) }
        }
    }
}

/// A file promise whose files started arriving when the drop happened. AppKit expects the
/// promise to be taken up during the drop itself, so AppModel creates these right away and
/// DropLoader waits for them later, in drop order.
// Safe because its mutable state is guarded by `lock`.
public final class PendingPromise: @unchecked Sendable {
    let folder: URL
    private let lock = NSLock()
    private var result: [URL]?
    private var waiters: [CheckedContinuation<[URL], Never>] = []

    public init(_ receiver: any PromiseReceiving, root: URL = DropLoader.promiseRoot) {
        folder = root.appending(path: UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        receiver.startReceiving(into: folder) { [weak self] urls in self?.finish(urls) }
    }

    /// The received files, or none if they don't arrive within `timeout` (a stalled browser download).
    func files(timeout: Duration) async -> [URL] {
        if let done = lock.withLock({ result }) { return done }
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.finish([])
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { continuation in
            let done: [URL]? = lock.withLock {
                if let result { return result }
                waiters.append(continuation)
                return nil
            }
            if let done { continuation.resume(returning: done) }
        }
    }

    /// Deletes the folder the files were received into.
    func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func finish(_ urls: [URL]) {
        let waiting: [CheckedContinuation<[URL], Never>] = lock.withLock {
            guard result == nil else { return [] }
            result = urls
            defer { waiters = [] }
            return waiters
        }
        for waiter in waiting { waiter.resume(returning: urls) }
    }
}

/// The slow half of a drop: waits for file promises and downloads addresses, keeping order.
public enum DropLoader {
    /// Promised files land in fresh folders here and are deleted once read.
    public static let promiseRoot = FileManager.default.temporaryDirectory.appending(path: "CaptureDrops")
    public static let promiseTimeout: Duration = .seconds(30)
    private static let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "drop")

    public static func load(_ items: [DropItem], promises: [PendingPromise], fetcher: any RemoteImageFetching,
                            promiseTimeout: Duration = promiseTimeout)
        async -> (images: [DroppedImage], skipped: Int, failedDownloads: Int) {
        defer { promises.forEach { $0.cleanUp() } }
        var images: [DroppedImage] = []
        var skipped = 0
        var failedDownloads = 0
        for item in items {
            switch item {
            case .image(let image):
                images.append(image)
            case .promise(let index, let sourceURL):
                guard promises.indices.contains(index) else { skipped += 1; continue }
                let files = await promises[index].files(timeout: promiseTimeout)
                if files.isEmpty {
                    log.notice("a file promise wasn't received")
                    failedDownloads += 1
                }
                for url in files {
                    // Judged by content: a promised image's name often has no extension.
                    guard let data = try? Data(contentsOf: url), RemoteImageFetcher.looksLikeImage(data) else {
                        skipped += 1
                        continue
                    }
                    images.append(DroppedImage(data: data, filename: url.lastPathComponent, sourceURL: sourceURL))
                }
            case .remote(let url):
                do {
                    let data = try await fetcher.fetch(url)
                    let name = url.lastPathComponent
                    images.append(DroppedImage(data: data, filename: name.isEmpty || name == "/" ? nil : name, sourceURL: url.absoluteString))
                } catch RemoteImageFetcher.Failure.notImage {
                    skipped += 1
                } catch {
                    log.notice("a dropped address couldn't be downloaded")
                    failedDownloads += 1
                }
            }
        }
        return (images, skipped, failedDownloads)
    }
}

import AppKit
import Foundation
import UniformTypeIdentifiers
import os

/// Receives a file promise into a folder. NSFilePromiseReceiver conforms; tests use a fake.
public protocol PromiseReceiving: Sendable {
    func receive(into directory: URL) async throws -> [URL]
}

extension NSFilePromiseReceiver: @retroactive @unchecked Sendable {}
extension NSFilePromiseReceiver: PromiseReceiving {
    public func receive(into directory: URL) async throws -> [URL] {
        let expected = max(fileNames.count, 1)
        let queue = OperationQueue()
        return try await withCheckedThrowingContinuation { continuation in
            let lock = NSLock()
            var urls: [URL] = []
            var calls = 0
            var failure: Error?
            receivePromisedFiles(atDestination: directory, options: [:], operationQueue: queue) { url, error in
                lock.lock()
                calls += 1
                if let error { failure = error } else { urls.append(url) }
                let done = calls == expected
                lock.unlock()
                guard done else { return }
                if urls.isEmpty, let failure { continuation.resume(throwing: failure) } else { continuation.resume(returning: urls) }
            }
        }
    }
}

/// The slow half of a drop: receives file promises and downloads addresses, keeping order.
public enum DropLoader {
    /// Promised files land in fresh folders here and are deleted once read.
    public static let promiseRoot = FileManager.default.temporaryDirectory.appending(path: "CaptureDrops")
    private static let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "drop")

    public static func load(_ items: [DropItem], promises: [any PromiseReceiving], fetcher: any RemoteImageFetching)
        async -> (images: [DroppedImage], skipped: Int, failedDownloads: Int) {
        var images: [DroppedImage] = []
        var skipped = 0
        var failedDownloads = 0
        for item in items {
            switch item {
            case .image(let image):
                images.append(image)
            case .promise(let index, let sourceURL):
                guard promises.indices.contains(index) else { skipped += 1; continue }
                let received = await receive(promises[index])
                if received.isEmpty { failedDownloads += 1 }
                for var image in received {
                    guard isImageName(image.filename) else {
                        skipped += 1
                        continue
                    }
                    image.sourceURL = sourceURL
                    images.append(image)
                }
            case .remote(let url):
                do {
                    let data = try await fetcher.fetch(url)
                    let name = url.lastPathComponent
                    images.append(DroppedImage(data: data, filename: name.isEmpty || name == "/" ? nil : name, sourceURL: url.absoluteString))
                } catch RemoteImageFetcher.Failure.notImage {
                    skipped += 1
                } catch {
                    log.info("a dropped address couldn't be downloaded")
                    failedDownloads += 1
                }
            }
        }
        return (images, skipped, failedDownloads)
    }

    private static func isImageName(_ name: String?) -> Bool {
        guard let ext = name.map({ ($0 as NSString).pathExtension }), !ext.isEmpty else { return false }
        return UTType(filenameExtension: ext)?.conforms(to: .image) == true
    }

    /// The promised files' bytes; the folder they were written to is removed afterwards.
    private static func receive(_ promise: any PromiseReceiving) async -> [DroppedImage] {
        let folder = promiseRoot.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let urls = try await promise.receive(into: folder)
            return urls.compactMap { url in
                (try? Data(contentsOf: url)).map { DroppedImage(data: $0, filename: url.lastPathComponent, sourceURL: nil) }
            }
        } catch {
            log.info("a file promise couldn't be received")
            return []
        }
    }
}

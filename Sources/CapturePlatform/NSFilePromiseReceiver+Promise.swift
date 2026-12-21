import AppKit
import CaptureCore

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

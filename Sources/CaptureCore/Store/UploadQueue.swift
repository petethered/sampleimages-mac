import Foundation
import os

/// Uploads queued captures one at a time, oldest first. Survives restarts because its
/// state is the records in `LocalStore`.
public actor UploadQueue {
    public static let heldMessage = "Verify your email to upload"
    public static let maxBackoff = 300
    public static let heldRecheck: Duration = .seconds(300)
    /// Server errors (5xx, rate limits) for one capture before it's marked failed, so it can't
    /// block the queue forever. Network errors don't count: offline is offline for every capture.
    public static let maxServerAttempts = 8

    private let store: LocalStore
    private let api: CaptureAPI
    private let clock: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private let log = Logger(subsystem: "com.meezer.capturesampleimages", category: "upload")
    private var wakeups: AsyncStream<Void>.Continuation?
    /// The backoff wait in progress, so `kick()` can cut it short.
    private var backoffWait: Task<Void, Error>?
    private var backoffInterrupted = false

    /// Set when the API rejects the token. Nothing uploads until `resume()`.
    public private(set) var signedOut = false

    public init(store: LocalStore, api: CaptureAPI,
                clock: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.store = store
        self.api = api
        self.clock = clock
        self.sleep = sleep
    }

    /// The long-lived loop: drains on start, on every `kick()`, and every 5 minutes.
    public func run(onChange: @escaping @Sendable (CaptureRecord) async -> Void) async {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        wakeups = continuation
        let ticker = Task { [sleep] in
            while !Task.isCancelled {
                try? await sleep(Self.heldRecheck)
                continuation.yield()
            }
        }
        defer { ticker.cancel() }
        continuation.yield()
        for await _ in stream {
            await requeueHeld()
            await drain(onChange: onChange)
        }
    }

    /// Asks the loop to look for work now. A backoff wait in progress ends early and
    /// retries straight away (a new capture after the network returns shouldn't wait 5 minutes).
    public func kick() {
        if let backoffWait {
            backoffInterrupted = true
            backoffWait.cancel()
        }
        wakeups?.yield()
    }

    /// Clears the signed-out stop after a new sign-in, and looks for work.
    public func resumeAfterSignIn() {
        signedOut = false
        kick()
    }

    /// Puts a failed or held capture back in the queue.
    public func retry(_ id: UUID) async {
        _ = try? await store.update(id) { r in
            if case .failed = r.status { r.status = .queued }
            if case .held = r.status { r.status = .queued }
        }
        kick()
    }

    /// Held captures go back to queued, so the account check is retried.
    func requeueHeld() async {
        for r in await store.records() {
            if case .held = r.status { _ = try? await store.update(r.id) { $0.status = .queued } }
        }
    }

    /// One pass: uploads every queued capture, oldest first, until none are left or
    /// something account-wide (signed out, unverified email) stops it.
    public func drain(onChange: @Sendable (CaptureRecord) async -> Void) async {
        while !signedOut, let next = await store.records().reversed().first(where: { $0.status == .queued }) {
            guard await upload(next, onChange: onChange) else { return }
        }
    }

    /// Uploads one record, retrying transient errors with backoff.
    /// Returns false when the whole queue should stop.
    private func upload(_ record: CaptureRecord, onChange: @Sendable (CaptureRecord) async -> Void) async -> Bool {
        if let r = try? await store.update(record.id, { $0.status = .uploading }) { await onChange(r) }
        let file: Data
        do {
            file = try Data(contentsOf: await store.imageURL(for: record))
        } catch {
            return await finish(record.id, onChange) { $0.status = .failed("The image file is missing.") }
        }
        var attempt = 0
        var serverAttempts = 0
        while true {
            do {
                let result = try await api.upload(file: file, mime: record.mime, filename: record.imageFile, meta: record.meta)
                let now = clock()
                return await finish(record.id, onChange) {
                    $0.status = .uploaded
                    $0.remote = result.capture
                    $0.remoteFetchedAt = now
                }
            } catch {
                let error = error as? APIError ?? .network("transport")
                switch error {
                case .unauthorized:
                    signedOut = true
                    _ = await finish(record.id, onChange) { $0.status = .queued }
                    return false
                case .emailNotVerified:
                    _ = await finish(record.id, onChange) { $0.status = .held(Self.heldMessage) }
                    return false
                case _ where error.isPermanent:
                    let message = Self.message(for: error)
                    return await finish(record.id, onChange) { $0.status = .failed(message) }
                default:
                    if case .network = error {} else { serverAttempts += 1 }
                    if serverAttempts >= Self.maxServerAttempts {
                        return await finish(record.id, onChange) { $0.status = .failed(Self.keptFailing) }
                    }
                    attempt += 1
                    var retryAfter: Int?
                    if case .rateLimited(let after) = error { retryAfter = after }
                    log.info("upload retry \(attempt, privacy: .public): \(String(describing: error), privacy: .public)")
                    switch await wait(Self.backoff(attempt: attempt, retryAfter: retryAfter)) {
                    case .elapsed: break
                    case .interrupted: attempt = 0
                    case .cancelled: return false
                    }
                }
            }
        }
    }

    private enum WaitResult { case elapsed, interrupted, cancelled }

    /// Waits out a backoff unless `kick()` ends it early.
    private func wait(_ duration: Duration) async -> WaitResult {
        backoffInterrupted = false
        let task = Task { [sleep] in try await sleep(duration) }
        backoffWait = task
        defer { backoffWait = nil }
        do {
            try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            return .elapsed
        } catch {
            return backoffInterrupted ? .interrupted : .cancelled
        }
    }

    private func finish(_ id: UUID, _ onChange: @Sendable (CaptureRecord) async -> Void,
                        _ change: @Sendable (inout CaptureRecord) -> Void) async -> Bool {
        if let r = try? await store.update(id, change) { await onChange(r) }
        return true
    }

    /// `min(2^attempt, 300)` seconds, or the server's Retry-After (also capped).
    static func backoff(attempt: Int, retryAfter: Int?) -> Duration {
        if let retryAfter { return .seconds(min(max(retryAfter, 1), maxBackoff)) }
        return .seconds(min(1 << min(attempt, 16), maxBackoff))
    }

    static let keptFailing = "The server kept failing on this one."

    static func message(for error: APIError) -> String {
        switch error {
        case .tooLarge: "Too large to upload (25 MB limit)."
        case .unsupportedType: "This kind of image can't be uploaded."
        case .invalidField(let m), .rejected(_, let m): m
        default: "Upload failed."
        }
    }
}

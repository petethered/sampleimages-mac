import Foundation
@testable import CaptureCore

/// An in-memory token store for tests and previews.
public final class MemoryTokenStore: TokenStoring, @unchecked Sendable {
    private var token: String?
    private let lock = NSLock()
    public init(_ token: String? = nil) { self.token = token }
    public func read() -> String? { lock.withLock { token } }
    /// Makes write(_:) throw, as a Keychain that refuses would.
    public var failWrites: Bool {
        get { lock.withLock { _failWrites } }
        set { lock.withLock { _failWrites = newValue } }
    }
    private var _failWrites = false
    public struct WriteFailed: Error {}

    public func write(_ token: String) throws {
        try lock.withLock {
            if _failWrites { throw WriteFailed() }
            self.token = token
        }
    }
    public func delete() { lock.withLock { token = nil } }
}

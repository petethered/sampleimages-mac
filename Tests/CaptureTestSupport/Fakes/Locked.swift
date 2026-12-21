import Foundation

/// A lock-protected box for state shared with URLProtocol threads.
public final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    public init(_ value: Value) { self.value = value }
    public func get() -> Value { lock.withLock { value } }
    public func set(_ newValue: Value) { lock.withLock { value = newValue } }
    public func mutate<T>(_ body: (inout Value) -> T) -> T { lock.withLock { body(&value) } }
}

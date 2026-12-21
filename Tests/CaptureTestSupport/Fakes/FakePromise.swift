import Foundation
@testable import CaptureCore

public struct FakePromise: PromiseReceiving {
    public let name: String
    public let data: Data
    public init(name: String, data: Data) { self.name = name; self.data = data }
    public func startReceiving(into directory: URL, done: @escaping @Sendable ([URL]) -> Void) {
        let url = directory.appending(path: name)
        try? data.write(to: url)
        done([url])
    }
}

/// A browser download that never finishes.
public struct StalledPromise: PromiseReceiving {
    public init() {}
    public func startReceiving(into directory: URL, done: @escaping @Sendable ([URL]) -> Void) {}
}

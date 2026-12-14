import Foundation
import Testing
@testable import CaptureCore

struct TokenStoreTests {
    @Test func keychainRoundTrip() throws {
        let store = KeychainTokenStore(service: "com.meezer.capturesampleimages.tests-\(UUID().uuidString)")
        defer { store.delete() }
        #expect(store.read() == nil)
        try store.write("first")
        #expect(store.read() == "first")
        try store.write("second")
        #expect(store.read() == "second")
        store.delete()
        #expect(store.read() == nil)
    }

    @Test func memoryStoreRoundTrip() throws {
        let store = MemoryTokenStore()
        try store.write("t")
        #expect(store.read() == "t")
        store.delete()
        #expect(store.read() == nil)
    }
}

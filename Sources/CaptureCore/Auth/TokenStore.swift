import Foundation
import Security

/// Where the device token lives.
public protocol TokenStoring: Sendable {
    func read() -> String?
    func write(_ token: String) throws
    func delete()
}

public struct KeychainError: Error, Equatable {
    public let status: OSStatus
}

/// The device token in the login Keychain. This uses the file-based keychain, because the
/// data-protection keychain needs a provisioning profile, which a Developer ID app doesn't have.
public struct KeychainTokenStore: TokenStoring {
    public let service: String
    public let account: String

    public init(service: String = "com.meezer.capturesampleimages", account: String = "deviceToken") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func write(_ token: String) throws {
        let data = Data(token.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "Capture device token"
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw KeychainError(status: added) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    public func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

/// An in-memory token store for tests and previews.
public final class MemoryTokenStore: TokenStoring, @unchecked Sendable {
    private var token: String?
    private let lock = NSLock()
    public init(_ token: String? = nil) { self.token = token }
    public func read() -> String? { lock.withLock { token } }
    public func write(_ token: String) throws { lock.withLock { self.token = token } }
    public func delete() { lock.withLock { token = nil } }
}

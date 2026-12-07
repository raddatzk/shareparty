import Foundation
import Security

/// Where secrets (the password hash, later the TLS/CA keys) live. Behind a protocol so Core is
/// testable without the Keychain: the app uses `KeychainSecretStore`, tests use `InMemorySecretStore`
/// (mirrors sshvault's "hardware behind interfaces").
public protocol SecretStore: Sendable {
    func data(for key: String) throws -> Data?
    func set(_ data: Data?, for key: String) throws
}

/// In-memory store for tests.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    public init() {}

    public func data(for key: String) throws -> Data? {
        lock.withLock { items[key] }
    }

    public func set(_ data: Data?, for key: String) throws {
        lock.withLock { items[key] = data }
    }
}

public enum KeychainError: Error, Equatable {
    case unexpectedStatus(OSStatus)

    /// The data-protection keychain refused because the build carries no keychain entitlement (no
    /// provisioning profile: an ad-hoc or development build).
    public var isMissingEntitlement: Bool { self == .unexpectedStatus(errSecMissingEntitlement) }
}

/// A generic-password Keychain item per key, under one service.
///
/// Two backends (CONCEPT.md "Secrets and the Keychain"): the **data-protection keychain**, where access
/// follows the app's keychain access group — granted by the Developer ID provisioning profile — so no
/// build of the app ever triggers a password prompt; and the **legacy (file-based) login keychain**,
/// where every item carries an ACL of trusted code signatures and macOS asks for the login password
/// whenever a build doesn't match it. The app uses `MigratingSecretStore` over both.
public struct KeychainSecretStore: SecretStore {
    public enum Backend: Sendable, Equatable {
        case legacy
        case dataProtection(accessGroup: String)
    }

    let service: String
    let backend: Backend

    public init(service: String = "me.raddatz.shareparty", backend: Backend = .legacy) {
        self.service = service
        self.backend = backend
    }

    private func query(_ key: String) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: key]
        if case let .dataProtection(group) = backend {
            query[kSecUseDataProtectionKeychain as String] = true
            query[kSecAttrAccessGroup as String] = group
        }
        return query
    }

    public func data(for key: String) throws -> Data? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw KeychainError.unexpectedStatus(status)
        }
    }

    public func set(_ data: Data?, for key: String) throws {
        guard let data else {
            let status = SecItemDelete(query(key) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw KeychainError.unexpectedStatus(status)
            }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query(key) as CFDictionary, attributes as CFDictionary)
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var add = query(key)
            add.merge(attributes) { _, new in new }
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.unexpectedStatus(addStatus) }
        default:
            throw KeychainError.unexpectedStatus(updateStatus)
        }
    }
}

/// Reads and writes the `primary` store (the data-protection keychain) and moves secrets over from
/// the `legacy` store (the login keychain) the first time each is read. The legacy copy is kept, so an
/// older version of the app still finds its secrets; a deletion removes both, so a secret can't come
/// back from the legacy store. Without the keychain entitlement (an ad-hoc or development build, no
/// provisioning profile) the primary store refuses and everything goes to the legacy store.
public struct MigratingSecretStore: SecretStore {
    let primary: any SecretStore
    let legacy: any SecretStore

    public init(primary: any SecretStore, legacy: any SecretStore) {
        self.primary = primary
        self.legacy = legacy
    }

    public func data(for key: String) throws -> Data? {
        do {
            if let data = try primary.data(for: key) { return data }
        } catch let error as KeychainError where error.isMissingEntitlement {
            return try legacy.data(for: key)
        }
        guard let data = try legacy.data(for: key) else { return nil }
        try primary.set(data, for: key)
        return data
    }

    public func set(_ data: Data?, for key: String) throws {
        do {
            try primary.set(data, for: key)
        } catch let error as KeychainError where error.isMissingEntitlement {
            try legacy.set(data, for: key)
            return
        }
        if data == nil { try legacy.set(nil, for: key) }
    }
}

import Foundation
import Security
import Testing
@testable import SharepartyCore

/// A primary store that behaves like the data-protection keychain in a build without the entitlement.
private struct UnentitledStore: SecretStore {
    func data(for key: String) throws -> Data? { throw KeychainError.unexpectedStatus(errSecMissingEntitlement) }
    func set(_ data: Data?, for key: String) throws { throw KeychainError.unexpectedStatus(errSecMissingEntitlement) }
}

/// Counts reads, to show the legacy store is left alone once a secret has moved.
private final class CountingStore: SecretStore, @unchecked Sendable {
    let inner = InMemorySecretStore()
    private(set) var reads = 0
    func data(for key: String) throws -> Data? { reads += 1; return try inner.data(for: key) }
    func set(_ data: Data?, for key: String) throws { try inner.set(data, for: key) }
}

@Suite struct MigratingSecretStoreTests {
    private let secret = Data("secret".utf8)

    @Test func aSecretOnlyInTheLegacyStoreMovesOverOnFirstRead() throws {
        let primary = InMemorySecretStore()
        let legacy = CountingStore()
        try legacy.set(secret, for: "ca-key")
        let store = MigratingSecretStore(primary: primary, legacy: legacy)

        #expect(try store.data(for: "ca-key") == secret)
        #expect(try primary.data(for: "ca-key") == secret)
        // Copied, not moved: an older version that still reads the legacy store keeps working.
        #expect(try legacy.inner.data(for: "ca-key") == secret)

        let readsAfterMigration = legacy.reads
        #expect(try store.data(for: "ca-key") == secret)
        #expect(legacy.reads == readsAfterMigration)
    }

    @Test func writesGoToThePrimaryStoreOnly() throws {
        let primary = InMemorySecretStore()
        let legacy = InMemorySecretStore()
        let store = MigratingSecretStore(primary: primary, legacy: legacy)

        try store.set(secret, for: "password-hash")
        #expect(try primary.data(for: "password-hash") == secret)
        #expect(try legacy.data(for: "password-hash") == nil)
    }

    @Test func deletingRemovesTheLegacyCopyTooSoItCannotComeBack() throws {
        let primary = InMemorySecretStore()
        let legacy = InMemorySecretStore()
        try legacy.set(secret, for: "server-key")
        let store = MigratingSecretStore(primary: primary, legacy: legacy)
        _ = try store.data(for: "server-key")

        try store.set(nil, for: "server-key")
        #expect(try store.data(for: "server-key") == nil)
        #expect(try legacy.data(for: "server-key") == nil)
    }

    @Test func aMissingSecretStaysMissing() throws {
        let store = MigratingSecretStore(primary: InMemorySecretStore(), legacy: InMemorySecretStore())
        #expect(try store.data(for: "content-key") == nil)
    }

    @Test func withoutTheEntitlementItFallsBackToTheLegacyStore() throws {
        // An ad-hoc or development build has no provisioning profile, so no data-protection keychain.
        let legacy = InMemorySecretStore()
        let store = MigratingSecretStore(primary: UnentitledStore(), legacy: legacy)

        try store.set(secret, for: "password-hash")
        #expect(try legacy.data(for: "password-hash") == secret)
        #expect(try store.data(for: "password-hash") == secret)
        try store.set(nil, for: "password-hash")
        #expect(try store.data(for: "password-hash") == nil)
    }

    @Test func otherPrimaryErrorsAreNotSwallowed() {
        struct Broken: SecretStore {
            func data(for key: String) throws -> Data? { throw KeychainError.unexpectedStatus(errSecInteractionNotAllowed) }
            func set(_ data: Data?, for key: String) throws { throw KeychainError.unexpectedStatus(errSecInteractionNotAllowed) }
        }
        let store = MigratingSecretStore(primary: Broken(), legacy: InMemorySecretStore())
        #expect(throws: KeychainError.self) { try store.data(for: "ca-key") }
    }
}

import Foundation
import Sodium

/// The single user's password (CONCEPT.md "Login and session"): hashed with Argon2id (libsodium
/// `crypto_pwhash`) and stored only as its encoded hash in the `SecretStore`. The plain password
/// never leaves this type; the hash string carries its own salt and parameters.
public struct Credentials: Sendable {
    public enum Failure: Error { case hashingFailed }

    private let store: SecretStore
    private let key: String

    /// Argon2id parameters, at least the OWASP recommendation (19 MiB, 2 iterations, p=1 via
    /// libsodium's default algorithm). Higher is fine on the Mac.
    private let opsLimit: Int
    private let memLimitBytes: Int

    public init(store: SecretStore, key: String = "password-hash",
                opsLimit: Int = 2, memLimitBytes: Int = 19 * 1024 * 1024) {
        self.store = store
        self.key = key
        self.opsLimit = opsLimit
        self.memLimitBytes = memLimitBytes
    }

    public func hasPassword() throws -> Bool {
        try store.data(for: key) != nil
    }

    /// Hashes and stores the password. Changing it should also end all sessions (caller's job).
    public func setPassword(_ password: String) throws {
        let sodium = Sodium()
        guard let encoded = sodium.pwHash.str(passwd: Array(password.utf8),
                                              opsLimit: opsLimit, memLimit: memLimitBytes) else {
            throw Failure.hashingFailed
        }
        try store.set(Data(encoded.utf8), for: key)
    }

    public func clear() throws {
        try store.set(nil, for: key)
    }

    /// Verifies a password against the stored hash. False when no password is set.
    public func verify(_ password: String) throws -> Bool {
        guard let data = try store.data(for: key), let encoded = String(data: data, encoding: .utf8) else {
            return false
        }
        return Sodium().pwHash.strVerify(hash: encoded, passwd: Array(password.utf8))
    }
}

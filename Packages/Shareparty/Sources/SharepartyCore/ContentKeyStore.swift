import Crypto
import Foundation

/// Manages the content-encryption key (CONCEPT.md "Content encryption"). The raw 256-bit key lives in
/// the `SecretStore` (Keychain) in the clear — the Mac needs it to encrypt and decrypt on the wire
/// without the password at hand — alongside a copy wrapped under the password for the browser to fetch
/// and unwrap locally. The key is stable across password changes, so earlier ciphertext stays readable
/// and a browser that unwrapped under the old password keeps working; only the wrapped copy is
/// re-made.
public struct ContentKeyStore: Sendable {
    private let store: SecretStore
    private let rawKeyName: String
    private let wrapName: String

    public init(store: SecretStore, rawKeyName: String = "content-key", wrapName: String = "content-key-wrap") {
        self.store = store
        self.rawKeyName = rawKeyName
        self.wrapName = wrapName
    }

    public func hasKey() throws -> Bool { try store.data(for: rawKeyName) != nil }

    /// Ensures a content key exists and is wrapped under `password`. Mints a fresh key on the first
    /// call; later calls only re-wrap the existing key (its bytes never change). Call it whenever the
    /// password is set or changed.
    public func provision(password: String) throws {
        let key: SymmetricKey
        if let raw = try store.data(for: rawKeyName) {
            key = SymmetricKey(data: raw)
        } else {
            key = ContentCrypto.randomKey()
            try store.set(key.rawBytes, for: rawKeyName)
        }
        try store.set(ContentCrypto.wrap(contentKey: key, password: password), for: wrapName)
    }

    /// The raw content key for the server to encrypt/decrypt with, or nil if none is provisioned.
    public func contentKey() throws -> SymmetricKey? {
        try store.data(for: rawKeyName).map(SymmetricKey.init(data:))
    }

    /// The password-wrapped key blob the browser fetches and unwraps, or nil if none is provisioned.
    public func wrappedKey() throws -> Data? {
        try store.data(for: wrapName)
    }

    /// Removes both the key and its wrapped copy.
    public func clear() throws {
        try store.set(nil, for: rawKeyName)
        try store.set(nil, for: wrapName)
    }
}

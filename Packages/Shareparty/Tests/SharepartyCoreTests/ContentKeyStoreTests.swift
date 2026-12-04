import Crypto
import Foundation
import Testing
@testable import SharepartyCore

@Suite struct ContentKeyStoreTests {
    @Test func provisionMintsAKeyTheBrowserCanUnwrapWithThePassword() throws {
        let keys = ContentKeyStore(store: InMemorySecretStore())
        #expect(try keys.hasKey() == false)
        try keys.provision(password: "hunter2hunter2")
        #expect(try keys.hasKey())

        let raw = try #require(try keys.contentKey())
        let wrap = try #require(try keys.wrappedKey())
        // What the browser does: unwrap the served blob with the password.
        #expect(try ContentCrypto.unwrap(wrap, password: "hunter2hunter2").rawBytes == raw.rawBytes)
    }

    @Test func theKeyIsStableAcrossAPasswordChangeButTheWrapChanges() throws {
        let keys = ContentKeyStore(store: InMemorySecretStore())
        try keys.provision(password: "first-password")
        let firstKey = try #require(try keys.contentKey()).rawBytes
        let firstWrap = try #require(try keys.wrappedKey())

        try keys.provision(password: "second-password")
        let secondKey = try #require(try keys.contentKey()).rawBytes
        let secondWrap = try #require(try keys.wrappedKey())

        // The content key itself is unchanged, so old ciphertext and old sessions still work...
        #expect(secondKey == firstKey)
        // ...but the wrapped copy is re-made under the new password.
        #expect(secondWrap != firstWrap)
        #expect(try ContentCrypto.unwrap(secondWrap, password: "second-password").rawBytes == secondKey)
        #expect(throws: ContentCrypto.Failure.self) { try ContentCrypto.unwrap(secondWrap, password: "first-password") }
    }

    @Test func clearRemovesEverything() throws {
        let keys = ContentKeyStore(store: InMemorySecretStore())
        try keys.provision(password: "something-long")
        try keys.clear()
        #expect(try keys.hasKey() == false)
        #expect(try keys.contentKey() == nil)
        #expect(try keys.wrappedKey() == nil)
    }
}

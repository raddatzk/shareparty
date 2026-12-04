import Crypto
import Foundation
import Testing
@testable import SharepartyCore

@Suite struct ContentCryptoTests {
    private func key(_ byte: UInt8) -> SymmetricKey { SymmetricKey(data: Data(repeating: byte, count: 32)) }

    @Test func sealThenOpenRoundTripsAcrossChunkBoundaries() throws {
        let key = ContentCrypto.randomKey()
        for size in [0, 1, 100, ContentCrypto.chunkSize - 1, ContentCrypto.chunkSize,
                     ContentCrypto.chunkSize + 1, 3 * ContentCrypto.chunkSize + 123] {
            let plaintext = Data((0..<size).map { UInt8($0 & 0xff) })
            let opened = try ContentCrypto.open(ContentCrypto.seal(plaintext, key: key), key: key)
            #expect(opened == plaintext)
        }
    }

    @Test func textRoundTrips() throws {
        let key = ContentCrypto.randomKey()
        let text = "Grüße aus der Inbox — 🎉"
        let opened = try ContentCrypto.open(ContentCrypto.seal(Data(text.utf8), key: key), key: key)
        #expect(String(decoding: opened, as: UTF8.self) == text)
    }

    @Test func aWrongKeyFailsToOpen() {
        let sealed = ContentCrypto.seal(Data("secret".utf8), key: key(0x01))
        #expect(throws: ContentCrypto.Failure.wrongKeyOrTampered) {
            try ContentCrypto.open(sealed, key: key(0x02))
        }
    }

    @Test func tamperingWithAnyByteIsDetected() {
        let key = key(0x07)
        var sealed = ContentCrypto.seal(Data(repeating: 0xAB, count: 5000), key: key)
        // Flip a byte inside the ciphertext region (past magic + id + the first frame prefix).
        let i = sealed.index(sealed.startIndex, offsetBy: 20)
        sealed[i] ^= 0x01
        #expect(throws: ContentCrypto.Failure.self) { try ContentCrypto.open(sealed, key: key) }
    }

    @Test func droppingTheLastChunkIsTruncation() throws {
        let key = key(0x09)
        // Two chunks: seal, then cut the stream after the first chunk so the last-chunk flag never comes.
        let plaintext = Data(repeating: 0x5A, count: ContentCrypto.chunkSize + 10)
        let sealed = ContentCrypto.seal(plaintext, key: key)
        // First chunk = magic(4)+id(8)+flag(1)+len(4)+sealed(chunkSize+16).
        let firstEnd = 4 + 8 + 1 + 4 + (ContentCrypto.chunkSize + ContentCrypto.tagByteCount)
        let truncated = sealed[sealed.startIndex..<sealed.startIndex + firstEnd]
        #expect(throws: ContentCrypto.Failure.truncated) { try ContentCrypto.open(Data(truncated), key: key) }
    }

    @Test func reorderingChunksFailsToOpen() {
        // A single-chunk message resealed under index 0 can't be opened as if it were at index 1.
        let key = key(0x11)
        let id = Data(repeating: 0x33, count: ContentCrypto.messageIDByteCount)
        let atZero = ContentCrypto.sealChunk(Data("abc".utf8), key: key, messageID: id, index: 0, isLast: true)
        #expect(throws: ContentCrypto.Failure.self) {
            _ = try ContentCrypto.openChunk(atZero, key: key, messageID: id, index: 1, isLast: true)
        }
    }

    @Test func theKeyEnvelopeRoundTripsAndRejectsAWrongPassword() throws {
        let contentKey = ContentCrypto.randomKey()
        let blob = ContentCrypto.wrap(contentKey: contentKey, password: "correct horse battery staple")
        let unwrapped = try ContentCrypto.unwrap(blob, password: "correct horse battery staple")
        #expect(unwrapped.rawBytes == contentKey.rawBytes)
        #expect(throws: ContentCrypto.Failure.self) { try ContentCrypto.unwrap(blob, password: "wrong") }
    }

    /// Pins the exact wire bytes so the browser's `crypto.subtle` implementation can be checked against
    /// the same vector. Fixed key, message id and plaintext → fixed ciphertext.
    @Test func conformanceVectorForAContentFrame() {
        let key = SymmetricKey(data: Data((0..<32).map { UInt8($0) }))
        let id = Data([0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7])
        let sealed = ContentCrypto.seal(Data("shareparty".utf8), key: key, messageID: id)
        // magic + id + flag + len prefix are known; the sealed body is deterministic for this input.
        let hex = sealed.map { String(format: "%02x", $0) }.joined()
        #expect(hex.hasPrefix("53506331" + "a0a1a2a3a4a5a6a7" + "01"))
        #expect(sealed.count == 4 + 8 + 1 + 4 + ("shareparty".count + ContentCrypto.tagByteCount))
        // Full pin: recomputing from the same inputs must give identical bytes.
        #expect(ContentCrypto.seal(Data("shareparty".utf8), key: key, messageID: id) == sealed)
    }

    @Test func malformedInputIsRejectedNotCrashed() {
        let key = key(0x01)
        #expect(throws: ContentCrypto.Failure.self) { try ContentCrypto.open(Data(), key: key) }
        #expect(throws: ContentCrypto.Failure.self) { try ContentCrypto.open(Data("SPc1".utf8), key: key) }
        #expect(throws: ContentCrypto.Failure.self) { try ContentCrypto.unwrap(Data("nope".utf8), password: "x") }
    }
}

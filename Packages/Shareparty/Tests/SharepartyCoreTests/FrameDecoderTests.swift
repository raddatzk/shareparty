import Crypto
import Foundation
import Testing
@testable import SharepartyCore

@Suite struct FrameDecoderTests {
    private func decodeAll(_ sealed: Data, key: SymmetricKey, split: Int) throws -> Data {
        let decoder = ContentCrypto.FrameDecoder(key: key)
        var out = Data()
        var offset = sealed.startIndex
        while offset < sealed.endIndex {
            let end = min(offset + split, sealed.endIndex)
            for chunk in try decoder.feed(Data(sealed[offset..<end])) { out.append(chunk) }
            offset = end
        }
        try decoder.finish()
        return out
    }

    @Test func itReassemblesPlaintextRegardlessOfBufferBoundaries() throws {
        let key = ContentCrypto.randomKey()
        let plaintext = Data((0..<(2 * ContentCrypto.chunkSize + 777)).map { UInt8($0 & 0xff) })
        let sealed = ContentCrypto.seal(plaintext, key: key)
        // Feed in many unaligned buffer sizes; each must reconstruct the same plaintext.
        for split in [1, 5, 13, 500, 64 * 1024, ContentCrypto.chunkSize, sealed.count] {
            #expect(try decodeAll(sealed, key: key, split: split) == plaintext)
        }
    }

    @Test func framedByteCountMatchesTheRealSealedLength() {
        let key = ContentCrypto.randomKey()
        for size in [0, 1, ContentCrypto.chunkSize, ContentCrypto.chunkSize + 1, 5 * ContentCrypto.chunkSize] {
            let sealed = ContentCrypto.seal(Data(count: size), key: key)
            #expect(sealed.count == ContentCrypto.framedByteCount(plaintextByteCount: size))
        }
    }

    @Test func aTruncatedStreamIsRejectedAtFinish() throws {
        let key = ContentCrypto.randomKey()
        let sealed = ContentCrypto.seal(Data(repeating: 7, count: ContentCrypto.chunkSize + 10), key: key)
        let decoder = ContentCrypto.FrameDecoder(key: key)
        // Feed all but the final byte: no last-flagged chunk completes cleanly at the very end.
        _ = try decoder.feed(Data(sealed[sealed.startIndex..<(sealed.endIndex - 1)]))
        #expect(throws: ContentCrypto.Failure.truncated) { try decoder.finish() }
    }

    @Test func bytesAfterTheLastChunkAreRejected() throws {
        let key = ContentCrypto.randomKey()
        var sealed = ContentCrypto.seal(Data("hi".utf8), key: key)
        sealed.append(contentsOf: [0x00]) // trailing junk after the single last chunk
        let decoder = ContentCrypto.FrameDecoder(key: key)
        #expect(throws: ContentCrypto.Failure.self) {
            _ = try decoder.feed(sealed)
            try decoder.finish()
        }
    }

    @Test func aCraftedHugeLengthIsRejectedNotAllocated() {
        let key = ContentCrypto.randomKey()
        var framed = ContentCrypto.magic
        framed.append(Data(repeating: 0, count: ContentCrypto.messageIDByteCount))
        framed.append(0) // flag
        framed.append(ContentCrypto.u32be(0xFFFF_FFFF)) // absurd chunk length
        let decoder = ContentCrypto.FrameDecoder(key: key)
        #expect(throws: ContentCrypto.Failure.malformed) { _ = try decoder.feed(framed) }
    }

    @Test func aWrongDecryptionKeyFails() throws {
        let sealed = ContentCrypto.seal(Data("payload".utf8), key: ContentCrypto.randomKey())
        let decoder = ContentCrypto.FrameDecoder(key: ContentCrypto.randomKey())
        #expect(throws: ContentCrypto.Failure.wrongKeyOrTampered) { _ = try decoder.feed(sealed) }
    }
}

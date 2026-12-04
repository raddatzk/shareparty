import CommonCrypto
import Crypto
import Foundation

/// Optional end-to-end content encryption for the internet path (CONCEPT.md "Content encryption").
///
/// The threat is a TLS-inspecting middlebox (a corporate proxy with its own root CA) that re-signs the
/// connection and reads the plaintext inside TLS. This layer encrypts the *payloads* — file bytes and
/// text — with a key the middlebox never sees, so it reads only ciphertext. It is transport-only: the
/// Mac keeps files on disk in the clear, so the popover, Reveal in Finder and drag-out are unchanged.
///
/// Both ends must agree byte-for-byte, so the wire formats are fixed here and pinned by a conformance
/// vector (`ContentCryptoTests`). The browser mirrors this with `crypto.subtle` (AES-256-GCM, PBKDF2)
/// — no extra dependency, no WASM, so the strict CSP is untouched.
///
/// Primitives: AES-256-GCM for content, PBKDF2-HMAC-SHA256 to stretch the password when wrapping the
/// content key. Argon2id (as used for the login hash) would need WASM in the browser; the wrap only
/// protects a random 256-bit key, so a stretched PBKDF2 is enough.
public enum ContentCrypto {
    /// Content-key length (AES-256).
    public static let keyByteCount = 32
    /// Plaintext bytes per frame chunk. Large files are sealed chunk by chunk so neither end holds the
    /// whole file in memory; 1 MiB keeps the per-chunk tag overhead negligible.
    public static let chunkSize = 1 << 20
    /// GCM authentication tag length.
    static let tagByteCount = 16
    /// Per-message id length; drawn at random per message so one long-lived content key never reuses a
    /// (key, nonce) pair across messages (the nonce is `messageID ‖ chunkIndex`).
    static let messageIDByteCount = 8

    public enum Failure: Error, Equatable, Sendable {
        case malformed
        case wrongKeyOrTampered
        case truncated
    }

    // MARK: - Content frames
    //
    // A sealed stream is:   magic(4) ‖ messageID(8) ‖ chunk*
    // each chunk on the wire:  isLast(1) ‖ u32be(sealedLen) ‖ sealed
    //   sealed = ciphertext ‖ tag   (the 12-byte nonce is NOT on the wire; it is re-derived on open)
    //   nonce  = messageID(8) ‖ u32be(chunkIndex)
    //   AAD    = messageID(8) ‖ u32be(chunkIndex) ‖ isLast(1)
    // Binding the index and the last-chunk flag in the AAD makes reordering, splicing chunks from
    // another message, and dropping the final chunk all fail to open (a dropped tail hits EOF before a
    // chunk marked last → `.truncated`).

    static let magic = Data("SPc1".utf8)

    /// Seals a whole payload (used for text and other small content). Draws a random message id.
    public static func seal(_ plaintext: Data, key: SymmetricKey) -> Data {
        seal(plaintext, key: key, messageID: randomBytes(messageIDByteCount))
    }

    /// A fresh message id for a streamed seal (an encrypted download). Pair it with `streamHeader` and
    /// one `framedChunk` per plaintext chunk, so neither end holds the whole file.
    public static func newMessageID() -> Data { randomBytes(messageIDByteCount) }

    /// The leading bytes of a sealed stream: `magic ‖ messageID`.
    public static func streamHeader(messageID: Data) -> Data { magic + messageID }

    /// One chunk on the wire: `isLast ‖ u32be(sealedLen) ‖ sealed`. `index` must count up from 0 and
    /// the final chunk must set `isLast`; this matches what `FrameDecoder` expects.
    public static func framedChunk(_ plaintext: Data, key: SymmetricKey, messageID: Data,
                                   index: Int, isLast: Bool) -> Data {
        let sealed = sealChunk(plaintext, key: key, messageID: messageID, index: index, isLast: isLast)
        var out = Data([isLast ? 1 : 0])
        out.append(u32be(UInt32(sealed.count)))
        out.append(sealed)
        return out
    }

    static func seal(_ plaintext: Data, key: SymmetricKey, messageID: Data) -> Data {
        var out = magic
        out.append(messageID)
        let chunks = max(1, Int((Double(plaintext.count) / Double(chunkSize)).rounded(.up)))
        for index in 0..<chunks {
            let start = index * chunkSize
            let end = min(start + chunkSize, plaintext.count)
            let isLast = index == chunks - 1
            let sealed = sealChunk(plaintext[plaintext.startIndex + start..<plaintext.startIndex + end],
                                   key: key, messageID: messageID, index: index, isLast: isLast)
            out.append(isLast ? 1 : 0)
            out.append(u32be(UInt32(sealed.count)))
            out.append(sealed)
        }
        return out
    }

    /// Opens a whole sealed payload. Throws `Failure` on a bad key, tampering or truncation.
    public static func open(_ framed: Data, key: SymmetricKey) throws -> Data {
        var reader = Reader(framed)
        guard reader.take(magic.count) == magic, let messageID = reader.take(messageIDByteCount)
        else { throw Failure.malformed }
        var out = Data()
        var index = 0
        while true {
            guard let flag = reader.takeByte(), let lenBytes = reader.take(4) else { throw Failure.truncated }
            let isLast = flag == 1
            let len = Int(readU32be(lenBytes))
            guard let sealed = reader.take(len) else { throw Failure.truncated }
            out.append(try openChunk(sealed, key: key, messageID: messageID, index: index, isLast: isLast))
            if isLast { break }
            index += 1
        }
        guard reader.atEnd else { throw Failure.malformed }
        return out
    }

    /// Seals one chunk. The nonce is derived, not stored, so the wire carries only ciphertext ‖ tag.
    static func sealChunk(_ plaintext: Data, key: SymmetricKey, messageID: Data, index: Int, isLast: Bool) -> Data {
        let nonce = try! AES.GCM.Nonce(data: messageID + u32be(UInt32(index)))
        let box = try! AES.GCM.seal(plaintext, using: key, nonce: nonce,
                                    authenticating: aad(messageID: messageID, index: index, isLast: isLast))
        return box.ciphertext + box.tag
    }

    static func openChunk(_ sealed: Data, key: SymmetricKey, messageID: Data, index: Int, isLast: Bool) throws -> Data {
        guard sealed.count >= tagByteCount else { throw Failure.malformed }
        let split = sealed.index(sealed.endIndex, offsetBy: -tagByteCount)
        let nonce = try AES.GCM.Nonce(data: messageID + u32be(UInt32(index)))
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: sealed[sealed.startIndex..<split],
                                        tag: sealed[split...])
        do {
            return try AES.GCM.open(box, using: key,
                                    authenticating: aad(messageID: messageID, index: index, isLast: isLast))
        } catch { throw Failure.wrongKeyOrTampered }
    }

    private static func aad(messageID: Data, index: Int, isLast: Bool) -> Data {
        messageID + u32be(UInt32(index)) + Data([isLast ? 1 : 0])
    }

    // MARK: - Streaming

    /// Number of frame chunks a plaintext of `byteCount` bytes seals into (always at least one, so an
    /// empty payload is still one authenticated, last-flagged chunk).
    public static func chunkCount(plaintextByteCount byteCount: Int) -> Int {
        max(1, Int((Double(byteCount) / Double(chunkSize)).rounded(.up)))
    }

    /// The exact sealed-stream length for a plaintext of `byteCount` bytes — the `Content-Length` of an
    /// encrypted download. Header (magic ‖ id) + per-chunk overhead (flag ‖ u32 length ‖ tag) + the
    /// plaintext itself.
    public static func framedByteCount(plaintextByteCount byteCount: Int) -> Int {
        let chunks = chunkCount(plaintextByteCount: byteCount)
        return magic.count + messageIDByteCount + chunks * (1 + 4 + tagByteCount) + byteCount
    }

    /// Reassembles a sealed stream that arrives in arbitrary byte buffers (an HTTP upload body) and
    /// emits the plaintext of each chunk as soon as it is complete. Stateful and single-use; not
    /// `Sendable`. Caps each chunk at the frame size, so a crafted length can't force a huge allocation.
    public final class FrameDecoder {
        private let key: SymmetricKey
        private var buffer = Data()
        private var messageID: Data?
        private var index = 0
        private var finished = false

        public init(key: SymmetricKey) { self.key = key }

        private static let maxSealedBytes = chunkSize + tagByteCount

        /// Feeds the next ciphertext bytes; returns the plaintext of every chunk that completed. Throws
        /// `Failure` on a malformed frame, a bad key/tamper, or bytes after the last chunk.
        public func feed(_ bytes: Data) throws -> [Data] {
            guard !finished else { throw Failure.malformed } // bytes after the last chunk
            buffer.append(bytes)
            var out: [Data] = []
            while true {
                if messageID == nil {
                    guard buffer.count >= magic.count + messageIDByteCount else { break }
                    guard buffer.prefix(magic.count) == magic else { throw Failure.malformed }
                    messageID = Data(buffer[(buffer.startIndex + magic.count)
                        ..< (buffer.startIndex + magic.count + messageIDByteCount)])
                    buffer.removeFirst(magic.count + messageIDByteCount)
                    continue
                }
                guard buffer.count >= 1 + 4 else { break }
                let isLast = buffer[buffer.startIndex] == 1
                let len = Int(readU32be(Data(buffer[(buffer.startIndex + 1)..<(buffer.startIndex + 5)])))
                guard len >= tagByteCount, len <= Self.maxSealedBytes else { throw Failure.malformed }
                guard buffer.count >= 5 + len else { break }
                let sealed = Data(buffer[(buffer.startIndex + 5)..<(buffer.startIndex + 5 + len)])
                buffer.removeFirst(5 + len)
                out.append(try openChunk(sealed, key: key, messageID: messageID!, index: index, isLast: isLast))
                if isLast { finished = true; break }
                index += 1
            }
            return out
        }

        /// Asserts the stream ended on a last-flagged chunk with no trailing bytes.
        public func finish() throws {
            guard finished else { throw Failure.truncated }
            guard buffer.isEmpty else { throw Failure.malformed }
        }
    }

    // MARK: - Key envelope
    //
    //   wrap = magic(4) ‖ u32be(rounds) ‖ salt(16) ‖ nonce(12) ‖ ciphertext ‖ tag
    // The browser fetches this after login and unwraps it with the password; the proxy sees only this
    // blob, never the content key.

    static let wrapMagic = Data("SPk1".utf8)
    static let pbkdf2Rounds = 600_000
    static let saltByteCount = 16

    /// Wraps a random content key under the password, for the Mac to store and serve.
    public static func wrap(contentKey: SymmetricKey, password: String) -> Data {
        wrap(contentKey: contentKey, password: password,
             salt: randomBytes(saltByteCount), nonce: randomBytes(12), rounds: pbkdf2Rounds)
    }

    static func wrap(contentKey: SymmetricKey, password: String, salt: Data, nonce: Data, rounds: Int) -> Data {
        let wrapKey = deriveWrapKey(password: password, salt: salt, rounds: rounds)
        let gcmNonce = try! AES.GCM.Nonce(data: nonce)
        let box = try! AES.GCM.seal(contentKey.rawBytes, using: wrapKey, nonce: gcmNonce,
                                    authenticating: wrapMagic)
        var out = wrapMagic
        out.append(u32be(UInt32(rounds)))
        out.append(salt)
        out.append(nonce)
        out.append(box.ciphertext)
        out.append(box.tag)
        return out
    }

    /// Unwraps the content key with the password. Throws on a wrong password or a tampered blob.
    public static func unwrap(_ blob: Data, password: String) throws -> SymmetricKey {
        var reader = Reader(blob)
        guard reader.take(wrapMagic.count) == wrapMagic, let roundsBytes = reader.take(4),
              let salt = reader.take(saltByteCount), let nonce = reader.take(12),
              let rest = reader.rest, rest.count >= tagByteCount
        else { throw Failure.malformed }
        let wrapKey = deriveWrapKey(password: password, salt: salt, rounds: Int(readU32be(roundsBytes)))
        let split = rest.index(rest.endIndex, offsetBy: -tagByteCount)
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce),
                                            ciphertext: rest[rest.startIndex..<split], tag: rest[split...])
            let raw = try AES.GCM.open(box, using: wrapKey, authenticating: wrapMagic)
            guard raw.count == keyByteCount else { throw Failure.malformed }
            return SymmetricKey(data: raw)
        } catch let f as Failure { throw f } catch { throw Failure.wrongKeyOrTampered }
    }

    /// PBKDF2-HMAC-SHA256 over the password's UTF-8 bytes — the same inputs the browser feeds to
    /// `crypto.subtle.deriveBits({name:'PBKDF2', hash:'SHA-256'})`, so the two derive the same key.
    static func deriveWrapKey(password: String, salt: Data, rounds: Int) -> SymmetricKey {
        let passwordBytes = Array(password.utf8)
        var derived = [UInt8](repeating: 0, count: keyByteCount)
        let status: Int32 = passwordBytes.withUnsafeBytes { pw in
            salt.withUnsafeBytes { saltBuffer in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pw.baseAddress?.assumingMemoryBound(to: CChar.self), pw.count,
                    saltBuffer.bindMemory(to: UInt8.self).baseAddress, saltBuffer.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds),
                    &derived, derived.count)
            }
        }
        precondition(status == kCCSuccess, "PBKDF2 failed: \(status)")
        return SymmetricKey(data: Data(derived))
    }

    // MARK: - Helpers

    public static func randomKey() -> SymmetricKey { SymmetricKey(size: .bits256) }

    static func randomBytes(_ count: Int) -> Data {
        var data = Data(count: count)
        data.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        return data
    }

    static func u32be(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    static func readU32be(_ data: Data) -> UInt32 {
        data.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    /// Sequential byte reader over a Data slice.
    struct Reader {
        private let data: Data
        private var offset: Int
        init(_ data: Data) { self.data = data; self.offset = data.startIndex }
        var atEnd: Bool { offset >= data.endIndex }
        var rest: Data? { offset <= data.endIndex ? data[offset..<data.endIndex] : nil }
        mutating func take(_ n: Int) -> Data? {
            guard n >= 0, offset + n <= data.endIndex else { return nil }
            defer { offset += n }
            return data[offset..<offset + n]
        }
        mutating func takeByte() -> UInt8? { take(1)?.first }
    }
}

extension SymmetricKey {
    /// The key's raw bytes as `Data`.
    var rawBytes: Data { withUnsafeBytes { Data($0) } }
}

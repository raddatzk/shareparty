import Crypto
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing
import SharepartyCore
@testable import SharepartyServer

/// The content-encryption wire paths (CONCEPT.md "Content encryption"): with the layer on, payloads
/// travel as ciphertext while files on disk stay in the clear (transport-only).
@Suite struct ServerCryptoTests {
    private let password = "correct horse battery staple"
    private let contentKey = ContentCrypto.randomKey()

    private func makeServer(dir: URL) throws -> SharepartyServer {
        let store = try Store(url: nil, macDeviceName: "Test Mac")
        let credentials = Credentials(store: InMemorySecretStore(), opsLimit: 1, memLimitBytes: 8 * 1024 * 1024)
        try credentials.setPassword(password)
        let web = InMemoryWebProvider(["index.html": WebAsset(data: Array("<title>x</title>".utf8),
                                                              contentType: "text/html")])
        let wrap = ContentCrypto.wrap(contentKey: contentKey, password: password)
        return SharepartyServer(
            store: store, web: web, credentials: credentials,
            configuration: .init(port: 0, uploads: Uploads(directory: dir),
                                  encryption: ContentEncryption(key: contentKey, wrappedKey: wrap)))
    }

    private var json: HTTPFields { [.contentType: "application/json", .origin: "https://localhost"] }

    private func login(_ client: some TestClientProtocol) async throws -> String {
        var cookie = ""
        try await client.execute(uri: "/api/login", method: .post, headers: json,
                                 body: ByteBuffer(string: #"{"password":"\#(password)","deviceName":"HP"}"#)) {
            #expect($0.status == .ok)
            cookie = String((($0.headers[values: .setCookie].first) ?? "").prefix { $0 != ";" })
        }
        return cookie
    }

    private struct Entry: Decodable { let id: String; let text: String?; let size: Int64? }

    @Test func meAndContentKeyExposeTheWrappedKey() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sp-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = Application(router: try makeServer(dir: dir).router())
        try await app.test(.router) { client in
            try await client.execute(uri: "/api/me", method: .get) {
                #expect(String(buffer: $0.body).contains("\"encryption\":true"))
            }
            let cookie = try await login(client)
            try await client.execute(uri: "/api/content-key", method: .get, headers: [.cookie: cookie]) { response in
                #expect(response.status == .ok)
                // The served blob unwraps to the content key with the password — what the browser does.
                // Compared functionally (rawBytes is Core-internal): the unwrapped key opens what the
                // content key sealed.
                let unwrapped = try ContentCrypto.unwrap(Data(response.body.readableBytesView), password: password)
                let probe = ContentCrypto.seal(Data("probe".utf8), key: contentKey)
                #expect(String(decoding: try ContentCrypto.open(probe, key: unwrapped), as: UTF8.self) == "probe")
            }
        }
    }

    @Test func sharedTextIsPostedAndReturnedAsCiphertextButStoredInTheClear() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sp-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = try makeServer(dir: dir)
        let app = Application(router: server.router())
        try await app.test(.router) { client in
            let cookie = try await login(client)
            var headers = json; headers[.cookie] = cookie
            let secret = "Grüße — top secret 🎉"
            let sealed = ContentCrypto.seal(Data(secret.utf8), key: contentKey).base64EncodedString()

            var created: Entry?
            try await client.execute(uri: "/api/shares/text", method: .post, headers: headers,
                                     body: ByteBuffer(string: #"{"text":"\#(sealed)"}"#)) { response in
                #expect(response.status == .created)
                created = try JSONDecoder().decode(Entry.self, from: Data(response.body.readableBytesView))
            }
            // The returned text is ciphertext that opens to the original.
            let returned = try #require(created?.text)
            let blob = try #require(Data(base64Encoded: returned))
            #expect(String(decoding: try ContentCrypto.open(blob, key: contentKey), as: UTF8.self) == secret)
            // But the Mac stored it in the clear.
            let stored = try await server.store.share(UUID(uuidString: created!.id)!)
            #expect(stored?.text == secret)
        }
    }

    @Test func aTextPayloadThatIsNotValidCiphertextIs400() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sp-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = Application(router: try makeServer(dir: dir).router())
        try await app.test(.router) { client in
            let cookie = try await login(client)
            var headers = json; headers[.cookie] = cookie
            try await client.execute(uri: "/api/shares/text", method: .post, headers: headers,
                                     body: ByteBuffer(string: #"{"text":"not-ciphertext"}"#)) {
                #expect($0.status == .badRequest)
            }
        }
    }

    @Test func anUploadIsDecryptedToDiskAndDownloadsBackAsCiphertext() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sp-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = try makeServer(dir: dir)
        let app = Application(router: server.router())
        try await app.test(.router) { client in
            let cookie = try await login(client)
            // A payload spanning several frame chunks.
            let fileBytes = Data((0..<(2 * ContentCrypto.chunkSize + 1234)).map { UInt8($0 & 0xff) })
            let sealed = ContentCrypto.seal(fileBytes, key: contentKey)

            var up = json; up[.cookie] = cookie
            up[.contentType] = "application/octet-stream"
            up[.init("X-Filename")!] = "report.bin"
            var id = ""
            try await client.execute(uri: "/api/shares/upload", method: .post, headers: up,
                                     body: ByteBuffer(bytes: sealed)) { response in
                #expect(response.status == .created)
                id = try JSONDecoder().decode(Entry.self, from: Data(response.body.readableBytesView)).id
            }
            // On disk the Mac holds the plaintext (transport-only).
            let share = try await server.store.share(UUID(uuidString: id)!)
            let path = try #require(share?.storedPath)
            #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == fileBytes)
            #expect(share?.size == Int64(fileBytes.count))

            // Download returns a sealed stream that decodes back to the original.
            try await client.execute(uri: "/api/shares/\(id)/download", method: .get,
                                     headers: [.cookie: cookie]) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.init("X-Encrypted")!] == "1")
                let body = Data(response.body.readableBytesView)
                #expect(body.count == ContentCrypto.framedByteCount(plaintextByteCount: fileBytes.count))
                let decoder = ContentCrypto.FrameDecoder(key: contentKey)
                var plain = Data()
                for chunk in try decoder.feed(body) { plain.append(chunk) }
                try decoder.finish()
                #expect(plain == fileBytes)
            }
        }
    }

    @Test func aTamperedUploadIsRejected() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sp-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = Application(router: try makeServer(dir: dir).router())
        try await app.test(.router) { client in
            let cookie = try await login(client)
            var sealed = ContentCrypto.seal(Data(repeating: 0x5A, count: 2048), key: contentKey)
            sealed[sealed.index(sealed.startIndex, offsetBy: 30)] ^= 0x01 // flip a ciphertext byte
            var up = json; up[.cookie] = cookie
            up[.contentType] = "application/octet-stream"
            up[.init("X-Filename")!] = "x.bin"
            try await client.execute(uri: "/api/shares/upload", method: .post, headers: up,
                                     body: ByteBuffer(bytes: sealed)) {
                #expect($0.status == .badRequest)
            }
        }
    }
}

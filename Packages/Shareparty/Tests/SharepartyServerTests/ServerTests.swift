import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing
import SharepartyCore
@testable import SharepartyServer

@Suite struct ServerTests {
    /// A server backed by an in-memory store, with light Argon2id parameters so tests are fast.
    private func setup(password: String? = nil, uploadsDir: URL? = nil, maxUploadBytes: Int = 10 * 1024 * 1024) throws -> SharepartyServer {
        let store = try Store(url: nil, macDeviceName: "Test Mac")
        let credentials = Credentials(store: InMemorySecretStore(), opsLimit: 1, memLimitBytes: 8 * 1024 * 1024)
        if let password { try credentials.setPassword(password) }
        let web = InMemoryWebProvider([
            "index.html": WebAsset(data: Array("<!doctype html><title>shareparty</title>".utf8),
                                   contentType: "text/html"),
            "app.js": WebAsset(data: Array("'use strict';".utf8), contentType: "text/javascript"),
            "style.css": WebAsset(data: Array(":root{}".utf8), contentType: "text/css"),
        ])
        let uploads = Uploads(directory: uploadsDir ?? Self.uniqueUploadsDir(), maxBytes: maxUploadBytes)
        return SharepartyServer(store: store, web: web, credentials: credentials,
                                configuration: .init(port: 0, uploads: uploads))
    }

    static func uniqueUploadsDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("sp-test-\(UUID().uuidString)", isDirectory: true)
    }

    /// Same-origin headers so the CSRF middleware lets a state-changing request through.
    private var sameOrigin: HTTPFields {
        [.contentType: "application/json", .origin: "https://localhost"]
    }

    private struct CreatedShare: Decodable { let id: String }

    /// Shares a text as the logged-in device and returns the new share's id.
    private func shareText(_ client: some TestClientProtocol, cookie: String, text: String) async throws -> String {
        var headers = sameOrigin
        headers[.cookie] = cookie
        var id = ""
        try await client.execute(
            uri: "/api/shares/text", method: .post, headers: headers,
            body: ByteBuffer(string: #"{"text":"\#(text)"}"#)
        ) { response in
            #expect(response.status == .created)
            id = try JSONDecoder().decode(CreatedShare.self, from: Data(response.body.readableBytesView)).id
        }
        return id
    }

    private func login(_ client: some TestClientProtocol, password: String, device: String = "HP") async throws -> String {
        var cookie = ""
        try await client.execute(
            uri: "/api/login", method: .post, headers: sameOrigin,
            body: ByteBuffer(string: #"{"password":"\#(password)","deviceName":"\#(device)"}"#)
        ) { response in
            #expect(response.status == .ok)
            let setCookie = response.headers[values: .setCookie].first ?? ""
            cookie = String(setCookie.prefix { $0 != ";" })
        }
        return cookie
    }

    // MARK: - Public

    @Test func healthzIsPublic() async throws {
        let app = Application(router: try setup().router())
        try await app.test(.router) { client in
            try await client.execute(uri: "/healthz", method: .get) { response in
                #expect(response.status == .ok)
                #expect(String(buffer: response.body) == "ok")
            }
        }
    }

    @Test func theIndexPageIsServedWithSecurityHeaders() async throws {
        let app = Application(router: try setup().router())
        try await app.test(.router) { client in
            try await client.execute(uri: "/", method: .get) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentSecurityPolicy]?.contains("default-src 'self'") == true)
                #expect(response.headers[.init("X-Content-Type-Options")!] == "nosniff")
            }
        }
    }

    @Test func staticAssetsAreNotCached() async throws {
        // The assets are embedded and change with an app update; a stale cached app.js must not linger.
        let app = Application(router: try setup().router())
        try await app.test(.router) { client in
            for path in ["/", "/app.js", "/style.css"] {
                try await client.execute(uri: path, method: .get) { response in
                    #expect(response.status == .ok)
                    #expect(response.headers[.cacheControl] == "no-store")
                }
            }
        }
    }

    @Test func meReportsSetupNeededWhenNoPassword() async throws {
        let app = Application(router: try setup().router())
        try await app.test(.router) { client in
            try await client.execute(uri: "/api/me", method: .get) { response in
                #expect(response.status == .ok)
                let body = String(buffer: response.body)
                #expect(body.contains("\"needsSetup\":true"))
                #expect(body.contains("\"authenticated\":false"))
            }
        }
    }

    // MARK: - Gating

    @Test func sharesRequireAuth() async throws {
        let app = Application(router: try setup(password: "pw").router())
        try await app.test(.router) { client in
            try await client.execute(uri: "/api/shares", method: .get) { response in
                #expect(response.status == .unauthorized)
            }
        }
    }

    @Test func stateChangingRequestWithoutOriginIsRejected() async throws {
        let app = Application(router: try setup(password: "pw").router())
        try await app.test(.router) { client in
            try await client.execute(
                uri: "/api/login", method: .post,
                headers: [.contentType: "application/json"],
                body: ByteBuffer(string: #"{"password":"pw","deviceName":"HP"}"#)
            ) { response in
                #expect(response.status == .forbidden)
            }
        }
    }

    // MARK: - Login flow

    @Test func loginThenShareAndList() async throws {
        let app = Application(router: try setup(password: "hunter2").router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "hunter2")
            #expect(cookie.hasPrefix("__Host-sp_session="))

            var authed = sameOrigin
            authed[.cookie] = cookie
            try await client.execute(
                uri: "/api/shares/text", method: .post, headers: authed,
                body: ByteBuffer(string: #"{"text":"from the authed browser"}"#)
            ) { response in
                #expect(response.status == .created)
            }
            try await client.execute(uri: "/api/shares", method: .get, headers: [.cookie: cookie]) { response in
                #expect(response.status == .ok)
                #expect(String(buffer: response.body).contains("from the authed browser"))
            }
        }
    }

    @Test func deleteRemovesTheShareFromTheLog() async throws {
        let app = Application(router: try setup(password: "pw").router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            let id = try await shareText(client, cookie: cookie, text: "to be deleted")
            var headers = sameOrigin
            headers[.cookie] = cookie
            try await client.execute(uri: "/api/shares/\(id)", method: .delete, headers: headers) { response in
                #expect(response.status == .noContent)
            }
            try await client.execute(uri: "/api/shares", method: .get, headers: [.cookie: cookie]) { response in
                #expect(String(buffer: response.body).contains("to be deleted") == false)
            }
            // Deleting it again: it's gone.
            try await client.execute(uri: "/api/shares/\(id)", method: .delete, headers: headers) { response in
                #expect(response.status == .notFound)
            }
        }
    }

    @Test func deleteNeedsASessionAndASameOriginRequest() async throws {
        let app = Application(router: try setup(password: "pw").router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            let id = try await shareText(client, cookie: cookie, text: "keep me")
            try await client.execute(uri: "/api/shares/\(id)", method: .delete, headers: sameOrigin) { response in
                #expect(response.status == .unauthorized)
            }
            try await client.execute(uri: "/api/shares/\(id)", method: .delete,
                                     headers: [.cookie: cookie, .origin: "https://evil.example"]) { response in
                #expect(response.status == .forbidden)
            }
            try await client.execute(uri: "/api/shares", method: .get, headers: [.cookie: cookie]) { response in
                #expect(String(buffer: response.body).contains("keep me"))
            }
        }
    }

    @Test func copyIsRecordedAsAnEvent() async throws {
        let app = Application(router: try setup(password: "pw").router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            let id = try await shareText(client, cookie: cookie, text: "copy me")
            var headers = sameOrigin
            headers[.cookie] = cookie
            try await client.execute(uri: "/api/shares/\(id)/copied", method: .post, headers: headers) { response in
                #expect(response.status == .noContent)
            }
            try await client.execute(uri: "/api/shares", method: .get, headers: [.cookie: cookie]) { response in
                #expect(String(buffer: response.body).contains("\"copied\""))
            }
        }
    }

    @Test func datesAreEncodedAsISO8601() async throws {
        let app = Application(router: try setup(password: "pw").router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            _ = try await shareText(client, cookie: cookie, text: "when?")
            try await client.execute(uri: "/api/shares", method: .get, headers: [.cookie: cookie]) { response in
                // ISO8601 timestamps start with the year and a "T", e.g. 2026-12-04T12:00:00Z.
                #expect(String(buffer: response.body).contains("T"))
                #expect(String(buffer: response.body).range(of: #""createdAt":"20"#) != nil)
            }
        }
    }

    // MARK: - Uploads

    private func upload(_ client: some TestClientProtocol, cookie: String, filename: String,
                        bytes: String) async throws -> (status: HTTPResponse.Status, id: String) {
        var headers = sameOrigin
        headers[.cookie] = cookie
        headers[.contentType] = "text/plain"
        headers[HTTPField.Name("X-Filename")!] = filename
        var result = (status: HTTPResponse.Status.ok, id: "")
        try await client.execute(uri: "/api/shares/upload", method: .post, headers: headers,
                                 body: ByteBuffer(string: bytes)) { response in
            result.status = response.status
            if response.status == .created {
                result.id = try JSONDecoder().decode(CreatedShare.self, from: Data(response.body.readableBytesView)).id
            }
        }
        return result
    }

    @Test func uploadStoresAFileAndLogsIt() async throws {
        let dir = Self.uniqueUploadsDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = Application(router: try setup(password: "pw", uploadsDir: dir).router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            let result = try await upload(client, cookie: cookie, filename: "notes.txt", bytes: "hello world")
            #expect(result.status == .created)

            try await client.execute(uri: "/api/shares", method: .get, headers: [.cookie: cookie]) { response in
                let body = String(buffer: response.body)
                #expect(body.contains("notes.txt"))
                #expect(body.contains("\"upload\""))
            }
            let stored = dir.appendingPathComponent(result.id).appendingPathComponent("notes.txt")
            #expect(try String(contentsOf: stored, encoding: .utf8) == "hello world")
        }
    }

    @Test func deletingAnUploadRemovesTheFile() async throws {
        let dir = Self.uniqueUploadsDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = Application(router: try setup(password: "pw", uploadsDir: dir).router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            let result = try await upload(client, cookie: cookie, filename: "secret.bin", bytes: "payload")
            let folder = dir.appendingPathComponent(result.id)
            #expect(FileManager.default.fileExists(atPath: folder.path))

            var headers = sameOrigin
            headers[.cookie] = cookie
            try await client.execute(uri: "/api/shares/\(result.id)", method: .delete, headers: headers) { response in
                #expect(response.status == .noContent)
            }
            #expect(FileManager.default.fileExists(atPath: folder.path) == false)
        }
    }

    @Test func uploadOverTheLimitIsRejected() async throws {
        let dir = Self.uniqueUploadsDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = Application(router: try setup(password: "pw", uploadsDir: dir, maxUploadBytes: 4).router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            let result = try await upload(client, cookie: cookie, filename: "big.txt", bytes: "too many bytes")
            #expect(result.status == .contentTooLarge)
            // The partial file was cleaned up.
            #expect((try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.isEmpty ?? true)
        }
    }

    @Test func downloadReturnsTheFileAsAnAttachmentAndLogsIt() async throws {
        let dir = Self.uniqueUploadsDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = Application(router: try setup(password: "pw", uploadsDir: dir).router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            let result = try await upload(client, cookie: cookie, filename: "notes.txt", bytes: "hello world")

            try await client.execute(uri: "/api/shares/\(result.id)/download", method: .get,
                                     headers: [.cookie: cookie]) { response in
                #expect(response.status == .ok)
                #expect(String(buffer: response.body) == "hello world")
                let disposition = response.headers[.contentDisposition] ?? ""
                #expect(disposition.contains("attachment"))
                #expect(disposition.contains("notes.txt"))
            }
            try await client.execute(uri: "/api/shares", method: .get, headers: [.cookie: cookie]) { response in
                #expect(String(buffer: response.body).contains("\"downloaded\""))
            }
        }
    }

    @Test func downloadServesAFileSharedByReferenceAndWithdrawIsGone() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("sp-ref-\(UUID().uuidString).bin")
        try "reference payload".data(using: .utf8)!.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let server = try setup(password: "pw")
        let bookmark = try file.bookmarkData(options: [])
        let share = try await server.store.shareFile(bookmark: bookmark, title: "ref.bin",
                                                     size: 17, contentType: "application/octet-stream")
        let app = Application(router: try server.router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")

            // The reference is downloadable: no copy was made, the bytes come from the original.
            try await client.execute(uri: "/api/shares/\(share.id)/download", method: .get,
                                     headers: [.cookie: cookie]) { response in
                #expect(response.status == .ok)
                #expect(String(buffer: response.body) == "reference payload")
                #expect((response.headers[.contentDisposition] ?? "").contains("ref.bin"))
                #expect(response.headers[.acceptRanges] == "bytes")
            }

            // Deleting a reference drops the share but must never delete the original file.
            var headers = sameOrigin
            headers[.cookie] = cookie
            try await client.execute(uri: "/api/shares/\(share.id)", method: .delete, headers: headers) { response in
                #expect(response.status == .noContent)
            }
            #expect(FileManager.default.fileExists(atPath: file.path))
            try await client.execute(uri: "/api/shares/\(share.id)/download", method: .get,
                                     headers: [.cookie: cookie]) { response in
                #expect(response.status == .notFound)
            }
        }
    }

    @Test func downloadingADeletedUploadIsNotFound() async throws {
        let dir = Self.uniqueUploadsDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = Application(router: try setup(password: "pw", uploadsDir: dir).router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            let result = try await upload(client, cookie: cookie, filename: "gone.txt", bytes: "bye")
            var headers = sameOrigin
            headers[.cookie] = cookie
            try await client.execute(uri: "/api/shares/\(result.id)", method: .delete, headers: headers) { response in
                #expect(response.status == .noContent)
            }
            try await client.execute(uri: "/api/shares/\(result.id)/download", method: .get,
                                     headers: [.cookie: cookie]) { response in
                #expect(response.status == .notFound)
            }
        }
    }

    @Test func downloadAdvertisesRangesAndServesAByteRange() async throws {
        let dir = Self.uniqueUploadsDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = Application(router: try setup(password: "pw", uploadsDir: dir).router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            let result = try await upload(client, cookie: cookie, filename: "data.bin", bytes: "0123456789")

            // Full download advertises range support.
            try await client.execute(uri: "/api/shares/\(result.id)/download", method: .get,
                                     headers: [.cookie: cookie]) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.acceptRanges] == "bytes")
            }
            // A middle range returns 206 with the right slice and Content-Range.
            try await client.execute(uri: "/api/shares/\(result.id)/download", method: .get,
                                     headers: [.cookie: cookie, .range: "bytes=2-5"]) { response in
                #expect(response.status == .partialContent)
                #expect(response.headers[.contentRange] == "bytes 2-5/10")
                #expect(response.headers[.contentLength] == "4")
                #expect(String(buffer: response.body) == "2345")
            }
            // A suffix range returns the last bytes.
            try await client.execute(uri: "/api/shares/\(result.id)/download", method: .get,
                                     headers: [.cookie: cookie, .range: "bytes=-3"]) { response in
                #expect(response.status == .partialContent)
                #expect(response.headers[.contentRange] == "bytes 7-9/10")
                #expect(String(buffer: response.body) == "789")
            }
            // An open-ended range runs to the end.
            try await client.execute(uri: "/api/shares/\(result.id)/download", method: .get,
                                     headers: [.cookie: cookie, .range: "bytes=7-"]) { response in
                #expect(response.status == .partialContent)
                #expect(String(buffer: response.body) == "789")
            }
        }
    }

    @Test func unsatisfiableRangeIs416() async throws {
        let dir = Self.uniqueUploadsDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = Application(router: try setup(password: "pw", uploadsDir: dir).router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            let result = try await upload(client, cookie: cookie, filename: "data.bin", bytes: "0123456789")
            try await client.execute(uri: "/api/shares/\(result.id)/download", method: .get,
                                     headers: [.cookie: cookie, .range: "bytes=100-200"]) { response in
                #expect(response.status == .rangeNotSatisfiable)
                #expect(response.headers[.contentRange] == "bytes */10")
            }
        }
    }

    @Test func ifRangeMismatchServesTheWholeFile() async throws {
        let dir = Self.uniqueUploadsDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = Application(router: try setup(password: "pw", uploadsDir: dir).router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            let result = try await upload(client, cookie: cookie, filename: "data.bin", bytes: "0123456789")
            try await client.execute(uri: "/api/shares/\(result.id)/download", method: .get,
                                     headers: [.cookie: cookie, .range: "bytes=2-5", .ifRange: "\"stale\""]) { response in
                #expect(response.status == .ok)
                #expect(String(buffer: response.body) == "0123456789")
            }
        }
    }

    @Test func conditionalGetWithMatchingETagIs304() async throws {
        let dir = Self.uniqueUploadsDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = Application(router: try setup(password: "pw", uploadsDir: dir).router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            let result = try await upload(client, cookie: cookie, filename: "data.bin", bytes: "0123456789")
            var etag = ""
            try await client.execute(uri: "/api/shares/\(result.id)/download", method: .get,
                                     headers: [.cookie: cookie]) { response in
                etag = response.headers[.eTag] ?? ""
                #expect(!etag.isEmpty)
            }
            try await client.execute(uri: "/api/shares/\(result.id)/download", method: .get,
                                     headers: [.cookie: cookie, .ifNoneMatch: etag]) { response in
                #expect(response.status == .notModified)
            }
        }
    }

    @Test func downloadingATextShareIs404() async throws {
        let app = Application(router: try setup(password: "pw").router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            let id = try await shareText(client, cookie: cookie, text: "just text")
            try await client.execute(uri: "/api/shares/\(id)/download", method: .get,
                                     headers: [.cookie: cookie]) { response in
                #expect(response.status == .notFound)
            }
        }
    }

    @Test func wrongPasswordIsRejectedThenRateLimited() async throws {
        let app = Application(router: try setup(password: "correct").router())
        try await app.test(.router) { client in
            try await client.execute(
                uri: "/api/login", method: .post, headers: sameOrigin,
                body: ByteBuffer(string: #"{"password":"nope","deviceName":"HP"}"#)
            ) { response in
                #expect(response.status == .unauthorized)
            }
            // The first failure arms the per-IP lockout, so the immediate retry is throttled.
            try await client.execute(
                uri: "/api/login", method: .post, headers: sameOrigin,
                body: ByteBuffer(string: #"{"password":"correct","deviceName":"HP"}"#)
            ) { response in
                #expect(response.status == .tooManyRequests)
            }
        }
    }

    @Test func logoutInvalidatesTheSession() async throws {
        let app = Application(router: try setup(password: "pw").router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            var headers = sameOrigin
            headers[.cookie] = cookie
            try await client.execute(uri: "/api/logout", method: .post, headers: headers) { response in
                #expect(response.status == .ok)
            }
            try await client.execute(uri: "/api/shares", method: .get, headers: [.cookie: cookie]) { response in
                #expect(response.status == .unauthorized)
            }
        }
    }
}

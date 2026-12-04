import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
import SharepartyCore
@testable import SharepartyServer

@Suite struct ServerTests {
    /// A server backed by an in-memory store, with light Argon2id parameters so tests are fast.
    private func setup(password: String? = nil) throws -> SharepartyServer {
        let store = try Store(url: nil, macDeviceName: "Test Mac")
        let credentials = Credentials(store: InMemorySecretStore(), opsLimit: 1, memLimitBytes: 8 * 1024 * 1024)
        if let password { try credentials.setPassword(password) }
        let web = InMemoryWebProvider([
            "index.html": WebAsset(data: Array("<!doctype html><title>shareparty</title>".utf8),
                                   contentType: "text/html"),
        ])
        return SharepartyServer(store: store, web: web, credentials: credentials, configuration: .init(port: 0))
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

    @Test func withdrawMarksTheShareRevoked() async throws {
        let app = Application(router: try setup(password: "pw").router())
        try await app.test(.router) { client in
            let cookie = try await login(client, password: "pw")
            let id = try await shareText(client, cookie: cookie, text: "to be withdrawn")
            var headers = sameOrigin
            headers[.cookie] = cookie
            try await client.execute(uri: "/api/shares/\(id)/withdraw", method: .post, headers: headers) { response in
                #expect(response.status == .ok)
                let body = String(buffer: response.body)
                #expect(body.contains("\"revokedAt\""))
                #expect(body.contains("\"revoked\""))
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

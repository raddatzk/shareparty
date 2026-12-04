import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
import SharepartyCore
@testable import SharepartyServer

@Suite struct ServerTests {
    private func makeServer() async throws -> SharepartyServer {
        let store = try Store(url: nil, macDeviceName: "Test Mac")
        let web = InMemoryWebProvider([
            "index.html": WebAsset(data: Array("<!doctype html><title>shareparty</title>".utf8), contentType: "text/html"),
        ])
        return SharepartyServer(store: store, web: web, configuration: .init(port: 0))
    }

    @Test func healthzReturnsOk() async throws {
        let app = Application(router: try await makeServer().router())
        try await app.test(.router) { client in
            try await client.execute(uri: "/healthz", method: .get) { response in
                #expect(response.status == .ok)
                #expect(String(buffer: response.body) == "ok")
            }
        }
    }

    @Test func theIndexPageIsServedWithSecurityHeaders() async throws {
        let app = Application(router: try await makeServer().router())
        try await app.test(.router) { client in
            try await client.execute(uri: "/", method: .get) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentSecurityPolicy]?.contains("default-src 'self'") == true)
                #expect(response.headers[.init("X-Content-Type-Options")!] == "nosniff")
            }
        }
    }

    @Test func sharingTextThenListingReturnsIt() async throws {
        let app = Application(router: try await makeServer().router())
        try await app.test(.router) { client in
            try await client.execute(
                uri: "/api/shares/text", method: .post,
                headers: [.contentType: "application/json"],
                body: ByteBuffer(string: #"{"text":"from the test"}"#)
            ) { response in
                #expect(response.status == .created)
            }
            try await client.execute(uri: "/api/shares", method: .get) { response in
                #expect(response.status == .ok)
                #expect(String(buffer: response.body).contains("from the test"))
            }
        }
    }

    @Test func emptyTextIsRejected() async throws {
        let app = Application(router: try await makeServer().router())
        try await app.test(.router) { client in
            try await client.execute(
                uri: "/api/shares/text", method: .post,
                headers: [.contentType: "application/json"],
                body: ByteBuffer(string: #"{"text":"   "}"#)
            ) { response in
                #expect(response.status == .badRequest)
            }
        }
    }
}

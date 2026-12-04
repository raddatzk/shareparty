import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing
import SharepartyCore
@testable import SharepartyServer

@Suite struct ForwardedClientTests {
    @Test func forwardedForIsTrustedOnlyFromTheLocalProxy() {
        // From loopback (the local Tailscale proxy) the forwarded client address is used.
        #expect(ServerContext.clientIP(remote: "127.0.0.1", forwardedFor: "203.0.113.7") == "203.0.113.7")
        #expect(ServerContext.clientIP(remote: "::1", forwardedFor: "203.0.113.7") == "203.0.113.7")
        #expect(ServerContext.clientIP(remote: "::ffff:127.0.0.1", forwardedFor: "203.0.113.7") == "203.0.113.7")
        // From any other peer the header is client-controlled and ignored.
        #expect(ServerContext.clientIP(remote: "192.168.1.20", forwardedFor: "203.0.113.7") == "192.168.1.20")
        #expect(ServerContext.clientIP(remote: nil, forwardedFor: "203.0.113.7") == "?")
    }

    @Test func theLastForwardedEntryWins() {
        // A proxy appends the address it saw; earlier entries may be forged by the client.
        #expect(ServerContext.clientIP(remote: "127.0.0.1", forwardedFor: "6.6.6.6, 203.0.113.7") == "203.0.113.7")
        #expect(ServerContext.clientIP(remote: "127.0.0.1", forwardedFor: "  ") == "127.0.0.1")
        #expect(ServerContext.clientIP(remote: "127.0.0.1", forwardedFor: nil) == "127.0.0.1")
    }

    @Test func aSpoofedForwardedForDoesNotEscapeTheRateLimit() async throws {
        // In router tests the peer is not loopback, so a client-sent X-Forwarded-For must not give it a
        // fresh rate-limit bucket.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sp-fwd-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try Store(url: nil, macDeviceName: "Test Mac")
        let credentials = Credentials(store: InMemorySecretStore(), opsLimit: 1, memLimitBytes: 8 * 1024 * 1024)
        try credentials.setPassword("correct horse")
        let server = SharepartyServer(
            store: store, web: InMemoryWebProvider([:]), credentials: credentials,
            configuration: .init(port: 0, uploads: Uploads(directory: dir)))
        let app = Application(router: server.router())

        try await app.test(.router) { client in
            var headers: HTTPFields = [.origin: "https://localhost", .contentType: "application/json"]
            headers[.xForwardedFor] = "198.51.100.1"
            try await client.execute(
                uri: "/api/login", method: .post, headers: headers,
                body: ByteBuffer(string: #"{"password":"nope","deviceName":"x"}"#)
            ) { #expect($0.status == .unauthorized) }

            headers[.xForwardedFor] = "198.51.100.2" // pretend to be someone else
            try await client.execute(
                uri: "/api/login", method: .post, headers: headers,
                body: ByteBuffer(string: #"{"password":"correct horse","deviceName":"x"}"#)
            ) { #expect($0.status == .tooManyRequests) }
        }
    }

    @Test func theLockoutGrowsPastThirtySecondsButIsCappedAtFiveMinutes() async {
        let limiter = LoginRateLimiter()
        for _ in 0..<12 { await limiter.recordFailure("203.0.113.7") }
        let wait = await limiter.retryAfter("203.0.113.7") ?? 0
        #expect(wait > 30)
        #expect(wait <= 300)
        // Another client is unaffected.
        #expect(await limiter.retryAfter("203.0.113.8") == nil)
    }
}

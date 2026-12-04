import Foundation
import Testing
@testable import SharepartyCore

@Suite struct CredentialsTests {
    @Test func noPasswordUntilSet() throws {
        let creds = Credentials(store: InMemorySecretStore())
        #expect(try creds.hasPassword() == false)
        #expect(try creds.verify("anything") == false)
    }

    @Test func setThenVerify() throws {
        // Light Argon2id parameters so the test is fast; production uses the OWASP defaults.
        let creds = Credentials(store: InMemorySecretStore(), opsLimit: 1, memLimitBytes: 8 * 1024 * 1024)
        try creds.setPassword("correct horse battery staple")
        #expect(try creds.hasPassword() == true)
        #expect(try creds.verify("correct horse battery staple") == true)
        #expect(try creds.verify("wrong") == false)
    }

    @Test func storedValueIsAHashNotThePassword() throws {
        let store = InMemorySecretStore()
        let creds = Credentials(store: store, opsLimit: 1, memLimitBytes: 8 * 1024 * 1024)
        try creds.setPassword("s3cret-password")
        let stored = String(data: try #require(try store.data(for: "password-hash")), encoding: .utf8)
        #expect(stored?.hasPrefix("$argon2id$") == true)
        #expect(stored?.contains("s3cret-password") == false)
    }

    @Test func clearRemovesThePassword() throws {
        let creds = Credentials(store: InMemorySecretStore(), opsLimit: 1, memLimitBytes: 8 * 1024 * 1024)
        try creds.setPassword("pw")
        try creds.clear()
        #expect(try creds.hasPassword() == false)
    }
}

@Suite struct SessionTests {
    @Test func validTokenResolvesToADevice() async throws {
        let store = try Store(url: nil, macDeviceName: "Mac")
        let session = try await store.createSession(deviceName: "HP laptop")
        #expect(try await store.validateSession(session.value) == session.deviceId)
    }

    @Test func unknownTokenIsRejected() async throws {
        let store = try Store(url: nil, macDeviceName: "Mac")
        #expect(try await store.validateSession("not-a-real-token") == nil)
    }

    @Test func expiredTokenIsRejectedAndRemoved() async throws {
        let store = try Store(url: nil, macDeviceName: "Mac")
        let session = try await store.createSession(deviceName: "HP laptop", ttl: -1)
        #expect(try await store.validateSession(session.value) == nil)
        #expect(try await store.sessionCount() == 0)
    }

    @Test func signOutEverywhereEndsAllSessions() async throws {
        let store = try Store(url: nil, macDeviceName: "Mac")
        _ = try await store.createSession(deviceName: "A")
        _ = try await store.createSession(deviceName: "B")
        #expect(try await store.sessionCount() == 2)
        try await store.deleteAllSessions()
        #expect(try await store.sessionCount() == 0)
    }

    @Test func theSameBrowserNameReusesItsDevice() async throws {
        let store = try Store(url: nil, macDeviceName: "Mac")
        let first = try await store.createSession(deviceName: "HP laptop")
        let second = try await store.createSession(deviceName: "HP laptop")
        #expect(first.deviceId == second.deviceId)
        #expect(first.value != second.value)
    }
}

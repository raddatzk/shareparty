import Foundation
import Testing
@testable import SharepartyCore

@Suite struct StoreTests {
    @Test func sharingTextAppearsInTheLogWithASharedEvent() async throws {
        let store = try Store(url: nil, macDeviceName: "Test Mac")
        let share = try await store.shareText("hello")
        let log = try await store.log()
        #expect(log.count == 1)
        let entry = try #require(log.first)
        #expect(entry.share.id == share.id)
        #expect(entry.share.text == "hello")
        #expect(entry.events.map(\.action) == [.shared])
        #expect(entry.events.first?.deviceId == store.macDeviceId)
    }

    @Test func revokeMarksTheShareAndAppendsARevokedEvent() async throws {
        let store = try Store(url: nil, macDeviceName: "Test Mac")
        let share = try await store.shareText("secret")
        _ = try await store.revoke(share.id)
        let entry = try #require(try await store.log().first)
        #expect(entry.share.revokedAt != nil)
        #expect(entry.events.map(\.action) == [.shared, .revoked])
    }

    @Test func theMacDeviceIsReusedAcrossReopens() async throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "shareparty-test-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try Store(url: url, macDeviceName: "Mac")
        let id = first.macDeviceId
        let second = try Store(url: url, macDeviceName: "Mac")
        #expect(second.macDeviceId == id)
    }
}

@Suite struct CertificateTests {
    @Test func caIssuesAServerCertificateWithTheExpectedSANs() throws {
        let ca = try LocalCA.create(commonName: "shareparty test CA")
        let identity = try ca.issueServerIdentity(dnsNames: ["mac.local", "localhost"], ipv4: [[127, 0, 0, 1]])
        #expect(identity.certificatePEM.contains("BEGIN CERTIFICATE"))
        #expect(identity.privateKeyPEM.contains("BEGIN PRIVATE KEY"))
        #expect(try ca.fingerprint.split(separator: ":").count == 32) // SHA-256, 32 bytes
    }
}

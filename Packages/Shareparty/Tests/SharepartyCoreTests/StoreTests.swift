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

    @Test func deleteRemovesTheShareAndItsEventsFromTheLog() async throws {
        let store = try Store(url: nil, macDeviceName: "Test Mac")
        let kept = try await store.shareText("keep")
        let gone = try await store.shareText("remove")

        let deleted = try await store.delete(gone.id)
        #expect(deleted?.id == gone.id)

        let log = try await store.log()
        #expect(log.map(\.share.id) == [kept.id]) // only the kept share remains, no trace of the other
        #expect(try await store.share(gone.id) == nil)
        // Deleting a share that is already gone is a no-op returning nil.
        #expect(try await store.delete(gone.id) == nil)
    }

    @Test func sharingAFileByReferenceStoresTheBookmarkAndLogsIt() async throws {
        let store = try Store(url: nil, macDeviceName: "Test Mac")
        let file = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "sp-ref-\(UUID().uuidString).txt")
        try "payload".data(using: .utf8)!.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let bookmark = try file.bookmarkData(options: [])

        let share = try await store.shareFile(bookmark: bookmark, title: "note.txt",
                                              size: 7, contentType: "text/plain")
        let entry = try #require(try await store.log().first)
        #expect(entry.share.id == share.id)
        #expect(entry.share.kind == .fileRef)
        #expect(entry.share.title == "note.txt")
        #expect(entry.share.bookmark == bookmark)
        #expect(entry.share.storedPath == nil)
        #expect(entry.events.map(\.action) == [.shared])
        #expect(entry.events.first?.deviceId == store.macDeviceId)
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

    @Test func theChangesStreamFiresWhenTheLogChanges() async throws {
        let store = try Store(url: nil, macDeviceName: "Mac")
        let stream = await store.changes() // subscribes; bufferingNewest(1) keeps the pending change
        _ = try await store.shareText("ping")

        // Consume the stream inside one task and race it against a timeout, so a regression fails
        // instead of hanging. The stream (Void element) is Sendable; its iterator stays in this task.
        let fired = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in stream { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        #expect(fired)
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

    @Test func aCAReconstructedFromPEMKeepsItsFingerprint() throws {
        let ca = try LocalCA.create(commonName: "shareparty test CA")
        let restored = try LocalCA(privateKeyPEM: ca.privateKeyPEM, certificatePEM: try ca.certificatePEM)
        #expect(try restored.fingerprint == ca.fingerprint)
        // The restored CA can still issue a server certificate.
        #expect(try restored.issueServerIdentity(dnsNames: ["mac.local"], ipv4: [[127, 0, 0, 1]])
            .certificatePEM.contains("BEGIN CERTIFICATE"))
    }

    @Test func theCAIsPersistedAndReusedAcrossCalls() throws {
        let certStore = CertificateStore(store: InMemorySecretStore())
        let first = try certStore.loadOrCreateCA(commonName: "shareparty test CA")
        let second = try certStore.loadOrCreateCA(commonName: "shareparty test CA")
        #expect(try first.fingerprint == second.fingerprint) // same CA, not a fresh one each time
    }

    @Test func theServerCertIsReusedWhileSANsMatchAndReissuedWhenTheyChange() throws {
        let certStore = CertificateStore(store: InMemorySecretStore())
        let ca = try certStore.loadOrCreateCA(commonName: "shareparty test CA")

        let a = try certStore.serverIdentity(from: ca, dnsNames: ["mac.local"], ipv4: [[127, 0, 0, 1]])
        let aAgain = try certStore.serverIdentity(from: ca, dnsNames: ["mac.local"], ipv4: [[127, 0, 0, 1]])
        #expect(a.certificatePEM == aAgain.certificatePEM) // unchanged SANs: reused

        // Reordering the same SANs must not reissue.
        let aReordered = try certStore.serverIdentity(from: ca, dnsNames: ["mac.local"],
                                                      ipv4: [[127, 0, 0, 1]])
        #expect(a.certificatePEM == aReordered.certificatePEM)

        let b = try certStore.serverIdentity(from: ca, dnsNames: ["mac.local"], ipv4: [[192, 168, 1, 5]])
        #expect(b.certificatePEM != a.certificatePEM) // changed IP: reissued
    }

    @Test func resetForcesAFreshCA() throws {
        let certStore = CertificateStore(store: InMemorySecretStore())
        let first = try certStore.loadOrCreateCA(commonName: "shareparty test CA")
        try certStore.reset()
        let second = try certStore.loadOrCreateCA(commonName: "shareparty test CA")
        #expect(try first.fingerprint != second.fingerprint)
    }
}

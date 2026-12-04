import Foundation

/// Persists the local CA and the server certificate in a `SecretStore` (the Keychain in the app),
/// so the CA — the thing the browser warns about / the user imports — stays the same across
/// relaunches (CONCEPT.md "TLS with a local CA"). The server leaf is reused while its SANs are
/// unchanged and reissued when the LAN IPs change.
public struct CertificateStore: Sendable {
    private let store: SecretStore

    private enum Key {
        static let caKey = "ca-key"
        static let caCert = "ca-cert"
        static let serverKey = "server-key"
        static let serverCert = "server-cert"
        static let serverSANs = "server-sans"
    }

    public init(store: SecretStore) {
        self.store = store
    }

    /// Returns the persisted CA, or creates a new one and stores it.
    public func loadOrCreateCA(commonName: String) throws -> LocalCA {
        if let keyPEM = try string(Key.caKey), let certPEM = try string(Key.caCert),
           let ca = try? LocalCA(privateKeyPEM: keyPEM, certificatePEM: certPEM) {
            return ca
        }
        let ca = try LocalCA.create(commonName: commonName)
        try store.set(Data(ca.privateKeyPEM.utf8), for: Key.caKey)
        try store.set(Data((try ca.certificatePEM).utf8), for: Key.caCert)
        return ca
    }

    /// Returns a server identity for these SANs, reusing the stored one while the SANs match and
    /// issuing (and persisting) a fresh one from the CA when they change.
    public func serverIdentity(from ca: LocalCA, dnsNames: [String], ipv4: [[UInt8]]) throws -> ServerIdentity {
        let tag = Self.sanTag(dnsNames: dnsNames, ipv4: ipv4)
        if try string(Key.serverSANs) == tag,
           let certPEM = try string(Key.serverCert), let keyPEM = try string(Key.serverKey) {
            return ServerIdentity(certificatePEM: certPEM, privateKeyPEM: keyPEM)
        }
        let identity = try ca.issueServerIdentity(dnsNames: dnsNames, ipv4: ipv4)
        try store.set(Data(identity.certificatePEM.utf8), for: Key.serverCert)
        try store.set(Data(identity.privateKeyPEM.utf8), for: Key.serverKey)
        try store.set(Data(tag.utf8), for: Key.serverSANs)
        return identity
    }

    /// Drops the stored CA and server certificate (e.g. to force a fresh identity).
    public func reset() throws {
        for key in [Key.caKey, Key.caCert, Key.serverKey, Key.serverCert, Key.serverSANs] {
            try store.set(nil, for: key)
        }
    }

    private func string(_ key: String) throws -> String? {
        guard let data = try store.data(for: key) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// A stable, order-independent fingerprint of the SAN set, so reordering the interfaces does not
    /// needlessly reissue the certificate.
    private static func sanTag(dnsNames: [String], ipv4: [[UInt8]]) -> String {
        let dns = dnsNames.sorted().joined(separator: ",")
        let ips = ipv4.map { $0.map(String.init).joined(separator: ".") }.sorted().joined(separator: ",")
        return "dns=\(dns);ip=\(ips)"
    }
}

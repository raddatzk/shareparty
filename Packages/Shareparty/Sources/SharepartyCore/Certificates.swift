import Crypto
import Foundation
import SwiftASN1
import X509

// Local CA (P-256) and a server certificate issued by it (CONCEPT.md "TLS with a local CA").
// The CA and the server identity are persisted via `CertificateStore`, so the same CA (hence the
// same fingerprint) survives relaunches and the server certificate is only reissued when the SANs
// (the LAN IPs) change.

public struct ServerIdentity: Sendable {
    public let certificatePEM: String
    public let privateKeyPEM: String

    public init(certificatePEM: String, privateKeyPEM: String) {
        self.certificatePEM = certificatePEM
        self.privateKeyPEM = privateKeyPEM
    }
}

public struct LocalCA: Sendable {
    public let key: P256.Signing.PrivateKey
    public let certificate: Certificate

    public init(key: P256.Signing.PrivateKey, certificate: Certificate) {
        self.key = key
        self.certificate = certificate
    }

    /// Reconstructs a CA from its stored PEM key and certificate.
    public init(privateKeyPEM: String, certificatePEM: String) throws {
        self.key = try P256.Signing.PrivateKey(pemRepresentation: privateKeyPEM)
        self.certificate = try Certificate(pemEncoded: certificatePEM)
    }

    public var certificatePEM: String {
        get throws { try certificate.serializeAsPEM().pemString }
    }

    public var privateKeyPEM: String { key.pemRepresentation }

    public var der: [UInt8] {
        get throws {
            var serializer = DER.Serializer()
            try serializer.serialize(certificate)
            return serializer.serializedBytes
        }
    }

    /// SHA-256 fingerprint, uppercase hex pairs, as Windows shows it.
    public var fingerprint: String {
        get throws { SHA256.hash(data: try der).map { String(format: "%02X", $0) }.joined(separator: ":") }
    }

    public static func create(commonName: String) throws -> LocalCA {
        let key = P256.Signing.PrivateKey()
        let name = try DistinguishedName {
            CommonName(commonName)
            OrganizationName("shareparty")
        }
        let now = Date()
        let certificate = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: .init(key.publicKey),
            notValidBefore: now.addingTimeInterval(-3600),
            notValidAfter: now.addingTimeInterval(10 * 365 * 86400),
            issuer: name, subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
                Critical(KeyUsage(keyCertSign: true, cRLSign: true))
                SubjectKeyIdentifier(hash: .init(key.publicKey))
            },
            issuerPrivateKey: .init(key)
        )
        return LocalCA(key: key, certificate: certificate)
    }

    /// Issues a server certificate (PEM) for the given DNS names and IPv4 address bytes.
    public func issueServerIdentity(dnsNames: [String], ipv4: [[UInt8]]) throws -> ServerIdentity {
        let key = P256.Signing.PrivateKey()
        let now = Date()
        let sans: [GeneralName] = dnsNames.map { .dnsName($0) }
            + ipv4.map { .ipAddress(ASN1OctetString(contentBytes: ArraySlice($0))) }
        let caKeyID = SubjectKeyIdentifier(hash: .init(self.key.publicKey)).keyIdentifier
        let certificate = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: .init(key.publicKey),
            notValidBefore: now.addingTimeInterval(-3600),
            notValidAfter: now.addingTimeInterval(397 * 86400), // browsers cap leaves at 398 days
            issuer: certificate.subject,
            subject: try DistinguishedName { CommonName(dnsNames.first ?? "shareparty") },
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true))
                try ExtendedKeyUsage([.serverAuth])
                SubjectAlternativeNames(sans)
                SubjectKeyIdentifier(hash: .init(key.publicKey))
                AuthorityKeyIdentifier(keyIdentifier: caKeyID)
            },
            issuerPrivateKey: .init(self.key)
        )
        return ServerIdentity(
            certificatePEM: try certificate.serializeAsPEM().pemString,
            privateKeyPEM: key.pemRepresentation
        )
    }
}

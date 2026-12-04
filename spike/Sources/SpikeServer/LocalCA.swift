import Crypto
import Foundation
import SwiftASN1
import X509

/// Local CA (P-256) and a server certificate issued by it (CONCEPT.md, "TLS with a local CA").
///
/// Spike only: the keys are PEM files in the output folder, not in the Keychain. The CA is kept
/// across runs so the Windows import has to be done once; the server certificate is reissued on
/// every start with the current host name and LAN IPs.
struct LocalCA {
    let key: P256.Signing.PrivateKey
    let certificate: Certificate

    /// DER bytes of the CA certificate, served as `/ca.crt` for the Windows import.
    var der: [UInt8] {
        get throws {
            var serializer = DER.Serializer()
            try serializer.serialize(certificate)
            return serializer.serializedBytes
        }
    }

    /// SHA-256 fingerprint of the CA certificate, as Windows shows it (uppercase hex pairs).
    var fingerprint: String {
        get throws {
            SHA256.hash(data: try der).map { String(format: "%02X", $0) }.joined(separator: ":")
        }
    }

    static func loadOrCreate(in directory: URL) throws -> LocalCA {
        let keyURL = directory.appending(path: "ca.key.pem")
        let certURL = directory.appending(path: "ca.crt.pem")
        if FileManager.default.fileExists(atPath: keyURL.path), FileManager.default.fileExists(atPath: certURL.path) {
            let key = try P256.Signing.PrivateKey(pemRepresentation: String(contentsOf: keyURL, encoding: .utf8))
            let certificate = try Certificate(pemEncoded: String(contentsOf: certURL, encoding: .utf8))
            return LocalCA(key: key, certificate: certificate)
        }

        let key = P256.Signing.PrivateKey()
        let name = try DistinguishedName {
            CommonName("shareparty spike CA (\(Host.localName))")
            OrganizationName("shareparty")
        }
        let now = Date()
        let certificate = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: .init(key.publicKey),
            notValidBefore: now.addingTimeInterval(-3600),
            notValidAfter: now.addingTimeInterval(10 * 365 * 86400),
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
                Critical(KeyUsage(keyCertSign: true, cRLSign: true))
                SubjectKeyIdentifier(hash: .init(key.publicKey))
            },
            issuerPrivateKey: .init(key)
        )
        try writePrivate(key.pemRepresentation, to: keyURL)
        try certificate.serializeAsPEM().pemString.write(to: certURL, atomically: true, encoding: .utf8)
        return LocalCA(key: key, certificate: certificate)
    }

    /// Issues a server certificate for the given DNS names and IPv4 addresses.
    func issueServerCertificate(dnsNames: [String], ipv4: [[UInt8]]) throws -> (key: P256.Signing.PrivateKey, certificate: Certificate) {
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
            // Browsers reject leaf certificates valid for longer than 398 days.
            notValidAfter: now.addingTimeInterval(397 * 86400),
            issuer: self.certificate.subject,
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
        return (key, certificate)
    }

    private static func writePrivate(_ string: String, to url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try string.write(to: url, atomically: false, encoding: .utf8)
    }
}

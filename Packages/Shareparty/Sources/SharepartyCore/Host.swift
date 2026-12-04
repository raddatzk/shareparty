import Darwin
import Foundation
import SystemConfiguration

public enum Host {
    /// Bonjour name of this Mac without `.local` (System Settings → General → Sharing → Local hostname).
    public static var localName: String {
        (SCDynamicStoreCopyLocalHostName(nil) as String?) ?? ProcessInfo.processInfo.hostName
    }

    public struct Interface: Sendable {
        public let name: String
        public let address: String
        public let bytes: [UInt8]
        /// Tunnels (utun) carry VPNs; CONCEPT.md "Hardening" wants the server to skip them by default.
        public let isTunnel: Bool
    }

    /// IPv4 addresses of all interfaces that are up, without loopback.
    public static func ipv4Interfaces() -> [Interface] {
        var result: [Interface] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let addr = entry.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(entry.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            let bytes = withUnsafeBytes(of: sin.sin_addr.s_addr) { Array($0) }
            let name = String(cString: entry.ifa_name)
            result.append(Interface(
                name: name,
                address: bytes.map(String.init).joined(separator: "."),
                bytes: bytes,
                isTunnel: name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp")
            ))
        }
        return result
    }
}

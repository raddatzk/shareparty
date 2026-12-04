import Darwin
import Foundation
import SystemConfiguration

enum Host {
    /// Bonjour name of this Mac without `.local` (System Settings → General → Sharing → Local hostname).
    static var localName: String {
        (SCDynamicStoreCopyLocalHostName(nil) as String?) ?? ProcessInfo.processInfo.hostName
    }

    struct Interface: Sendable {
        let name: String
        let address: String
        let bytes: [UInt8]
    }

    /// IPv4 addresses of all interfaces that are up, without loopback. Tunnels (utun, VPN) are
    /// listed too, so the spike shows which addresses exist; the real app will filter them.
    static func ipv4Interfaces() -> [Interface] {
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
            result.append(Interface(
                name: String(cString: entry.ifa_name),
                address: bytes.map(String.init).joined(separator: "."),
                bytes: bytes
            ))
        }
        return result
    }
}

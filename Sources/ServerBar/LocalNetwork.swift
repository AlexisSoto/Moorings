import Darwin
import Foundation

enum LocalNetwork {
    /// IPv4 address of this Mac on the Wi-Fi or Ethernet network, the one to type on a phone. VPNs and bridges are skipped.
    static var address: String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var found: [String: String] = [:]
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap({ $0?.pointee }) {
            let name = String(cString: entry.ifa_name)
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), name.hasPrefix("en"),
                  Int32(entry.ifa_flags) & (IFF_UP | IFF_RUNNING) == IFF_UP | IFF_RUNNING else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let text = String(cString: host)
            // Self-assigned: the interface has no network.
            if !text.hasPrefix("169.254.") { found[name] = text }
        }
        return found.min { $0.key < $1.key }?.value
    }
}

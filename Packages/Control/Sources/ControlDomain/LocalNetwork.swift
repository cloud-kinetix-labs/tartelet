import Darwin
import Foundation

/// Whether an ssh destination stays on this Mac or the local network.
///
/// The check asks `ssh -G`, which prints where ssh would connect once its configuration is applied, rather than
/// reading the destination as the hosts file spells it. A name in `~/.ssh/config` is judged by its `HostName`, and a
/// destination reached through `ProxyJump` or `ProxyCommand` is never local: the route past the first hop is unknown.
/// Addresses in 100.64.0.0/10 (carrier-grade NAT and overlay networks) are not the local network either.
enum LocalNetwork {
    static func isLocalSSHDestination(_ destination: String, ssh: String, deadline: TimeInterval = 10) async -> Bool {
        let outcome = await BoundedProcess.run(ssh, ["-G", "--", destination], deadline: deadline)
        guard outcome.exit == 0, !outcome.timedOut else {
            return false
        }
        return isLocal(resolved: String(bytes: outcome.stdout, encoding: .utf8) ?? "")
    }

    /// `config` is the `ssh -G` listing: one lowercase keyword and its value per line.
    static func isLocal(resolved config: String) -> Bool {
        var hostname: String?
        for line in config.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else {
                continue
            }
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            switch parts[0].lowercased() {
            case "hostname":
                hostname = value
            case "proxyjump", "proxycommand":
                if value.lowercased() != "none" {
                    return false
                }
            default:
                break
            }
        }
        guard let hostname, !hostname.isEmpty else {
            return false
        }
        return isLocalHost(hostname)
    }

    static func isLocalHost(_ host: String) -> Bool {
        let host = host.lowercased()
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") {
            return true
        }
        if let addresses = resolve(host) {
            return !addresses.isEmpty && addresses.allSatisfy(isLocalAddress)
        }
        return isLocalAddress(host)
    }

    static func isLocalAddress(_ scoped: String) -> Bool {
        let address = scoped.split(separator: "%", maxSplits: 1).first.map(String.init) ?? scoped
        var ipv4 = in_addr()
        if address.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
            let value = UInt32(bigEndian: ipv4.s_addr)
            let a = (value >> 24) & 0xff
            let b = (value >> 16) & 0xff
            if a == 10 || a == 127 || a == 0 {
                return true
            }
            if a == 192, b == 168 {
                return true
            }
            if a == 172, (16 ... 31).contains(b) {
                return true
            }
            if a == 169, b == 254 {
                return true
            }
            return false
        }
        var ipv6 = in6_addr()
        if address.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
            let bytes = withUnsafeBytes(of: ipv6) { Array($0) }
            if bytes == [UInt8](repeating: 0, count: 15) + [1] {
                return true
            }
            if bytes[0] == 0xfe, (bytes[1] & 0xc0) == 0x80 {
                return true
            }
            if (bytes[0] & 0xfe) == 0xfc {
                return true
            }
            return false
        }
        return false
    }

    static func resolve(_ host: String) -> [String]? {
        var hints = addrinfo()
        hints.ai_flags = AI_ADDRCONFIG
        hints.ai_family = AF_UNSPEC
        var result: UnsafeMutablePointer<addrinfo>?
        let status = host.withCString { getaddrinfo($0, nil, &hints, &result) }
        guard status == 0, let first = result else {
            return nil
        }
        defer { freeaddrinfo(first) }
        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.append(String(cString: buffer))
            }
            cursor = info.pointee.ai_next
        }
        return addresses
    }
}

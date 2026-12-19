import Darwin
import Foundation

/// Whether an ssh destination stays on this Mac or the local network.
enum LocalNetwork {
    static func isLocalSSHDestination(_ destination: String) -> Bool {
        let host = hostname(in: destination)
        guard !host.isEmpty else {
            return false
        }
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") {
            return true
        }
        if let addresses = resolve(host) {
            return !addresses.isEmpty && addresses.allSatisfy(isLocalAddress)
        }
        return isLocalAddress(host)
    }

    static func hostname(in destination: String) -> String {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutUser = trimmed.split(separator: "@").last.map(String.init) ?? trimmed
        if withoutUser.hasPrefix("["), let end = withoutUser.firstIndex(of: "]") {
            return String(withoutUser[withoutUser.index(after: withoutUser.startIndex) ..< end])
        }
        if withoutUser.filter({ $0 == ":" }).count == 1, let colon = withoutUser.lastIndex(of: ":") {
            let port = withoutUser[withoutUser.index(after: colon)...]
            if !port.isEmpty, port.allSatisfy(\.isNumber) {
                return String(withoutUser[..<colon])
            }
        }
        return withoutUser
    }

    static func isLocalAddress(_ address: String) -> Bool {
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

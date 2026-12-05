import Darwin
import Foundation

struct ListenSpot: Equatable {
    var host: String
    var port: UInt16

    var v6: Bool { host.contains(":") }
    var shown: String { v6 ? "[\(host)]" : host }
    var origin: String { "http://\(shown):\(port)" }
    var url: String { origin + "/mcp" }
}

enum ListenPlace {
    static let port: UInt16 = 2929

    static func parse(_ text: String?) throws -> (host: String?, port: UInt16) {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return (nil, port) }
        let bad = Failure.usage("--listen takes HOST:PORT, such as 100.64.0.10:\(port) or 127.0.0.1:\(port)")
        func number(_ word: Substring) throws -> UInt16 {
            guard let found = UInt16(word) else { throw bad }
            return found
        }
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { throw bad }
            let host = String(text[text.index(after: text.startIndex)..<close])
            let rest = text[text.index(after: close)...]
            if rest.isEmpty { return (host, port) }
            guard rest.hasPrefix(":") else { throw bad }
            return (host, try number(rest.dropFirst()))
        }
        let colons = text.filter { $0 == ":" }.count
        if colons > 1 { return (text, port) }
        if colons == 0 { return (text, port) }
        let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let host = parts[0].isEmpty ? nil : String(parts[0])
        return (host, try number(parts[1]))
    }

    static func numeric(_ host: String) -> String? {
        if host.lowercased() == "localhost" { return "127.0.0.1" }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &found) == 0, let first = found else { return nil }
        defer { freeaddrinfo(found) }
        return text(first.pointee.ai_addr)
    }

    static func text(_ address: UnsafePointer<sockaddr>?) -> String? {
        guard let address else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let size = socklen_t(address.pointee.sa_family == sa_family_t(AF_INET6) ? MemoryLayout<sockaddr_in6>.size : MemoryLayout<sockaddr_in>.size)
        guard getnameinfo(address, size, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        let found = String(cString: buffer)
        return found.split(separator: "%").first.map(String.init)
    }

    static func v4(_ host: String) -> [UInt8]? {
        var address = in_addr()
        guard inet_pton(AF_INET, host, &address) == 1 else { return nil }
        return withUnsafeBytes(of: address.s_addr) { Array($0) }
    }

    static func v6(_ host: String) -> [UInt8]? {
        var address = in6_addr()
        guard inet_pton(AF_INET6, host, &address) == 1 else { return nil }
        return withUnsafeBytes(of: address) { Array($0) }
    }

    static func tailnet(_ host: String) -> Bool {
        if let bytes = v4(host) { return bytes[0] == 100 && bytes[1] & 0xC0 == 64 }
        if let bytes = v6(host) { return Array(bytes.prefix(6)) == [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0] }
        return false
    }

    static func loopback(_ host: String) -> Bool {
        if let bytes = v4(host) { return bytes[0] == 127 }
        if let bytes = v6(host) { return bytes == [UInt8](repeating: 0, count: 15) + [1] }
        return false
    }

    static func wildcard(_ host: String) -> Bool {
        if let bytes = v4(host) { return bytes.allSatisfy { $0 == 0 } }
        if let bytes = v6(host) { return bytes.allSatisfy { $0 == 0 } }
        return false
    }

    static let wider = "Leave out the address to use this Mac's Tailscale address, or add --any-address if you mean it"

    static func refusal(_ host: String, anyAddress: Bool) -> Failure? {
        if anyAddress || loopback(host) || tailnet(host) { return nil }
        if wildcard(host) { return Failure.usage("\(host) would listen on every network, so it is refused", hint: wider) }
        return Failure.usage("\(host) is not a Tailscale or loopback address, so it is refused", hint: wider)
    }

    static func interfaces() -> [(name: String, host: String)] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var found: [(name: String, host: String)] = []
        var at = first
        while let entry = at {
            defer { at = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr,
                  [sa_family_t(AF_INET), sa_family_t(AF_INET6)].contains(address.pointee.sa_family),
                  let host = text(address) else { continue }
            found.append((String(cString: entry.pointee.ifa_name), host))
        }
        return found
    }

    static func tailscale(_ found: [(name: String, host: String)]) -> String? {
        found.first { $0.name.hasPrefix("utun") && v4($0.host) != nil && tailnet($0.host) }?.host
    }
}

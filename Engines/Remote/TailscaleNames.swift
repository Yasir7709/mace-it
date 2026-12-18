import Foundation

/// Tailscale names: "vast-5090", "vast-5090.tailXXXX.ts.net" or an IP. iOS often can't look up
/// the short name, so the full MagicDNS name and Tailscale's own DNS (100.100.100.100) are tried too.
extension HostResolver {
    static let notFoundMessage: String = "Name not found — turn on MagicDNS in Tailscale (admin → DNS) or use the IP."

    /// The tailnet's DNS suffix ("tailXXXX.ts.net"), learned from a full name or a reverse lookup.
    static var tailnet: String? {
        get { UserDefaults.standard.string(forKey: "tailscale.tailnet") }
        set { UserDefaults.standard.set(newValue, forKey: "tailscale.tailnet") }
    }

    /// The IP and the name that worked; nil = not found.
    static func smart(_ rawHost: String, knownIPs: [String]) async -> (ip: String, via: String)? {
        let host: String = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty else { return nil }
        if isNumeric(host) { return (host, host) }
        if host.hasSuffix(".ts.net"), let dot = host.firstIndex(of: ".") {
            tailnet = String(host[host.index(after: dot)...])
        }
        if let ip = await resolve(host) { return (ip, host) }
        let short: Bool = !host.contains(".")
        if short {
            if tailnet == nil {
                for ip in knownIPs {
                    if let name = await reverse(ip), name.hasSuffix(".ts.net"), let dot = name.firstIndex(of: ".") {
                        tailnet = String(name[name.index(after: dot)...])
                        break
                    }
                }
            }
            if let t = tailnet {
                let full: String = host + "." + t
                if let ip = await resolve(full) { return (ip, full) }
                if let ip = await dnsA(full) { return (ip, full) }
            }
        }
        if let ip = await dnsA(host) { return (ip, host + " (Tailscale DNS)") }
        return nil
    }

    /// "100.101.102.103" → "vast-5090.tailXXXX.ts.net" (MagicDNS answers reverse lookups).
    static func reverse(_ ip: String) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return nil }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc: Int32 = withUnsafePointer(to: &addr) { (p: UnsafePointer<sockaddr_in>) -> Int32 in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { (sa: UnsafePointer<sockaddr>) -> Int32 in
                    getnameinfo(sa, socklen_t(MemoryLayout<sockaddr_in>.size), &buffer, socklen_t(buffer.count), nil, 0, NI_NAMEREQD)
                }
            }
            guard rc == 0 else { return nil }
            var name = String(cString: buffer).lowercased()
            if name.hasSuffix(".") { name.removeLast() }
            return name
        }.value
    }

    /// An A-record question sent straight to Tailscale's DNS (100.100.100.100:53, 2 s).
    static func dnsA(_ name: String) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            HostResolver.queryA(name, server: "100.100.100.100")
        }.value
    }

    nonisolated static func queryA(_ name: String, server: String) -> String? {
        let id: UInt16 = UInt16.random(in: 1...UInt16.max)
        var packet: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xff), 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]
        for label in name.split(separator: ".") {
            let bytes: [UInt8] = Array(label.utf8)
            guard !bytes.isEmpty, bytes.count < 64 else { return nil }
            packet.append(UInt8(bytes.count))
            packet.append(contentsOf: bytes)
        }
        packet.append(contentsOf: [0, 0, 1, 0, 1])
        let fd: Int32 = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(53).bigEndian)
        guard inet_pton(AF_INET, server, &addr.sin_addr) == 1 else { return nil }
        let sent: Int = withUnsafePointer(to: &addr) { (p: UnsafePointer<sockaddr_in>) -> Int in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { (sa: UnsafePointer<sockaddr>) -> Int in
                sendto(fd, packet, packet.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard sent == packet.count else { return nil }
        var reply = [UInt8](repeating: 0, count: 512)
        let got: Int = recv(fd, &reply, reply.count, 0)
        guard got > 12 else { return nil }
        return parseA(Array(reply[0..<got]), id: id)
    }

    /// The first A record of a DNS answer.
    nonisolated static func parseA(_ r: [UInt8], id: UInt16) -> String? {
        guard r.count > 12, UInt16(r[0]) << 8 | UInt16(r[1]) == id, r[3] & 0x0f == 0 else { return nil }
        let qd: Int = Int(r[4]) << 8 | Int(r[5])
        let an: Int = Int(r[6]) << 8 | Int(r[7])
        var i: Int = 12
        func skipName() -> Bool {
            while i < r.count {
                let len: Int = Int(r[i])
                if len == 0 { i += 1; return true }
                if len & 0xc0 == 0xc0 { i += 2; return true }
                i += len + 1
            }
            return false
        }
        for _ in 0..<qd {
            guard skipName() else { return nil }
            i += 4
        }
        for _ in 0..<an {
            guard skipName(), i + 10 <= r.count else { return nil }
            let type: Int = Int(r[i]) << 8 | Int(r[i + 1])
            let length: Int = Int(r[i + 8]) << 8 | Int(r[i + 9])
            i += 10
            guard i + length <= r.count else { return nil }
            if type == 1 && length == 4 {
                return "\(r[i]).\(r[i + 1]).\(r[i + 2]).\(r[i + 3])"
            }
            i += length
        }
        return nil
    }
}

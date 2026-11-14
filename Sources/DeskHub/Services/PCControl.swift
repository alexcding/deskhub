import Darwin
import Foundation

/// A saved PC. JSON field names must stay exactly as in the reference `Host` so its saved data decodes.
struct SavedPC: Codable, Equatable, Identifiable, Sendable {
    var name: String
    var mac: String                        // "AA:BB:CC:DD:EE:FF" or "aabbccddeeff" etc.
    var broadcast: String = "255.255.255.255"
    var port: UInt16 = 9
    var address: String? = nil             // optional IP/hostname

    /// Canonical MAC ("aa:bb:cc:dd:ee:ff"), or the lowercased raw text if it is not a valid MAC.
    var id: String { ARPTable.canonMAC(mac) ?? mac.lowercased() }

    static func decodeList(_ data: Data) -> [SavedPC] {
        (try? JSONDecoder().decode([SavedPC].self, from: data)) ?? []
    }

    static func encodeList(_ pcs: [SavedPC]) -> Data? {
        try? JSONEncoder().encode(pcs)
    }

    private enum CodingKeys: String, CodingKey {
        case name, mac, broadcast, port, address
    }
}

/// Online status of a saved PC.
enum PCStatus: Sendable { case unknown, online, offline }

enum LANNetwork {
    /// IPv4 + netmask of the active interface (prefer en0, then en1, then any up iface).
    private static func activeIPv4() -> (ip: in_addr_t, mask: in_addr_t)? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return nil }
        defer { freeifaddrs(head) }
        var candidates: [(name: String, ip: in_addr_t, mask: in_addr_t)] = []
        var node = head
        while let n = node {
            let ifa = n.pointee
            node = ifa.ifa_next
            let flags = Int32(ifa.ifa_flags)
            guard let addrPtr = ifa.ifa_addr, addrPtr.pointee.sa_family == sa_family_t(AF_INET),
                  let maskPtr = ifa.ifa_netmask,
                  (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            let ip = addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let mask = maskPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            if ip == 0 { continue }
            candidates.append((String(cString: ifa.ifa_name), ip, mask))
        }
        let pick = candidates.first { $0.name == "en0" } ?? candidates.first { $0.name == "en1" } ?? candidates.first
        return pick.map { ($0.ip, $0.mask) }
    }

    /// Subnet-directed broadcast, e.g. "192.168.10.255". Falls back to "255.255.255.255".
    static func defaultBroadcast() -> String {
        guard let c = activeIPv4() else { return "255.255.255.255" }
        let bcast = in_addr(s_addr: (c.ip & c.mask) | ~c.mask)
        return String(cString: inet_ntoa(bcast))
    }

    /// Dotted-quad prefix of the local /24, e.g. "192.168.10." — or nil.
    static func localPrefix() -> String? {
        guard let c = activeIPv4() else { return nil }
        let s = String(cString: inet_ntoa(in_addr(s_addr: c.ip)))
        let parts = s.split(separator: ".")
        guard parts.count == 4 else { return nil }
        return "\(parts[0]).\(parts[1]).\(parts[2])."
    }

    /// The interface the kernel uses to reach the local subnet (e.g. "en0").
    /// On a multi-homed Mac this disambiguates which ARP entries are authoritative.
    static func subnetInterface() -> String? {
        guard let prefix = localPrefix() else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/sbin/route")
        p.arguments = ["-n", "get", "\(prefix)1"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        for line in out.split(separator: "\n") where line.contains("interface:") {
            return line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// Ping every host in the local /24 to populate the ARP cache. Blocks until done (~a few s).
    static func pingSweep() {
        guard let prefix = localPrefix() else { return }
        let group = DispatchGroup()
        let sem = DispatchSemaphore(value: 32)
        let q = DispatchQueue(label: "wol.sweep", attributes: .concurrent)
        for h in 1...254 {
            sem.wait(); group.enter()
            q.async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/sbin/ping")
                p.arguments = ["-c", "1", "-t", "1", "-W", "300", "\(prefix)\(h)"]
                p.standardOutput = Pipe(); p.standardError = Pipe()
                try? p.run(); p.waitUntilExit()
                sem.signal(); group.leave()
            }
        }
        _ = group.wait(timeout: .now() + 12)
    }
}

enum ARPTable {
    /// Send one ping to an address, ignoring the result. Used to populate/refresh the ARP cache —
    /// it triggers layer-2 resolution even when the host's firewall drops the ICMP echo reply.
    static func poke(_ addr: String) {
        let a = addr.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/sbin/ping")
        p.arguments = ["-c", "1", "-t", "1", "-W", "800", a]
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do { try p.run() } catch { return }
        p.waitUntilExit()
    }

    /// Canonical-MAC → IP from the ARP table. Only counts *complete* entries; when an interface
    /// is given, only entries on that interface — so a stale entry left on another (multi-homed)
    /// interface for a powered-off host is ignored.
    static func arpMapByMAC(onInterface iface: String? = nil) -> [String: String] {
        var map: [String: String] = [:]
        for e in arpTable() where (iface == nil || e.iface == iface) && map[e.mac] == nil {
            map[e.mac] = e.ip   // first IP for this MAC is fine on a flat LAN
        }
        return map
    }

    /// Complete ARP entries (canonical MAC) read straight from the kernel routing table.
    /// Read in-process rather than via `/usr/sbin/arp`: on macOS 27 the `arp` child process
    /// prints an empty table when spawned from the app, so the scan found nothing.
    static func arpTable() -> [(ip: String, mac: String, iface: String)] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO]
        var len = 0
        var buf: [UInt8] = []
        var ok = false
        for _ in 0..<3 {
            guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return [] }
            len += len / 8 + 512   // slack: the table can grow between the two calls (e.g. mid-sweep)
            buf = [UInt8](repeating: 0, count: len)
            if sysctl(&mib, 6, &buf, &len, nil, 0) == 0 { ok = true; break }
            guard errno == ENOMEM else { return [] }
        }
        guard ok else { return [] }
        var out: [(ip: String, mac: String, iface: String)] = []
        buf.withUnsafeBytes { raw in
            var off = 0
            // Each message: rt_msghdr, then sockaddr_in (IP), then sockaddr_dl (MAC + if index),
            // each sockaddr padded to 4 bytes. sockaddr_dl is read by field offset because the
            // kernel may hand back one shorter than the full struct.
            while off + MemoryLayout<rt_msghdr>.size <= len {
                let rtm = raw.loadUnaligned(fromByteOffset: off, as: rt_msghdr.self)
                let msgEnd = off + Int(rtm.rtm_msglen)
                defer { off = msgEnd }
                guard rtm.rtm_msglen > 0, msgEnd <= len else { break }
                let sinOff = off + MemoryLayout<rt_msghdr>.size
                guard sinOff + MemoryLayout<sockaddr_in>.size <= msgEnd else { continue }
                let sin = raw.loadUnaligned(fromByteOffset: sinOff, as: sockaddr_in.self)
                let sinLen = Int(sin.sin_len)
                let sdlOff = sinOff + (sinLen > 0 ? (sinLen + 3) & ~3 : 4)
                guard sdlOff + 8 <= msgEnd else { continue }
                // sdl_family @1, sdl_index @2 (u16), sdl_nlen @5, sdl_alen @6, sdl_data @8
                let family = raw[sdlOff + 1]
                let ifIndex = raw.loadUnaligned(fromByteOffset: sdlOff + 2, as: UInt16.self)
                let nlen = Int(raw[sdlOff + 5]), alen = raw[sdlOff + 6]
                // alen 0 = incomplete entry (no MAC resolved yet)
                guard family == UInt8(AF_LINK), alen == 6 else { continue }
                let macStart = sdlOff + 8 + nlen
                guard macStart + 6 <= msgEnd else { continue }
                let mac = (0..<6).map { String(format: "%02x", raw[macStart + $0]) }.joined(separator: ":")
                var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                let iface = if_indextoname(UInt32(ifIndex), &name) != nil ? String(cString: name) : ""
                var addr = sin.sin_addr
                var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard inet_ntop(AF_INET, &addr, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
                out.append((String(cString: ipBuf), mac, iface))
            }
        }
        return out
    }

    /// Resolve a MAC to its current IP: read ARP; if absent, sweep once and re-read.
    static func resolveIP(forMAC mac: String) -> String? {
        guard let want = canonMAC(mac) else { return nil }
        let iface = LANNetwork.subnetInterface()
        if let ip = arpMapByMAC(onInterface: iface)[want] { return ip }
        LANNetwork.pingSweep()
        return arpMapByMAC(onInterface: iface)[want]
    }

    /// Canonical MAC: 6 colon-separated 2-digit lowercase hex octets, or nil.
    /// Accepts aa:bb:…, aa-bb-…, aabb.ccdd.eeff, aabbccddeeff, and arp's unpadded octets ("0:1a:…").
    static func canonMAC(_ s: String) -> String? {
        let tokens = s.split(whereSeparator: { $0 == ":" || $0 == "-" || $0 == "." }).map(String.init)
        guard tokens.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isHexDigit) }) else { return nil }
        var octets: [String]
        switch tokens.count {
        case 6:
            guard tokens.allSatisfy({ $0.count <= 2 }) else { return nil }
            octets = tokens.map { $0.count == 1 ? "0" + $0 : $0 }
        case 3, 1:
            guard tokens.allSatisfy({ $0.count == 12 / tokens.count }) else { return nil }
            let hex = Array(tokens.joined())
            octets = stride(from: 0, to: 12, by: 2).map { String(hex[$0..<$0 + 2]) }
        default:
            return nil
        }
        return octets.joined(separator: ":").lowercased()
    }
}

enum WakeOnLAN {
    /// Parse a MAC string into 6 bytes. Accepts ':', '-', '.' or no separators.
    static func parseMAC(_ s: String) -> [UInt8]? {
        let hex = s.filter { $0.isHexDigit }
        guard hex.count == 12 else { return nil }
        var bytes = [UInt8]()
        var idx = hex.startIndex
        for _ in 0..<6 {
            let next = hex.index(idx, offsetBy: 2)
            guard let b = UInt8(hex[idx..<next], radix: 16) else { return nil }
            bytes.append(b)
            idx = next
        }
        return bytes
    }

    /// Build the 102-byte magic packet: 6x 0xFF + 16x MAC.
    static func magicPacket(_ mac: [UInt8]) -> [UInt8] {
        var p = [UInt8](repeating: 0xFF, count: 6)
        for _ in 0..<16 { p.append(contentsOf: mac) }
        return p
    }

    /// Send the magic packet via a broadcast UDP socket. Returns nil on success, error string on failure.
    static func send(_ pc: SavedPC) -> String? {
        guard let mac = parseMAC(pc.mac) else { return "Invalid MAC address: \(pc.mac)" }
        let packet = magicPacket(mac)

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return "socket() failed: \(String(cString: strerror(errno)))" }
        defer { close(fd) }

        var on: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            return "SO_BROADCAST failed: \(String(cString: strerror(errno)))"
        }

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = pc.port.bigEndian
        addr.sin_addr.s_addr = inet_addr(pc.broadcast)
        guard addr.sin_addr.s_addr != INADDR_NONE else { return "Invalid broadcast address: \(pc.broadcast)" }

        let sent = packet.withUnsafeBytes { raw -> Int in
            withUnsafePointer(to: &addr) { aptr in
                aptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saptr in
                    sendto(fd, raw.baseAddress, raw.count, 0, saptr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        if sent != packet.count {
            return "sendto() failed: \(String(cString: strerror(errno)))"
        }
        return nil
    }
}

enum PCStatusChecker {
    struct Result: Sendable {
        var statuses: [String: PCStatus]   // keyed by SavedPC.id
        var ips: [String: String]          // canonical MAC -> IP, for PCs found online
        var didSweep: Bool
    }

    /// Determine each PC's status purely from its MAC:
    ///  1) Poke the last-known IP (and refresh the ARP cache) so a PC that just went off goes stale.
    ///  2) Read the ARP table; a MAC present there is online — at whatever IP DHCP gave it now.
    ///  3) If any MAC is missing and `allowSweep` is true, do one subnet sweep to relocate it, then re-read.
    /// Blocking (it spawns ping). Never call on the main thread.
    /// `lastIPs` is canonical MAC -> last known IP.
    static func check(_ pcs: [SavedPC], lastIPs: [String: String], allowSweep: Bool) -> Result {
        let iface = LANNetwork.subnetInterface()        // authoritative interface for ARP reads

        // 1) Refresh ARP entries for IPs we last saw these PCs at.
        for ip in Set(lastIPs.values) { ARPTable.poke(ip) }

        // 2) First pass over the existing ARP table (active interface only).
        var map = ARPTable.arpMapByMAC(onInterface: iface)
        let needSweep = pcs.contains { pc in
            guard let c = ARPTable.canonMAC(pc.mac) else { return false }
            return map[c] == nil
        }

        // 3) Relocate any missing MAC with a single sweep (caller decides whether it is allowed).
        var didSweep = false
        if needSweep && allowSweep {
            LANNetwork.pingSweep()
            map = ARPTable.arpMapByMAC(onInterface: iface)
            didSweep = true
        }

        var statuses: [String: PCStatus] = [:]
        var ips: [String: String] = [:]
        for pc in pcs {
            guard let c = ARPTable.canonMAC(pc.mac) else { statuses[pc.id] = .offline; continue }
            if let ip = map[c] {
                statuses[pc.id] = .online
                ips[c] = ip
            } else {
                statuses[pc.id] = .offline
            }
        }
        return Result(statuses: statuses, ips: ips, didSweep: didSweep)
    }
}

/// Finds a human-readable name for a LAN address: reverse DNS first, then NetBIOS. Blocking.
enum HostNameResolver {
    /// Best-effort device name for an IP: reverse DNS, then NetBIOS (Windows). nil if none.
    static func name(forIP ip: String) -> String? {
        if let n = reverseDNS(ip) { return n }
        if let n = netbios(ip) { return n }
        return nil
    }

    /// Reverse DNS (PTR) via the system resolver. Returns the short host label.
    private static func reverseDNS(_ ip: String) -> String? {
        var sa = sockaddr_in()
        sa.sin_family = sa_family_t(AF_INET)
        sa.sin_addr.s_addr = inet_addr(ip)
        guard sa.sin_addr.s_addr != INADDR_NONE else { return nil }
        var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let rc = withUnsafePointer(to: &sa) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sp in
                getnameinfo(sp, socklen_t(MemoryLayout<sockaddr_in>.size),
                            &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard rc == 0 else { return nil }
        let full = String(cString: hostBuf)
        if full.isEmpty || full == ip { return nil }
        return full.split(separator: ".").first.map(String.init) ?? full   // strip .local / domain
    }

    /// Native NetBIOS node-status query on UDP 137 (the nbtscan technique). Fast 1.2 s timeout.
    /// Returns the workstation name for any Windows PC with NetBIOS over TCP/IP enabled.
    private static func netbios(_ ip: String) -> String? {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: 1, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(137).bigEndian
        addr.sin_addr.s_addr = inet_addr(ip)
        guard addr.sin_addr.s_addr != INADDR_NONE else { return nil }

        // NBSTAT query for the wildcard name "*".
        var q: [UInt8] = [0,0, 0,0, 0,1, 0,0, 0,0, 0,0]   // tid, flags, qd=1, an/ns/ar=0
        let wildcard: [UInt8] = [0x2A] + Array(repeating: 0, count: 15)
        var enc = [UInt8]()
        for b in wildcard { enc.append((b >> 4) + 0x41); enc.append((b & 0x0F) + 0x41) }
        q.append(0x20); q.append(contentsOf: enc); q.append(0x00)
        q.append(contentsOf: [0x00, 0x21])               // type NBSTAT
        q.append(contentsOf: [0x00, 0x01])               // class IN

        let sent = q.withUnsafeBytes { raw in
            withUnsafePointer(to: &addr) { ap in
                ap.withMemoryRebound(to: sockaddr.self, capacity: 1) { sp in
                    sendto(fd, raw.baseAddress, raw.count, 0, sp, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent == q.count else { return nil }

        var buf = [UInt8](repeating: 0, count: 1024)
        let n = recv(fd, &buf, buf.count, 0)
        guard n > 57 else { return nil }
        let count = Int(buf[56])
        var off = 57
        for _ in 0..<count {
            guard off + 18 <= n else { break }
            let suffix = buf[off + 15]
            let flags = (UInt16(buf[off + 16]) << 8) | UInt16(buf[off + 17])
            let isGroup = (flags & 0x8000) != 0
            if suffix == 0x00 && !isGroup {              // unique workstation name
                let name = String(bytes: buf[off..<off + 15], encoding: .ascii)?
                    .trimmingCharacters(in: .whitespaces)
                if let name, !name.isEmpty { return name }
            }
            off += 18
        }
        return nil
    }
}

/// A device seen on the local network during a scan.
struct DiscoveredDevice: Identifiable, Equatable, Sendable {
    let ip: String
    let mac: String      // canonical form, "aa:bb:cc:dd:ee:ff"
    var name: String     // "" until resolved
    var id: String { mac }
}

enum LANScanner {
    /// Blocking (up to about 12 s): ping-sweeps the local /24, reads the ARP table on the
    /// subnet's interface and returns the devices sorted by numeric IP, names empty.
    static func scan() -> [DiscoveredDevice] {
        LANNetwork.pingSweep()
        let map = ARPTable.arpMapByMAC(onInterface: LANNetwork.subnetInterface())   // canonMAC -> ip
        return map.map { DiscoveredDevice(ip: $0.value, mac: $0.key, name: "") }
            .sorted { ipLess($0.ip, $1.ip) }
    }

    /// Numeric comparison of two dotted IPv4 strings (the reference's `ipLess`).
    static func ipLess(_ a: String, _ b: String) -> Bool {
        a.split(separator: ".").compactMap { Int($0) }
            .lexicographicallyPrecedes(b.split(separator: ".").compactMap { Int($0) })
    }
}

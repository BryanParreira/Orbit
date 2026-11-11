import Foundation

/// Finds a running guest's IP address, so it can be shown and copied without opening the guest.
enum GuestNetwork {
    /// macOS' shared-network DHCP server records every lease here (world-readable).
    private static let leasesPath = "/var/db/dhcpd_leases"

    /// QEMU's built-in user-mode network always hands the guest this address.
    static let qemuUserModeAddress = "10.0.2.15"

    /// The guest's address. The live ARP table is asked first: it shows who really holds an
    /// address now. Many guests (Ubuntu, Fedora and others using systemd-networkd) identify
    /// themselves to DHCP with a DUID instead of their MAC address, so their lease isn't listed
    /// under the MAC, and an installer's older lease would be picked instead. The lease table is
    /// the fallback, for a guest the Mac hasn't talked to recently.
    static func ipAddress(forMAC macAddress: String, leases: String? = nil, arp: String? = nil) -> String? {
        let wanted = normalize(macAddress)
        // given a lease table without an ARP table, stay deterministic: no live lookup
        let live = arp ?? (leases == nil ? arpTable() : "")
        if let ip = address(inARPTable: live, forMAC: wanted, leases: leases) { return ip }
        guard let text = leases ?? (try? String(contentsOfFile: leasesPath, encoding: .utf8)) else { return nil }
        var best: (ip: String, expiry: UInt64)?
        for entry in parse(text) where entry.mac == wanted {
            if best == nil || entry.expiry >= best!.expiry { best = (entry.ip, entry.expiry) }
        }
        return best?.ip
    }

    /// Output of `arp -an`, or empty when it can't run.
    static func arpTable() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
        process.arguments = ["-an"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// Lines look like `? (192.168.64.33) at 6a:f2:b9:58:d8:6d on bridge100 ifscope [bridge]`.
    /// Half-resolved entries say "(incomplete)" and are skipped.
    static func address(inARPTable table: String, forMAC wanted: String, leases: String? = nil) -> String? {
        var found: [String] = []
        for line in table.split(whereSeparator: \.isNewline) {
            guard let open = line.firstIndex(of: "("), let close = line.firstIndex(of: ")"), open < close,
                  let at = line.range(of: ") at ") else { continue }
            let rest = line[at.upperBound...]
            let mac = rest.prefix { $0 != " " }
            guard mac.contains(":"), normalize(String(mac)) == wanted else { continue }
            found.append(String(line[line.index(after: open)..<close]))
        }
        return found.last
    }

    struct Lease: Equatable {
        let ip: String
        let mac: String
        let expiry: UInt64
    }

    static func parse(_ text: String) -> [Lease] {
        var leases: [Lease] = []
        for block in text.components(separatedBy: "}") {
            var ip: String?, mac: String?, expiry: UInt64 = 0
            for line in block.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2 else { continue }
                switch parts[0] {
                case "ip_address": ip = parts[1]
                case "hw_address": mac = normalize(String(parts[1].split(separator: ",").last ?? ""))
                case "lease": expiry = UInt64(parts[1].dropFirst(2), radix: 16) ?? 0
                default: break
                }
            }
            if let ip, let mac { leases.append(Lease(ip: ip, mac: mac, expiry: expiry)) }
        }
        return leases
    }

    /// vmnet drops leading zeros ("6:93:38:e:57:4a"); compare as bytes.
    static func normalize(_ mac: String) -> String {
        mac.lowercased().split(separator: ":").map { part in
            let value = UInt8(part, radix: 16) ?? 0
            return String(format: "%02x", value)
        }.joined(separator: ":")
    }
}

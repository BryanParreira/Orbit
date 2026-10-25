import Foundation

/// Finds a running guest's IP address, so it can be shown and copied without opening the guest.
enum GuestNetwork {
    /// macOS' shared-network DHCP server records every lease here (world-readable).
    private static let leasesPath = "/var/db/dhcpd_leases"

    /// QEMU's built-in user-mode network always hands the guest this address.
    static let qemuUserModeAddress = "10.0.2.15"

    /// The newest lease for `macAddress`, or nil while the guest hasn't asked for one yet.
    static func ipAddress(forMAC macAddress: String, leases: String? = nil) -> String? {
        guard let text = leases ?? (try? String(contentsOfFile: leasesPath, encoding: .utf8)) else { return nil }
        let wanted = normalize(macAddress)
        var best: (ip: String, expiry: UInt64)?
        for entry in parse(text) where entry.mac == wanted {
            if best == nil || entry.expiry >= best!.expiry { best = (entry.ip, entry.expiry) }
        }
        return best?.ip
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

import Foundation

/// One packet from a capture, with the one-line summary the capture view shows.
struct CapturedPacket: Identifiable, Hashable {
    let id: Int
    /// Seconds since 1970.
    let timestamp: Double
    /// Length on the wire (the capture may hold fewer bytes).
    let length: Int
    let source: String
    let destination: String
    let proto: String
    let info: String
    /// The captured bytes, for the hex view.
    let bytes: Data
}

/// Reads packet captures (classic pcap, as written by tcpdump and QEMU's filter-dump, and the
/// common parts of pcapng) and summarises Ethernet, ARP, IPv4, IPv6, TCP, UDP, ICMP and DNS.
///
/// A capture can still be growing while it is read, so a half-written last record is ignored
/// rather than treated as an error. Everything read is untrusted: every offset is checked.
enum PcapReader {
    struct Capture {
        var packets: [CapturedPacket] = []
        /// Packets past `maxPackets` that were skipped.
        var truncatedCount = 0
    }

    enum ReadError: LocalizedError {
        case notACapture
        case unsupportedLinkType(Int)

        var errorDescription: String? {
            switch self {
            case .notACapture: "This file isn't a packet capture."
            case .unsupportedLinkType(let type): "This capture uses a link type (\(type)) Orbit can't read."
            }
        }
    }

    static let maxPackets = 50_000
    private static let linkEthernet = 1
    private static let linkNull = 0
    private static let linkRaw = 101

    static func read(contentsOf url: URL) throws -> Capture {
        // a capture of a busy lab can be large: map it instead of copying it
        try parse(Data(contentsOf: url, options: .mappedIfSafe))
    }

    static func parse(_ data: Data) throws -> Capture {
        guard data.count >= 4 else { throw ReadError.notACapture }
        let magic = data.u32(0, littleEndian: true)
        switch magic {
        case 0xA1B2C3D4, 0xA1B23C4D: return try parseClassic(data, littleEndian: true, nanoseconds: magic == 0xA1B23C4D)
        case 0xD4C3B2A1, 0x4D3CB2A1: return try parseClassic(data, littleEndian: false, nanoseconds: magic == 0x4D3CB2A1)
        case 0x0A0D0D0A: return try parsePcapng(data)
        default: throw ReadError.notACapture
        }
    }

    // MARK: - Classic pcap

    private static func parseClassic(_ data: Data, littleEndian: Bool, nanoseconds: Bool) throws -> Capture {
        guard data.count >= 24 else { throw ReadError.notACapture }
        let linkType = Int(data.u32(20, littleEndian: littleEndian) & 0xFFFF)
        guard [linkEthernet, linkNull, linkRaw].contains(linkType) else { throw ReadError.unsupportedLinkType(linkType) }
        var capture = Capture()
        var offset = 24
        while offset + 16 <= data.count {
            let seconds = Double(data.u32(offset, littleEndian: littleEndian))
            let fraction = Double(data.u32(offset + 4, littleEndian: littleEndian))
            let captured = Int(data.u32(offset + 8, littleEndian: littleEndian))
            let original = Int(data.u32(offset + 12, littleEndian: littleEndian))
            offset += 16
            // a record that runs past the end is the one still being written
            guard captured >= 0, captured <= 0x40000, offset + captured <= data.count else { break }
            if capture.packets.count >= maxPackets {
                capture.truncatedCount += 1
            } else {
                let time = seconds + fraction / (nanoseconds ? 1e9 : 1e6)
                capture.packets.append(summarize(index: capture.packets.count + 1, time: time, length: original,
                                                 bytes: data.subdata(in: offset..<offset + captured), linkType: linkType))
            }
            offset += captured
        }
        return capture
    }

    // MARK: - pcapng

    private static func parsePcapng(_ data: Data) throws -> Capture {
        var capture = Capture()
        var littleEndian = true
        var interfaces: [(linkType: Int, unitsPerSecond: Double)] = []
        var offset = 0
        while offset + 12 <= data.count {
            if offset == 0 || data.u32(offset, littleEndian: true) == 0x0A0D0D0A {
                // section header: its byte-order magic says how the rest is written
                guard offset + 12 <= data.count else { break }
                let order = data.u32(offset + 8, littleEndian: true)
                if order == 0x1A2B3C4D { littleEndian = true } else if order == 0x4D3C2B1A { littleEndian = false } else { throw ReadError.notACapture }
                interfaces = []
            }
            let type = data.u32(offset, littleEndian: littleEndian)
            let total = Int(data.u32(offset + 4, littleEndian: littleEndian))
            guard total >= 12, total % 4 == 0, offset + total <= data.count else { break }
            let body = offset + 8
            switch type {
            case 1 where total >= 20:
                let link = Int(data.u16(body, littleEndian: littleEndian))
                interfaces.append((link, optionResolution(data, from: body + 8, to: offset + total - 4, littleEndian: littleEndian)))
            case 6 where total >= 32:
                let id = Int(data.u32(body, littleEndian: littleEndian))
                let high = UInt64(data.u32(body + 4, littleEndian: littleEndian))
                let low = UInt64(data.u32(body + 8, littleEndian: littleEndian))
                let captured = Int(data.u32(body + 12, littleEndian: littleEndian))
                let original = Int(data.u32(body + 16, littleEndian: littleEndian))
                let start = body + 20
                guard id < interfaces.count, captured >= 0, start + captured <= offset + total - 4 else { break }
                let iface = interfaces[id]
                guard [linkEthernet, linkNull, linkRaw].contains(iface.linkType) else { break }
                if capture.packets.count >= maxPackets {
                    capture.truncatedCount += 1
                } else {
                    let time = Double((high << 32) | low) / iface.unitsPerSecond
                    capture.packets.append(summarize(index: capture.packets.count + 1, time: time, length: original,
                                                     bytes: data.subdata(in: start..<start + captured), linkType: iface.linkType))
                }
            default: break
            }
            offset += total
        }
        if capture.packets.isEmpty, interfaces.contains(where: { ![linkEthernet, linkNull, linkRaw].contains($0.linkType) }) {
            throw ReadError.unsupportedLinkType(interfaces.first?.linkType ?? -1)
        }
        return capture
    }

    /// The interface's `if_tsresol` option: timestamp units per second (microseconds by default).
    private static func optionResolution(_ data: Data, from start: Int, to end: Int, littleEndian: Bool) -> Double {
        var offset = start
        while offset + 4 <= end {
            let code = data.u16(offset, littleEndian: littleEndian)
            let length = Int(data.u16(offset + 2, littleEndian: littleEndian))
            if code == 0 { break }
            if code == 9, length >= 1, offset + 4 < end {
                let value = data[data.startIndex + offset + 4]
                let exponent = Double(value & 0x7F)
                return value & 0x80 != 0 ? pow(2, exponent) : pow(10, exponent)
            }
            offset += 4 + (length + 3) / 4 * 4
        }
        return 1e6
    }

    // MARK: - Dissection

    static func summarize(index: Int, time: Double, length: Int, bytes: Data, linkType: Int) -> CapturedPacket {
        func packet(_ source: String, _ destination: String, _ proto: String, _ info: String) -> CapturedPacket {
            CapturedPacket(id: index, timestamp: time, length: length, source: source, destination: destination,
                           proto: proto, info: info, bytes: bytes)
        }
        switch linkType {
        case linkEthernet:
            guard bytes.count >= 14 else { return packet("", "", "Ethernet", "Truncated frame") }
            let destination = mac(bytes, 0), source = mac(bytes, 6)
            var type = Int(bytes.u16(12, littleEndian: false))
            var payload = 14
            if type == 0x8100, bytes.count >= 18 {   // 802.1Q VLAN tag
                type = Int(bytes.u16(16, littleEndian: false))
                payload = 18
            }
            switch type {
            case 0x0800: return network4(bytes, at: payload, fallback: (source, destination), packet: packet)
            case 0x86DD: return network6(bytes, at: payload, packet: packet)
            case 0x0806: return arp(bytes, at: payload, source: source, destination: destination, packet: packet)
            default: return packet(source, destination, String(format: "0x%04X", type), "EtherType 0x\(String(type, radix: 16, uppercase: true))")
            }
        case linkNull:
            guard bytes.count > 4 else { return packet("", "", "Loopback", "Truncated") }
            let family = bytes.u32(0, littleEndian: true)
            return family == 2 ? network4(bytes, at: 4, fallback: ("", ""), packet: packet) : network6(bytes, at: 4, packet: packet)
        default:
            let version = bytes.first.map { $0 >> 4 }
            return version == 6 ? network6(bytes, at: 0, packet: packet) : network4(bytes, at: 0, fallback: ("", ""), packet: packet)
        }
    }

    private typealias Make = (String, String, String, String) -> CapturedPacket

    private static func arp(_ b: Data, at o: Int, source: String, destination: String, packet: Make) -> CapturedPacket {
        guard b.count >= o + 28 else { return packet(source, destination, "ARP", "Truncated") }
        let op = b.u16(o + 6, littleEndian: false)
        let senderIP = ipv4(b, o + 14), targetIP = ipv4(b, o + 24)
        let info = op == 1 ? "Who has \(targetIP)? Tell \(senderIP)" : "\(senderIP) is at \(mac(b, o + 8))"
        return packet(source, destination, "ARP", info)
    }

    private static func network4(_ b: Data, at o: Int, fallback: (String, String), packet: Make) -> CapturedPacket {
        guard b.count >= o + 20, b[b.startIndex + o] >> 4 == 4 else { return packet(fallback.0, fallback.1, "IPv4", "Truncated") }
        let headerLength = Int(b[b.startIndex + o] & 0x0F) * 4
        let proto = Int(b[b.startIndex + o + 9])
        let source = ipv4(b, o + 12), destination = ipv4(b, o + 16)
        let fragmentField = b.u16(o + 6, littleEndian: false)
        let isLaterFragment = fragmentField & 0x1FFF != 0
        guard headerLength >= 20, b.count >= o + headerLength, !isLaterFragment else {
            return packet(source, destination, "IPv4", "Fragment")
        }
        return transport(b, at: o + headerLength, proto: proto, source: source, destination: destination, packet: packet)
    }

    private static func network6(_ b: Data, at o: Int, packet: Make) -> CapturedPacket {
        guard b.count >= o + 40, b[b.startIndex + o] >> 4 == 6 else { return packet("", "", "IPv6", "Truncated") }
        let next = Int(b[b.startIndex + o + 6])
        let source = ipv6(b, o + 8), destination = ipv6(b, o + 24)
        return transport(b, at: o + 40, proto: next, source: source, destination: destination, packet: packet)
    }

    private static func transport(_ b: Data, at o: Int, proto: Int, source: String, destination: String, packet: Make) -> CapturedPacket {
        switch proto {
        case 6:
            guard b.count >= o + 14 else { return packet(source, destination, "TCP", "Truncated") }
            let sp = Int(b.u16(o, littleEndian: false)), dp = Int(b.u16(o + 2, littleEndian: false))
            let flags = b[b.startIndex + o + 13]
            let names = [(0x02, "SYN"), (0x10, "ACK"), (0x01, "FIN"), (0x04, "RST"), (0x08, "PSH"), (0x20, "URG")]
                .filter { Int(flags) & $0.0 != 0 }.map(\.1)
            let dataOffset = Int(b[b.startIndex + o + 12] >> 4) * 4
            let payload = max(0, b.count - o - dataOffset)
            let label = serviceName(sp) ?? serviceName(dp)
            var info = "\(sp) → \(dp) [\(names.joined(separator: ", "))]"
            if payload > 0 { info += " \(payload) bytes" }
            if let hint = httpHint(b, at: o + dataOffset) { info += " · \(hint)" }
            return packet(source, destination, label == "HTTP" || label == "HTTPS" ? "TCP/\(label!)" : "TCP", info)
        case 17:
            guard b.count >= o + 8 else { return packet(source, destination, "UDP", "Truncated") }
            let sp = Int(b.u16(o, littleEndian: false)), dp = Int(b.u16(o + 2, littleEndian: false))
            if sp == 53 || dp == 53, let dns = dnsInfo(b, at: o + 8) {
                return packet(source, destination, "DNS", dns)
            }
            if sp == 67 || sp == 68 || dp == 67 || dp == 68 {
                return packet(source, destination, "DHCP", "\(sp) → \(dp)")
            }
            return packet(source, destination, "UDP", "\(sp) → \(dp) \(max(0, b.count - o - 8)) bytes")
        case 1:
            guard b.count >= o + 2 else { return packet(source, destination, "ICMP", "Truncated") }
            let type = b[b.startIndex + o], code = b[b.startIndex + o + 1]
            let names: [UInt8: String] = [0: "Echo reply", 3: "Destination unreachable", 8: "Echo request", 11: "Time exceeded"]
            return packet(source, destination, "ICMP", names[type] ?? "Type \(type), code \(code)")
        case 58:
            guard b.count >= o + 1 else { return packet(source, destination, "ICMPv6", "Truncated") }
            let names: [UInt8: String] = [128: "Echo request", 129: "Echo reply", 133: "Router solicitation", 134: "Router advertisement",
                                          135: "Neighbor solicitation", 136: "Neighbor advertisement"]
            return packet(source, destination, "ICMPv6", names[b[b.startIndex + o]] ?? "Type \(b[b.startIndex + o])")
        default:
            return packet(source, destination, "IP \(proto)", "Protocol \(proto)")
        }
    }

    private static func serviceName(_ port: Int) -> String? {
        switch port {
        case 80, 8080: "HTTP"
        case 443: "HTTPS"
        case 22: "SSH"
        case 21: "FTP"
        case 25: "SMTP"
        case 445: "SMB"
        case 3389: "RDP"
        default: nil
        }
    }

    /// "GET /index.html" or "HTTP/1.1 200 OK" from the start of a plain-text request or reply.
    private static func httpHint(_ b: Data, at o: Int) -> String? {
        guard o >= 0, b.count - o >= 5 else { return nil }
        let head = b.subdata(in: (b.startIndex + o)..<(b.startIndex + min(b.count, o + 80)))
        guard let line = String(data: head, encoding: .ascii)?.split(whereSeparator: \.isNewline).first.map(String.init) else { return nil }
        let starts = ["GET ", "POST ", "PUT ", "HEAD ", "DELETE ", "OPTIONS ", "HTTP/1."]
        return starts.contains { line.hasPrefix($0) } ? String(line.prefix(60)) : nil
    }

    private static func dnsInfo(_ b: Data, at o: Int) -> String? {
        guard b.count >= o + 12 else { return nil }
        let flags = b.u16(o + 2, littleEndian: false)
        let questions = b.u16(o + 4, littleEndian: false)
        let isResponse = flags & 0x8000 != 0
        var name = ""
        var p = o + 12
        guard questions > 0 else { return isResponse ? "Response" : "Query" }
        while p < b.count, name.count < 253 {
            let length = Int(b[b.startIndex + p])
            if length == 0 || length >= 0xC0 { break }
            guard p + 1 + length <= b.count else { return nil }
            let label = String(decoding: b.subdata(in: (b.startIndex + p + 1)..<(b.startIndex + p + 1 + length)), as: UTF8.self)
            name += (name.isEmpty ? "" : ".") + label
            p += 1 + length
        }
        let rcode = flags & 0xF
        return "\(isResponse ? "Response" : "Query") \(name)" + (isResponse && rcode != 0 ? " (error \(rcode))" : "")
    }

    private static func mac(_ b: Data, _ o: Int) -> String {
        (0..<6).map { String(format: "%02x", b[b.startIndex + o + $0]) }.joined(separator: ":")
    }

    private static func ipv4(_ b: Data, _ o: Int) -> String {
        (0..<4).map { String(b[b.startIndex + o + $0]) }.joined(separator: ".")
    }

    private static func ipv6(_ b: Data, _ o: Int) -> String {
        var address = in6_addr()
        withUnsafeMutableBytes(of: &address) { raw in
            for i in 0..<16 { raw[i] = b[b.startIndex + o + i] }
        }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        return inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count)).map { String(cString: $0) } ?? ""
    }
}

private extension Data {
    func u16(_ offset: Int, littleEndian: Bool) -> UInt16 {
        guard offset >= 0, offset + 2 <= count else { return 0 }
        let a = UInt16(self[startIndex + offset]), b = UInt16(self[startIndex + offset + 1])
        return littleEndian ? b << 8 | a : a << 8 | b
    }

    func u32(_ offset: Int, littleEndian: Bool) -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { return 0 }
        let bytes = (0..<4).map { UInt32(self[startIndex + offset + $0]) }
        return littleEndian ? bytes[3] << 24 | bytes[2] << 16 | bytes[1] << 8 | bytes[0]
                            : bytes[0] << 24 | bytes[1] << 16 | bytes[2] << 8 | bytes[3]
    }
}

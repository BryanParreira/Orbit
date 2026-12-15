import Foundation
import Testing
@testable import Orbit

/// The capture reader: classic pcap and pcapng, a file still being written, and hostile input.
@Suite
struct PcapTests {
    private func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)] }
    private func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
    private func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }

    private func ethernet(type: UInt16, payload: [UInt8]) -> [UInt8] {
        [0xAA, 0xBB, 0xCC, 0x00, 0x00, 0x01] + [0x02, 0x00, 0x00, 0x00, 0x00, 0x02] + be16(type) + payload
    }

    private func ipv4(proto: UInt8, payload: [UInt8]) -> [UInt8] {
        let total = UInt16(20 + payload.count)
        return [0x45, 0, UInt8(total >> 8), UInt8(total & 0xFF), 0, 0, 0, 0, 64, proto, 0, 0, 10, 77, 1, 2, 10, 77, 1, 3] + payload
    }

    private var tcpSyn: [UInt8] {
        ethernet(type: 0x0800, payload: ipv4(proto: 6, payload: be16(51000) + be16(80) + [0, 0, 0, 1, 0, 0, 0, 0, 0x50, 0x02, 0xFF, 0xFF, 0, 0, 0, 0]))
    }

    private var dnsQuery: [UInt8] {
        let name: [UInt8] = [7] + Array("example".utf8) + [3] + Array("com".utf8) + [0]
        let dns: [UInt8] = [0x12, 0x34, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0] + name + [0, 1, 0, 1]
        return ethernet(type: 0x0800, payload: ipv4(proto: 17, payload: be16(40000) + be16(53) + be16(UInt16(8 + dns.count)) + [0, 0] + dns))
    }

    private var arpRequest: [UInt8] {
        let body: [UInt8] = [0, 1, 8, 0, 6, 4, 0, 1] + [0x02, 0, 0, 0, 0, 2] + [10, 77, 1, 3] + [0, 0, 0, 0, 0, 0] + [10, 77, 1, 2]
        return ethernet(type: 0x0806, payload: body)
    }

    private func pcap(_ frames: [[UInt8]]) -> Data {
        var bytes = le32(0xA1B2C3D4) + le16(2) + le16(4) + le32(0) + le32(0) + le32(65535) + le32(1)
        for (i, frame) in frames.enumerated() {
            bytes += le32(1_700_000_000 + UInt32(i)) + le32(500_000) + le32(UInt32(frame.count)) + le32(UInt32(frame.count)) + frame
        }
        return Data(bytes)
    }

    @Test func summarizesCommonProtocols() throws {
        let capture = try PcapReader.parse(pcap([tcpSyn, dnsQuery, arpRequest]))
        #expect(capture.packets.count == 3)
        let tcp = capture.packets[0]
        #expect(tcp.source == "10.77.1.2" && tcp.destination == "10.77.1.3")
        #expect(tcp.proto.hasPrefix("TCP"))
        #expect(tcp.info.contains("51000 → 80") && tcp.info.contains("SYN"))
        #expect(capture.packets[1].proto == "DNS")
        #expect(capture.packets[1].info == "Query example.com")
        #expect(capture.packets[2].proto == "ARP")
        #expect(capture.packets[2].info == "Who has 10.77.1.2? Tell 10.77.1.3")
        #expect(abs(capture.packets[0].timestamp - 1_700_000_000.5) < 0.001)
    }

    @Test func ignoresAPacketStillBeingWritten() throws {
        var data = pcap([tcpSyn, dnsQuery])
        data.removeLast(10)
        let capture = try PcapReader.parse(data)
        #expect(capture.packets.count == 1)
    }

    @Test func rejectsFilesThatAreNotCaptures() {
        #expect(throws: PcapReader.ReadError.self) { try PcapReader.parse(Data("hello world, not a capture".utf8)) }
        #expect(throws: PcapReader.ReadError.self) { try PcapReader.parse(Data()) }
    }

    @Test func hostileLengthsDoNotCrash() throws {
        // a record claiming 4 GiB, a short IPv4 header, a DNS name that runs off the end
        var bytes = Array(pcap([]))
        bytes += le32(1) + le32(0) + le32(0xFFFF_FFF0) + le32(0xFFFF_FFF0)
        #expect(try PcapReader.parse(Data(bytes)).packets.isEmpty)
        let shortIP = ethernet(type: 0x0800, payload: [0x45, 0, 0, 20])
        let badDNS = ethernet(type: 0x0800, payload: ipv4(proto: 17, payload: be16(1) + be16(53) + be16(30) + [0, 0] + [0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 60, 65]))
        let capture = try PcapReader.parse(pcap([shortIP, badDNS, [1, 2, 3]]))
        #expect(capture.packets.count == 3)
    }

    @Test func readsPcapng() throws {
        func block(_ type: UInt32, _ body: [UInt8]) -> [UInt8] {
            var padded = body
            while padded.count % 4 != 0 { padded.append(0) }
            let total = UInt32(12 + padded.count)
            return le32(type) + le32(total) + padded + le32(total)
        }
        let shb = block(0x0A0D0D0A, le32(0x1A2B3C4D) + le16(1) + le16(0) + [UInt8](repeating: 0xFF, count: 8))
        let idb = block(1, le16(1) + le16(0) + le32(65535))
        let frame = tcpSyn
        let micros: UInt64 = 1_700_000_000_250_000
        let epb = block(6, le32(0) + le32(UInt32(micros >> 32)) + le32(UInt32(micros & 0xFFFF_FFFF)) + le32(UInt32(frame.count)) + le32(UInt32(frame.count)) + frame)
        let capture = try PcapReader.parse(Data(shb + idb + epb))
        #expect(capture.packets.count == 1)
        #expect(abs(capture.packets[0].timestamp - 1_700_000_000.25) < 0.001)
        #expect(capture.packets[0].info.contains("SYN"))
    }
}

/// Lab captures and templates.
@Suite(.serialized)
@MainActor
final class LabCaptureTests {
    @Test func qemuRecordsATrafficFileOnlyWhenAsked() {
        var config = VMConfiguration(name: "N", engine: .qemu, guestOS: .linux, architecture: .arm64, cpuCount: 2, memoryMiB: 2048)
        config.network.mode = .lab
        let bundle = VMBundle(url: FileManager.default.temporaryDirectory.appendingPathComponent("cap-test.orbitvm"))
        var builder = QEMUArgumentBuilder(config: config, bundle: bundle, qmpSocket: "/tmp/q", dataDirectory: URL(fileURLWithPath: "/share"))
        #expect(!builder.build().contains { $0.contains("filter-dump") })
        builder.capturePath = "/tmp/a,b.pcap"
        let object = builder.build().first { $0.hasPrefix("filter-dump") }
        #expect(object == "filter-dump,id=orbitcap,netdev=net0,file=/tmp/a,,b.pcap", "a comma in the path is doubled, not read as an option")
    }

    @Test func onlyRealInterfacesAndSafeCommandsAreUsed() {
        #expect(PacketCapture.isValidInterface("bridge100"))
        #expect(!PacketCapture.isValidInterface("bridge100; rm -rf ~"))
        #expect(!PacketCapture.isValidInterface("-w"))
        #expect(PacketCapture.shellQuote("it's") == "'it'\\''s'")
        let args = PacketCapture.arguments(interface: "bridge100", file: URL(fileURLWithPath: "/tmp/x y.pcap"), seconds: 30, dropPrivilegesTo: "me")
        #expect(args.starts(with: ["-i", "bridge100", "-n", "-U"]))
        #expect(args.suffix(2) == ["-w", "/tmp/x y.pcap"])
    }

    @Test func labWithoutARunningNetworkExplainsWhy() async {
        let capture = PacketCapture.shared
        await capture.startHostCapture(lab: UUID(), seconds: 60, elevated: false)
        #expect(capture.lastError?.contains("isn't up") == true)
        #expect(!capture.isCapturing)
    }

    @Test func templateFillsRolesAndLeavesTheOriginalAlone() async throws {
        let library = VMLibrary.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-labtpl-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bundle = try library.makeBundle(named: "Base-\(UUID().uuidString.prefix(6))", in: folder)
        try DiskImageService.createSparseRaw(at: bundle.url.appendingPathComponent("Disk-1.img"), bytes: 8 << 20)
        var config = VMConfiguration(name: "Base \(UUID().uuidString.prefix(4))", engine: .apple, guestOS: .linux, cpuCount: 2, memoryMiB: 2048)
        config.disks = [DiskConfiguration(path: "Disk-1.img", sizeGiB: 1)]
        let base = try library.register(bundle: bundle, config: config)
        defer { library.forgetUnreachable(base.bundle.url) }

        let store = LabStore(url: folder.appendingPathComponent("labs.json"))
        let template = try #require(LabTemplate.template(id: "attack-target"))
        let lab = try await store.create(from: template, named: "Range", sources: ["Attacker": .clone(of: base), "Target": .existing(base)], library: library)
        let members = store.members(of: lab.id, in: library)
        defer { for vm in members where vm.id != base.id { library.forgetUnreachable(vm.bundle.url); try? FileManager.default.removeItem(at: vm.bundle.url) } }
        #expect(members.count == 2)
        #expect(Set(members.compactMap(\.config.network.labRole)) == ["Attacker", "Target"])
        #expect(members.first { $0.config.network.labRole == "Target" }?.id == base.id)
        let attacker = try #require(members.first { $0.config.network.labRole == "Attacker" })
        #expect(attacker.id != base.id)
        #expect(attacker.config.network.mode == .lab)
        #expect(store.lab(with: lab.id)?.templateID == "attack-target")
        #expect(store.lab(with: lab.id)?.notes.contains("Attacker: Runs the tools.") == true)

        store.remove(base)
        #expect(base.config.network.labRole == nil)
    }
}

struct ContainerLogTests {
    @Test func logArgumentsAreBoundedAndNeverReadAsOptions() {
        #expect(ContainerService.logArguments(id: "web", lines: 100, boot: false) == ["logs", "-n", "100", "web"])
        #expect(ContainerService.logArguments(id: "web", lines: 99999, boot: true) == ["logs", "--boot", "-n", "5000", "web"])
        #expect(ContainerService.logArguments(id: "--follow", lines: 10, boot: false) == nil)
        #expect(ContainerService.logArguments(id: "a b", lines: 10, boot: false) == nil)
    }
}

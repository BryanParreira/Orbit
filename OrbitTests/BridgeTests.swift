import Foundation
import Testing
@testable import Orbit

struct BridgeTests {
    private func arguments(_ change: (inout VMConfiguration) -> Void) -> [String] {
        var config = VMConfiguration(name: "B", engine: .qemu, guestOS: .linux, architecture: .arm64, cpuCount: 2, memoryMiB: 2048)
        change(&config)
        return QEMUArgumentBuilder(config: config, bundle: VMBundle(url: URL(fileURLWithPath: "/tmp/b.orbitvm")), qmpSocket: "/tmp/q", dataDirectory: URL(fileURLWithPath: "/share")).build()
    }

    @Test func bridgedMachinesUseTheHelpersWireAndNothingElse() {
        let args = arguments {
            $0.network.mode = .bridged
            $0.network.portForwards = [PortForward(hostPort: 2222, guestPort: 22)]
        }
        #expect(args.contains("dgram,id=net0,local.type=fd,local.str=0"))
        #expect(!args.contains { $0.contains("user,id=net0") || $0.contains("hostfwd") || $0.contains("vmnet") })
        #expect(args.contains { $0.hasPrefix("virtio-net-pci,netdev=net0,mac=") })
    }

    @Test func otherModesStayAsTheyWere() {
        #expect(arguments { $0.network.mode = .nat }.contains("user,id=net0"))
        #expect(arguments { $0.network.mode = .hostOnly }.contains("user,id=net0,restrict=on"))
        #expect(arguments { $0.network.mode = .lab }.contains("user,id=net0,restrict=on"))
    }

    @Test func theInterfaceIsChosenOrTheOneInUse() throws {
        let all = ["en1", "en0", "bridge0"]
        #expect(try NetworkBridge.interface(chosen: "en1", available: all, online: "en0") == "en1")
        #expect(try NetworkBridge.interface(chosen: nil, available: all, online: "en0") == "en0")
        // online through a VPN: not an interface that can be bridged
        #expect(try NetworkBridge.interface(chosen: nil, available: all, online: "utun4") == "en1")
        #expect(throws: NetworkBridge.Failure.self) { try NetworkBridge.interface(chosen: "en7", available: all, online: "en0") }
        #expect(throws: NetworkBridge.Failure.self) { try NetworkBridge.interface(chosen: nil, available: [], online: nil) }
        for bad in ["", "en", "0", "en0,x=y", "en0\nen1", "../en0", "EN0"] { #expect(!NetworkBridge.isValidInterface(bad)) }
    }

    @Test func theHelperIsCheckedAfterItIsCopiedAndBeforeItIsUsed() throws {
        let script = NetworkBridge.installScript(tool: "/Apps/It's Orbit.app/tool", team: "ABCDE12345")
        let copy = try #require(script.range(of: "/bin/cp '/Apps/It'\\''s Orbit.app/tool'"))
        let check = try #require(script.range(of: "codesign --verify --strict -R"))
        let use = try #require(script.range(of: "/bin/mv -f"))
        #expect(copy.lowerBound < check.lowerBound && check.lowerBound < use.lowerBound)
        #expect(script.contains("certificate leaf[subject.OU] = \"ABCDE12345\""))
        // the shell accepts it
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-n", "-c", script]
        try shell.run()
        shell.waitUntilExit()
        #expect(shell.terminationStatus == 0)
    }

    /// The same text must arrive at the shell after AppleScript has read it.
    @Test func appleScriptPassesTheCommandUnchanged() throws {
        let command = "printf %s 'a \"b\" \\ c'\nprintf %s 'It'\\''s'"
        let script = NetworkBridge.appleScript(command, prompt: "Say \"yes\"")
            .replacingOccurrences(of: " with prompt \"Say \\\"yes\\\"\" with administrator privileges", with: "")
        let run = Process()
        run.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        run.arguments = ["-e", script]
        let out = Pipe()
        run.standardOutput = out
        try run.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(text == "a \"b\" \\ cIt's\n")
    }

    @Test func onlyTheRightVersionCountsAsInstalled() {
        let plist = NetworkBridge.launchdPlist()
        #expect(NetworkBridge.installedVersion(plist: plist, toolExists: true) == NetworkBridge.version)
        #expect(NetworkBridge.installedVersion(plist: plist, toolExists: false) == nil)
        #expect(NetworkBridge.installedVersion(plist: nil, toolExists: true) == nil)
        #expect(NetworkBridge.installedVersion(plist: Data("x".utf8), toolExists: true) == nil)
    }

    @Test func warnsOnlyOnTheMacOSWithTheReportedFault() {
        #expect(NetworkBridge.shouldUpdateFirst(.init(majorVersion: 27, minorVersion: 0, patchVersion: 1)))
        #expect(!NetworkBridge.shouldUpdateFirst(.init(majorVersion: 27, minorVersion: 3, patchVersion: 1)))
        #expect(!NetworkBridge.shouldUpdateFirst(.init(majorVersion: 26, minorVersion: 0, patchVersion: 0)))
    }

    // MARK: - Talking to a pretend helper

    /// Answers one connection the way `hand_over` in OrbitBridge/main.c does.
    private func pretendHelper(_ path: String, answer: @escaping @Sendable (Int32, String) -> Void) throws {
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(bound == 0 && listen(listener, 1) == 0)
        Thread.detachNewThread {
            let client = accept(listener, nil, nil)
            Darwin.close(listener)
            var line = [UInt8](repeating: 0, count: 64)
            let n = recv(client, &line, line.count, 0)
            answer(client, String(decoding: line.prefix(max(0, n)), as: UTF8.self))
        }
    }

    private func socketPath() -> String { "/tmp/orbit-\(UUID().uuidString.prefix(8)).sock" }

    @Test func theWireCarriesFramesBothWaysAndEndsWithTheConnection() throws {
        let path = socketPath()
        defer { unlink(path) }
        var pair: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_DGRAM, 0, &pair) == 0)
        let guest = pair[1]
        let gone = DispatchSemaphore(value: 0)
        try pretendHelper(path) { client, line in
            guard line == "en0\n" else { Darwin.close(client); return }
            var text = Array("ok\n".utf8)
            var space: [UInt32] = [UInt32(MemoryLayout<cmsghdr>.size + 4), UInt32(bitPattern: SOL_SOCKET), UInt32(bitPattern: SCM_RIGHTS), UInt32(bitPattern: guest)]
            text.withUnsafeMutableBytes { t in
                space.withUnsafeMutableBytes { s in
                    var iov = iovec(iov_base: t.baseAddress, iov_len: t.count)
                    withUnsafeMutablePointer(to: &iov) { i in
                        var message = msghdr()
                        message.msg_iov = i
                        message.msg_iovlen = 1
                        message.msg_control = s.baseAddress
                        message.msg_controllen = socklen_t(s.count)
                        _ = sendmsg(client, &message, 0)
                    }
                }
            }
            Darwin.close(guest)
            var byte: UInt8 = 0
            if recv(client, &byte, 1, 0) == 0 { gone.signal() }   // Orbit hung up
            Darwin.close(client)
        }
        let connection = try BridgeConnection(socketPath: path, interface: "en0")
        #expect(connection.wire >= 0)
        var frame = [UInt8](repeating: 7, count: 1514)
        #expect(send(connection.wire, frame, frame.count, 0) == 1514)
        #expect(recv(pair[0], &frame, frame.count, 0) == 1514)
        #expect(send(pair[0], [1, 2, 3], 3, 0) == 3)
        #expect(recv(connection.wire, &frame, frame.count, 0) == 3)
        connection.close()
        #expect(gone.wait(timeout: .now() + 5) == .success)
        Darwin.close(pair[0])
    }

    @Test func aRefusalIsShownInTheHelpersWords() throws {
        let path = socketPath()
        defer { unlink(path) }
        try pretendHelper(path) { client, _ in
            _ = send(client, "Too many bridged machines.\n", 27, 0)
            Darwin.close(client)
        }
        do {
            _ = try BridgeConnection(socketPath: path, interface: "en0")
            Issue.record("a refusal must throw")
        } catch {
            #expect(error.localizedDescription == "Too many bridged machines.")
        }
    }

    @Test func aMissingHelperIsAClearError() {
        #expect(throws: NetworkBridge.Failure.self) { try BridgeConnection(socketPath: "/tmp/orbit-nobody.sock", interface: "en0") }
    }
}

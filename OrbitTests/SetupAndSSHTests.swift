import XCTest
@testable import Orbit

final class SetupAndSSHTests: XCTestCase {
    // Reference vector from the SHA-crypt specification
    func testSHA512CryptMatchesReference() {
        XCTAssertEqual(UnattendedSetup.sha512Crypt(password: "Hello world!", salt: "saltstring"),
                       "$6$saltstring$svn8UoSVapNtMuq1ukKS4tPQd8iKwSMHWjl/O817G3uBnIFNjnQJuesI68u4OTLiBFdcbYEdFCoEOfaS35inz1")
    }

    func testUsernameRules() {
        XCTAssertTrue(UnattendedSetup.isValidUsername("bryan"))
        XCTAssertFalse(UnattendedSetup.isValidUsername("Bryan"))
        XCTAssertFalse(UnattendedSetup.isValidUsername("root"))
        XCTAssertFalse(UnattendedSetup.isValidUsername("a b"))
        XCTAssertFalse(UnattendedSetup.isValidUsername("x;rm"))
    }

    func testHostnameIsSanitized() {
        XCTAssertEqual(UnattendedSetup.sanitizedHostname("My Dev VM!"), "my-dev-vm")
        XCTAssertEqual(UnattendedSetup.sanitizedHostname("!!!"), "orbit")
    }

    func testTemplatesThatSupportAnswerDiscs() {
        XCTAssertEqual(UnattendedSetup.kind(forTemplate: "ubuntu-server"), .ubuntuAutoinstall)
        XCTAssertEqual(UnattendedSetup.kind(forTemplate: "rocky"), .kickstart)
        XCTAssertNil(UnattendedSetup.kind(forTemplate: "debian"))
        XCTAssertNil(UnattendedSetup.kind(forTemplate: "windows-arm"))
    }

    func testAnswerFilesCarryTheAccount() {
        let key = "ssh-ed25519 AAAAC3Nza test@mac"
        let setup = UnattendedSetup(username: "dev", password: "pw", hostname: "Box", publicKey: key)
        let ubuntu = setup.ubuntuUserData(hash: "$6$x$y")
        XCTAssertTrue(ubuntu.hasPrefix("#cloud-config\nautoinstall:"))
        XCTAssertTrue(ubuntu.contains("username: dev"))
        XCTAssertTrue(ubuntu.contains("hostname: box"))
        XCTAssertTrue(ubuntu.contains("- \"\(key)\""))
        XCTAssertTrue(ubuntu.contains("password: \"$6$x$y\""))
        let ks = setup.kickstart(hash: "$6$x$y")
        XCTAssertTrue(ks.contains("user --name=dev --groups=wheel --iscrypted --password=$6$x$y"))
        XCTAssertTrue(ks.contains("sshkey --username=dev \"\(key)\""))
        XCTAssertFalse(ks.contains("pw\n"))
    }

    func testPublicKeyValidationRejectsInjection() {
        XCTAssertTrue(SSHAccess.isValidPublicKey("ssh-ed25519 AAAA comment"))
        XCTAssertFalse(SSHAccess.isValidPublicKey("ssh-ed25519 AAAA\"\nruncmd: x"))
        XCTAssertFalse(SSHAccess.isValidPublicKey("not a key"))
    }

    func testSSHCommandAndQuoting() {
        let args = SSHAccess.arguments(user: "dev", target: .init(host: "192.168.64.5", port: 22), keyPath: "/Users/me/my key",
                                       knownHosts: URL(fileURLWithPath: "/tmp/a b/known"), alias: "ID")
        XCTAssertEqual(args.last, "dev@192.168.64.5")
        XCTAssertTrue(args.contains("-i"))
        let script = SSHAccess.script(for: args)
        XCTAssertTrue(script.contains("'/Users/me/my key'"))
        XCTAssertTrue(script.contains("'UserKnownHostsFile=/tmp/a b/known'"))
        XCTAssertEqual(SSHAccess.shellQuote("it's"), "'it'\\''s'")
    }

    func testSSHTargetChoice() {
        XCTAssertEqual(SSHAccess.target(engine: .apple, guestIP: "192.168.64.5", portForwards: []), .init(host: "192.168.64.5", port: 22))
        XCTAssertEqual(SSHAccess.target(engine: .qemu, guestIP: "10.0.2.15", portForwards: [PortForward(hostPort: 2222, guestPort: 22)]),
                       .init(host: "127.0.0.1", port: 2222))
        XCTAssertNil(SSHAccess.target(engine: .apple, guestIP: nil, portForwards: []))
        XCTAssertNil(SSHAccess.target(engine: .apple, guestIP: "1.2.3.4; rm", portForwards: []))
        XCTAssertTrue(SSHAccess.isValidUser("dev.user-1"))
        XCTAssertFalse(SSHAccess.isValidUser("-oProxyCommand=x"))
    }

    func testOrbitURLParsing() {
        XCTAssertEqual(OrbitURL.parse(URL(string: "orbit://start/Dev%20VM")!), .init(action: .start, machine: "Dev VM"))
        XCTAssertEqual(OrbitURL.parse(URL(string: "orbit://ssh/dev")!)?.action, .ssh)
        XCTAssertNil(OrbitURL.parse(URL(string: "orbit://delete/dev")!))
        XCTAssertNil(OrbitURL.parse(URL(string: "orbit://start")!))
        XCTAssertNil(OrbitURL.parse(URL(string: "https://start/dev")!))
    }

    func testAnswerDiscHasLabelAndFiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-test-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let disc = try await UnattendedSetup.buildDisc(files: ["user-data": "#cloud-config\n", "meta-data": "instance-id: x\n"],
                                                       kind: .ubuntuAutoinstall, in: dir)
        let data = try Data(contentsOf: disc)
        XCTAssertGreaterThan(data.count, 32768 + 2048)
        let label = String(decoding: data[(32768 + 40)..<(32768 + 72)], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        XCTAssertEqual(label, "CIDATA")
        XCTAssertTrue(disc.lastPathComponent == UnattendedSetup.discName)
    }

    func testConfigurationRoundTripKeepsSSHFields() throws {
        var config = VMConfiguration(name: "x", engine: .apple, guestOS: .linux, cpuCount: 2, memoryMiB: 2048)
        config.sshUser = "dev"
        config.sshKeyPath = "~/.ssh/id_ed25519"
        let decoded = try JSONDecoder().decode(VMConfiguration.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded.sshUser, "dev")
        XCTAssertEqual(decoded.sshKeyPath, "~/.ssh/id_ed25519")
    }

    // MARK: - Command-line tool

    @MainActor
    func testMachineIndexFormat() {
        let row = MachineIndex.Row(id: "ID1", name: "A\tB", state: "running", ip: "1.2.3.4", user: "dev", keyPath: "", sshHost: "1.2.3.4", sshPort: "22")
        XCTAssertEqual(MachineIndex.render([row]), "ID1\tA B\trunning\t1.2.3.4\tdev\t\t1.2.3.4\t22\n")
        XCTAssertEqual(MachineIndex.render([]), "")
    }

    private func orbitCLI(_ args: [String], index: String) throws -> (status: Int32, out: String, err: String) {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Scripts/orbit")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-cli-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try index.write(to: dir.appendingPathComponent("m.tsv"), atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = script
        p.arguments = args
        p.environment = ["ORBIT_INDEX": dir.appendingPathComponent("m.tsv").path, "ORBIT_SUPPORT": dir.path, "ORBIT_ASSUME_RUNNING": "1",
                         "HOME": dir.path, "PATH": "/usr/bin:/bin"]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    func testCLIListsAndFindsMachines() throws {
        let index = "A1\tDev VM\trunning\t192.168.64.5\tdev\t\t192.168.64.5\t22\nB2\tDev Two\tstopped\t\t\t\t\t\nC3\tKali Linux\tstopped\t\t\t\t\t\n"
        let list = try orbitCLI(["ls"], index: index)
        XCTAssertEqual(list.status, 0)
        XCTAssertTrue(list.out.contains("Dev VM") && list.out.contains("192.168.64.5") && list.out.contains("Kali Linux"))

        XCTAssertEqual(try orbitCLI(["ip", "dev vm"], index: index).out, "192.168.64.5\n")
        XCTAssertEqual(try orbitCLI(["ip", "a1"], index: index).out, "192.168.64.5\n")

        let ambiguous = try orbitCLI(["ip", "dev"], index: index)
        XCTAssertEqual(ambiguous.status, 1)
        XCTAssertTrue(ambiguous.err.contains("more than one"))

        XCTAssertEqual(try orbitCLI(["ip", "kali"], index: index).status, 1)
        XCTAssertTrue(try orbitCLI(["ssh", "kali"], index: index).err.contains("is stopped"))
        XCTAssertTrue(try orbitCLI(["ip", "nope"], index: index).err.contains("no machine called"))
        XCTAssertEqual(try orbitCLI(["bogus"], index: index).status, 2)
    }

    func testCLIRefusesAnAccountThatLooksLikeAnOption() throws {
        let index = "A1\tEvil\trunning\t192.168.64.5\t-oProxyCommand=touch /tmp/orbit-pwned\t\t192.168.64.5\t22\n"
        let result = try orbitCLI(["ssh", "evil"], index: index)
        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.err.contains("invalid ssh account"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: "/tmp/orbit-pwned"))
    }
}

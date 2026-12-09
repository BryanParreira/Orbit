import Foundation
import Testing
@testable import Orbit

/// Checks for the fixes and features from the December 2026 security and privacy audit.
struct NetworkIsolationTests {
    private func args(_ change: (inout VMConfiguration) -> Void) -> [String] {
        var config = VMConfiguration(name: "N", engine: .qemu, guestOS: .linux, architecture: .arm64, cpuCount: 2, memoryMiB: 2048)
        change(&config)
        let bundle = VMBundle(url: FileManager.default.temporaryDirectory.appendingPathComponent("net-test.orbitvm"))
        return QEMUArgumentBuilder(config: config, bundle: bundle, qmpSocket: "/tmp/q", dataDirectory: URL(fileURLWithPath: "/share")).build()
    }

    @Test func hostOnlyAndLabAreIsolatedInQEMU() {
        for mode in [NetworkMode.hostOnly, .lab] {
            let netdev = args { $0.network.mode = mode }.first { $0.hasPrefix("user,id=net0") }
            #expect(netdev?.contains("restrict=on") == true, "\(mode) must not reach the internet")
        }
        let shared = args { $0.network.mode = .nat }.first { $0.hasPrefix("user,id=net0") }
        #expect(shared?.contains("restrict=on") == false)
    }

    @Test func portForwardsListenOnLoopbackUnlessAllowed() {
        let local = args { $0.network.portForwards = [PortForward(hostPort: 8080, guestPort: 80)] }
        #expect(local.contains { $0.contains("hostfwd=tcp:127.0.0.1:8080-:80") })
        let exposed = args { $0.network.portForwards = [PortForward(hostPort: 8080, guestPort: 80, allowsNetworkAccess: true)] }
        #expect(exposed.contains { $0.contains("hostfwd=tcp::8080-:80") })
    }

    @Test func newFieldsDecodeFromOlderConfigurations() throws {
        let json = #"{"mode":"nat","macAddress":"02:00:00:00:00:01","portForwards":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","isUDP":false,"hostPort":2222,"guestPort":22}]}"#
        let network = try JSONDecoder().decode(NetworkConfiguration.self, from: Data(json.utf8))
        #expect(network.labID == nil)
        #expect(network.randomizeMACOnStart == nil)
        #expect(network.portForwards.first?.isExposedToNetwork == false)
    }

    @Test func labSubnetsStayInOneRangeAndVary() {
        let subnets = VmnetNetworkManager.labSubnets(for: UUID())
        #expect(subnets.count == 8)
        #expect(Set(subnets).count == subnets.count)
        #expect(subnets.allSatisfy { $0.hasPrefix("10.77.") && $0.hasSuffix(".1") })
    }
}

@MainActor
struct ImportHardeningTests {
    @Test func importedPackagesLoseSSHSettingsAndLabs() {
        var config = VMConfiguration(name: "X", engine: .apple, guestOS: .linux, cpuCount: 2, memoryMiB: 2048)
        config.sshUser = "-oProxyCommand=touch /tmp/pwned"
        config.sshKeyPath = "~/.ssh/id_ed25519"
        config.network.mode = .lab
        config.network.labID = UUID()
        PackageValidator.sanitize(&config, imported: true)
        #expect(config.sshUser == nil)
        #expect(config.sshKeyPath == nil)
        #expect(config.network.mode == .none, "keeps its isolation instead of gaining internet")
        #expect(config.network.labID == nil)
    }

    @Test func ownMachinesKeepTheirSSHSettings() {
        var config = VMConfiguration(name: "X", engine: .apple, guestOS: .linux, cpuCount: 2, memoryMiB: 2048)
        config.sshUser = "dev"
        config.sshKeyPath = "~/.ssh/id_ed25519"
        PackageValidator.sanitize(&config, imported: false)
        #expect(config.sshUser == "dev")
        #expect(config.sshKeyPath == "~/.ssh/id_ed25519")
    }
}

struct DownloadPolicyTests {
    @Test func onlyHTTPSOrThisMac() {
        #expect(DownloadTask.isAllowedSource(URL(string: "https://cdimage.kali.org/current/x.iso")!))
        #expect(DownloadTask.isAllowedSource(URL(string: "http://127.0.0.1:8080/x.iso")!))
        #expect(!DownloadTask.isAllowedSource(URL(string: "http://cdimage.kali.org/current/x.iso")!))
        #expect(!DownloadTask.isAllowedSource(URL(string: "ftp://example.org/x.iso")!))
        #expect(!DownloadTask.isAllowedSource(URL(string: "file:///etc/passwd")!))
    }

    @Test func parrotSignedHashesGiveTheSHA256() throws {
        let text = """
            -----BEGIN PGP SIGNED MESSAGE-----
            Hash: SHA512

            Parrot OS 7.0

            md5
            a7e64b2e110d9086be7702c0b2324cc2  Parrot-security-7.0_arm64.utm.zip
            sha256
            97fe33c0b3a754324d3ea004b56defbe8174d62d1847bc59a32fdf97c1d2cce2  Parrot-security-7.0_arm64.utm.zip
            f208b6e3de66c449bc3b715c08f05bfcf90c0468428f093bcfaad4001b1ad8b4  Parrot-home-7.0_arm64.utm.zip
            sha512
            \(String(repeating: "ab", count: 64))  Parrot-security-7.0_arm64.utm.zip
            -----BEGIN PGP SIGNATURE-----
            """
        let hash = try ChecksumVerifier.expectedHash(for: "Parrot-security-7.0_arm64.utm.zip", in: text)
        #expect(hash == "97fe33c0b3a754324d3ea004b56defbe8174d62d1847bc59a32fdf97c1d2cce2")
    }
}

struct SecurityCatalogTests {
    @Test func securityTemplatesExistAndExplainTheirLimits() {
        for id in ["kali", "kali-live", "parrot"] {
            let template = OSTemplate.template(id: id)
            #expect(template != nil, "\(id) missing")
            #expect(template?.isSecurityFocused == true)
            #expect(template?.privacyNote?.contains("authorized") == true)
        }
        #expect(OSTemplate.template(id: "parrot")?.source.isAppliance == true)
        #expect(OSTemplate.template(id: "ubuntu")?.isSecurityFocused == false)
    }
}

struct ContainerServiceTests {
    @Test func namesAndImagesCantBeOptions() {
        #expect(ContainerService.isValidName("web-1"))
        #expect(!ContainerService.isValidName("-rf"))
        #expect(!ContainerService.isValidName("a b"))
        #expect(ContainerService.isValidImage("alpine:latest"))
        #expect(ContainerService.isValidImage("docker.io/library/nginx:1.27"))
        #expect(ContainerService.isValidImage("ghcr.io/org/tool@sha256:\(String(repeating: "a", count: 64))"))
        #expect(!ContainerService.isValidImage("--privileged"))
        #expect(!ContainerService.isValidImage("alpine; rm -rf /"))
    }

    @Test func parsesTheListTolerantly() {
        let output = #"""
            [{"status":"running","configuration":{"id":"web","image":{"reference":"docker.io/library/nginx:latest"}},"networks":[{"address":"192.168.64.3/24"}]},
             {"status":"stopped","configuration":{"id":"db","image":{"reference":"postgres:17"}},"networks":[]},
             {"status":"running","configuration":{"id":"-bad"}}]
            """#
        let containers = ContainerService.parse(list: output)
        #expect(containers.map(\.id) == ["db", "web"])
        #expect(containers.last?.address == "192.168.64.3")
        #expect(containers.last?.isRunning == true)
        #expect(ContainerService.parse(list: "not json").isEmpty)
    }
}

@MainActor
struct LabStoreTests {
    @Test func labsPersistAndNamesStayUnique() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("labs-\(UUID().uuidString.prefix(6)).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = LabStore(url: url)
        let a = store.create(named: "Web Lab")
        let b = store.create(named: "web lab")
        #expect(a.name == "Web Lab")
        #expect(b.name == "web lab 2")
        store.rename(a.id, to: "  Pentest  ")
        let reloaded = LabStore(url: url)
        #expect(reloaded.labs.map(\.name) == ["Pentest", "web lab 2"])
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
    }
}

import Foundation
import Security
import SystemConfiguration
import Virtualization

/// Bridged networking: a machine appears on this Mac's network as a computer of its own.
///
/// macOS allows that only to root or to apps with an entitlement Apple grants separately. Orbit
/// installs one small helper for it (`OrbitBridge/main.c`), after asking for an administrator's
/// password once. The helper talks only to this signed copy of Orbit and does nothing else.
enum NetworkBridge {
    static let label = "com.orbitvm.bridge"
    /// Raised when the helper itself changes: only then does an update ask for the password again.
    static let version = 1
    static let toolPath = "/Library/PrivilegedHelperTools/com.orbitvm.bridge"
    static let plistPath = "/Library/LaunchDaemons/com.orbitvm.bridge.plist"
    static let socketPath = "/var/run/com.orbitvm.bridge.sock"

    enum Failure: LocalizedError {
        case notInstalled, noInterface, interfaceGone(String), unsigned, cancelled, failed(String)

        var errorDescription: String? {
            switch self {
            case .notInstalled: "Bridged networking isn't turned on yet. Open this machine's Settings → Network and click Turn On Bridged Networking."
            case .noInterface: "No network interface is available for bridging. Connect this Mac to a network first."
            case .interfaceGone(let name): "The network interface this machine bridges to (\(name)) isn't available. Choose another in Settings → Network."
            case .unsigned: "This copy of Orbit isn't signed by its developer, so it can't install the network helper."
            case .cancelled: "Bridged networking wasn't turned on."
            case .failed(let reason): reason
            }
        }
    }

    // MARK: - Installed or not

    /// The version of the installed helper, from its launchd file (readable by everyone).
    static func installedVersion(plist: Data?, toolExists: Bool) -> Int? {
        guard toolExists, let plist,
              let root = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              root["Label"] as? String == label else { return nil }
        return root["OrbitBridgeVersion"] as? Int
    }

    static var isInstalled: Bool {
        installedVersion(plist: FileManager.default.contents(atPath: plistPath),
                         toolExists: FileManager.default.fileExists(atPath: toolPath)) == version
    }

    static func launchdPlist() -> Data {
        let root: [String: Any] = [
            "Label": label,
            "OrbitBridgeVersion": version,
            "ProgramArguments": [toolPath],
            // anyone may knock; the helper checks the caller's signature before it listens
            "Sockets": ["Orbit": ["SockPathName": socketPath, "SockPathMode": 0o666]],
            "ProcessType": "Interactive",
            "AssociatedBundleIdentifiers": ["com.orbitvm.Orbit"],
        ]
        return (try? PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)) ?? Data()
    }

    // MARK: - Turning it on and off

    /// What runs as root, once. The helper is copied first and its signature is checked on the
    /// copy, in a folder only root can write to, so it can't be swapped in between.
    static func installScript(tool: String, team: String) -> String {
        let quote = PacketCapture.shellQuote
        let requirement = "=anchor apple generic and identifier \"\(label)\" and certificate leaf[subject.OU] = \"\(team)\""
        let fresh = toolPath + ".new"
        return [
            "set -e",
            "umask 022",
            "/bin/mkdir -p /Library/PrivilegedHelperTools",
            "/usr/sbin/chown root:wheel /Library/PrivilegedHelperTools",
            "/bin/chmod 1755 /Library/PrivilegedHelperTools",
            "/bin/rm -f \(quote(fresh))",
            "/bin/cp \(quote(tool)) \(quote(fresh))",
            "/usr/sbin/chown root:wheel \(quote(fresh))",
            "/bin/chmod 755 \(quote(fresh))",
            "/usr/bin/codesign --verify --strict -R \(quote(requirement)) \(quote(fresh)) || { /bin/rm -f \(quote(fresh)); echo ORBIT-UNSIGNED >&2; exit 1; }",
            "/bin/launchctl bootout system/\(label) 2>/dev/null || true",
            "/bin/mv -f \(quote(fresh)) \(quote(toolPath))",
            "echo \(launchdPlist().base64EncodedString()) | /usr/bin/base64 -D > \(quote(plistPath))",
            "/usr/sbin/chown root:wheel \(quote(plistPath))",
            "/bin/chmod 644 \(quote(plistPath))",
            "/bin/launchctl bootstrap system \(quote(plistPath))",
        ].joined(separator: "\n")
    }

    static let removeScript = [
        "/bin/launchctl bootout system/\(label) 2>/dev/null || true",
        "/bin/rm -f '\(plistPath)' '\(toolPath)' '\(socketPath)'",
    ].joined(separator: "\n")

    /// The team that signed this copy of Orbit; nil for a build made without a certificate.
    static func signingTeam() -> String? {
        var code: SecCode?
        var still: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              team.wholeMatch(of: /[A-Z0-9]{10}/) != nil else { return nil }
        return team
    }

    static func install() async throws {
        guard let team = signingTeam(), let tool = Bundle.main.url(forAuxiliaryExecutable: label) else { throw Failure.unsigned }
        try await runAsAdministrator(installScript(tool: tool.path, team: team), prompt: "Orbit wants to turn on bridged networking.")
        guard isInstalled else { throw Failure.failed("The network helper couldn't be installed.") }
    }

    static func remove() async throws {
        try await runAsAdministrator(removeScript, prompt: "Orbit wants to remove its network helper.")
    }

    /// `osascript … with administrator privileges`: macOS asks for the password itself, Orbit never sees it.
    private static func runAsAdministrator(_ command: String, prompt: String) async throws {
        do {
            try await DiskImageService.run(URL(fileURLWithPath: "/usr/bin/osascript"), ["-e", appleScript(command, prompt: prompt)])
        } catch {
            let text = error.localizedDescription
            if text.contains("-128") || text.localizedCaseInsensitiveContains("cancel") { throw Failure.cancelled }
            if text.contains("ORBIT-UNSIGNED") { throw Failure.unsigned }
            throw Failure.failed(text)
        }
    }

    static func appleScript(_ command: String, prompt: String) -> String {
        func literal(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        return "do shell script \(literal(command)) with prompt \(literal(prompt)) with administrator privileges"
    }

    // MARK: - Joining the network

    /// Same rule as the helper's: letters, then digits.
    static func isValidInterface(_ name: String) -> Bool {
        name.utf8.count < 16 && name.wholeMatch(of: /[a-z]+[0-9]+/) != nil
    }

    /// The chosen interface, or the one this Mac is online with. A chosen interface that is gone
    /// is an error, not a silent switch to another network.
    static func interface(chosen: String?, available: [String], online: String?) throws -> String {
        if let chosen {
            guard available.contains(chosen), isValidInterface(chosen) else { throw Failure.interfaceGone(chosen) }
            return chosen
        }
        if let online, available.contains(online), isValidInterface(online) { return online }
        guard let first = available.first(where: isValidInterface) else { throw Failure.noInterface }
        return first
    }

    /// The interface that carries this Mac's internet connection.
    static func onlineInterface() -> String? {
        let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        return state?["PrimaryInterface"] as? String
    }

    /// Asks the helper for a place on the network. The first call can take a moment: macOS starts the helper.
    static func connect(chosen: String?) async throws -> BridgeConnection {
        guard isInstalled else { throw Failure.notInstalled }
        let name = try interface(chosen: chosen, available: VZBridgedNetworkInterface.networkInterfaces.map(\.identifier), online: onlineInterface())
        return try await Task.detached(priority: .userInitiated) { try BridgeConnection(socketPath: socketPath, interface: name) }.value
    }

    /// macOS 27.0 has a reported fault that can restart the whole Mac while a machine is bridged
    /// (github.com/nirs/vmnet-helper/issues/292, seen on 27.0.1).
    static func shouldUpdateFirst(_ v: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        v.majorVersion == 27 && v.minorVersion == 0
    }
}

/// One machine's place on the network. It lasts as long as this object: closing the control
/// connection tells the helper to take the machine off the network.
final class BridgeConnection {
    private var control: Int32 = -1
    /// Carries network frames, one per datagram. Given to the engine.
    private(set) var wire: Int32 = -1

    init(socketPath: String, interface: String) throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NetworkBridge.Failure.failed("Orbit couldn't open a connection to its network helper.") }
        control = fd
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var patience = timeval(tv_sec: 20, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let room = MemoryLayout.size(ofValue: address.sun_path)
        guard socketPath.utf8.count < room else { close(); throw NetworkBridge.Failure.failed("The network helper's address is too long.") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: socketPath.utf8) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        let request = Array("\(interface)\n".utf8)
        guard connected == 0, send(fd, request, request.count, 0) == request.count else {
            close()
            throw NetworkBridge.Failure.failed("Orbit's network helper doesn't answer. Remove it in Settings → Network and turn it on again.")
        }
        do {
            wire = try Self.receiveWire(from: fd)
        } catch {
            close()
            throw error
        }
        _ = fcntl(wire, F_SETFD, FD_CLOEXEC)
    }

    /// "ok" with a file descriptor attached, or one line that says what went wrong.
    static func receiveWire(from fd: Int32) throws -> Int32 {
        var text = [UInt8](repeating: 0, count: 200)
        // room for one cmsghdr (12 bytes on macOS) and one descriptor
        var space = [UInt32](repeating: 0, count: 4)
        let headerSize = MemoryLayout<cmsghdr>.size
        var used = 0
        let count = text.withUnsafeMutableBytes { textBytes in
            space.withUnsafeMutableBytes { spaceBytes in
                var iov = iovec(iov_base: textBytes.baseAddress, iov_len: textBytes.count)
                return withUnsafeMutablePointer(to: &iov) { iovPointer in
                    var message = msghdr()
                    message.msg_iov = iovPointer
                    message.msg_iovlen = 1
                    message.msg_control = spaceBytes.baseAddress
                    message.msg_controllen = socklen_t(spaceBytes.count)
                    let n = recvmsg(fd, &message, 0)
                    used = Int(message.msg_controllen)
                    return n
                }
            }
        }
        if used >= headerSize + 4, count > 0 {
            let header = space.withUnsafeBytes { $0.loadUnaligned(as: cmsghdr.self) }
            if header.cmsg_level == SOL_SOCKET, header.cmsg_type == SCM_RIGHTS, Int(header.cmsg_len) == headerSize + 4 {
                return space.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: headerSize, as: Int32.self) }
            }
        }
        let reason = String(decoding: text.prefix(max(0, count)), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        throw NetworkBridge.Failure.failed(reason.isEmpty ? "Orbit's network helper didn't answer in time." : reason)
    }

    /// The wire for Apple's engine, which keeps it. A descriptor of its own, so either side can close first.
    func fileHandle() -> FileHandle {
        FileHandle(fileDescriptor: fcntl(wire, F_DUPFD_CLOEXEC, 3), closeOnDealloc: true)
    }

    /// Once the engine has the wire, Orbit's own copy only keeps it open longer than the machine lives.
    func closeWire() {
        if wire >= 0 { Darwin.close(wire) }
        wire = -1
    }

    func close() {
        closeWire()
        if control >= 0 { Darwin.close(control) }
        control = -1
    }

    deinit { close() }
}

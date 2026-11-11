import AppKit
import Foundation

/// "Open in Terminal": connects to a running machine over ssh, with no typing of addresses.
enum SSHAccess {
    struct Target: Equatable {
        var host: String
        var port: Int
    }

    enum Failure: LocalizedError {
        case notRunning
        case noAddress
        case invalidUser
        case couldNotOpen

        var errorDescription: String? {
            switch self {
            case .notRunning: "Start the machine first."
            case .noAddress: "The machine hasn't got an address yet. Give it a few seconds after it boots and try again."
            case .invalidUser: "The account name can only use letters, numbers, dots, dashes and underscores."
            case .couldNotOpen: "Orbit couldn't open Terminal."
            }
        }
    }

    /// Where to connect. Native guests are reached at their own address. QEMU's built-in network
    /// hides the guest, so it is reached through a Mac port that forwards to the guest's port 22.
    static func target(engine: VMEngineKind, guestIP: String?, portForwards: [PortForward]) -> Target? {
        if engine == .qemu, let forward = portForwards.first(where: { !$0.isUDP && $0.guestPort == 22 }) {
            return Target(host: "127.0.0.1", port: forward.hostPort)
        }
        if let guestIP, isValidHost(guestIP) { return Target(host: guestIP, port: 22) }
        return nil
    }

    static func isValidUser(_ user: String) -> Bool {
        user.range(of: #"^[A-Za-z_][A-Za-z0-9_.-]{0,31}$"#, options: .regularExpression) != nil
    }

    /// Only the characters an IPv4 or IPv6 address can have, so nothing odd reaches a shell.
    static func isValidHost(_ host: String) -> Bool {
        !host.isEmpty && host.count <= 45 && host.allSatisfy { $0.isHexDigit || $0 == "." || $0 == ":" }
    }

    /// Each machine keeps its own list of known host keys, so a new machine that gets an address
    /// an old one used doesn't raise a "host key changed" warning.
    static func knownHostsFile(for id: UUID) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Orbit/SSH", isDirectory: true)
            .appendingPathComponent("\(id.uuidString).known_hosts")
    }

    /// The ssh command line, as separate arguments.
    static func arguments(user: String, target: Target, keyPath: String?, knownHosts: URL, alias: String) -> [String] {
        var args = ["ssh",
                    "-o", "StrictHostKeyChecking=accept-new",
                    "-o", "UserKnownHostsFile=\(knownHosts.path)",
                    "-o", "HostKeyAlias=\(alias)",
                    "-p", String(target.port)]
        if let keyPath, !keyPath.isEmpty { args += ["-i", (keyPath as NSString).expandingTildeInPath] }
        args.append("\(user)@\(target.host)")
        return args
    }

    /// Single-quote for a shell, so a path with spaces or quotes stays one word.
    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The script Terminal runs: the ssh command, then closes the shell when the session ends.
    static func script(for arguments: [String]) -> String {
        "#!/bin/zsh\nclear\nexec " + arguments.map(shellQuote).joined(separator: " ") + "\n"
    }

    /// Open Terminal with an ssh session to the machine.
    @MainActor
    static func openTerminal(for vm: VMInstance) throws {
        guard vm.state == .running else { throw Failure.notRunning }
        let user = vm.config.sshUser ?? NSUserName()
        guard isValidUser(user) else { throw Failure.invalidUser }
        guard let target = target(engine: vm.config.engine, guestIP: vm.guestIPAddress, portForwards: vm.config.network.portForwards) else {
            throw Failure.noAddress
        }
        let knownHosts = knownHostsFile(for: vm.config.id)
        try FileManager.default.createDirectory(at: knownHosts.deletingLastPathComponent(), withIntermediateDirectories: true)
        let args = arguments(user: user, target: target, keyPath: vm.config.sshKeyPath, knownHosts: knownHosts, alias: vm.config.id.uuidString)

        // A .command file opens in Terminal without any automation permission.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-ssh", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("\(UUID().uuidString.prefix(8)).command")
        try Data(script(for: args).utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        guard NSWorkspace.shared.open(file) else { throw Failure.couldNotOpen }
        // Terminal has read it by then
        Task {
            try? await Task.sleep(for: .seconds(30))
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Public keys the user already has, offered when setting up a machine.
    static func localPublicKey() -> (path: String, key: String)? {
        let ssh = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        for name in ["id_ed25519.pub", "id_ecdsa.pub", "id_rsa.pub"] {
            let url = ssh.appendingPathComponent(name)
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if isValidPublicKey(key) { return (url.deletingPathExtension().path, key) }
            }
        }
        return nil
    }

    /// One line, a known key type, no characters that could break out of a config file.
    static func isValidPublicKey(_ key: String) -> Bool {
        guard !key.contains("\n"), !key.contains("\""), !key.contains("\\") else { return false }
        let types = ["ssh-ed25519", "ssh-rsa", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521",
                     "sk-ssh-ed25519@openssh.com", "sk-ecdsa-sha2-nistp256@openssh.com"]
        return types.contains { key.hasPrefix($0 + " ") }
    }
}

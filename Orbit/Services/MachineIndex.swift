import Foundation

/// A plain-text list of machines for the `orbit` command-line tool, kept up to date while Orbit
/// runs. One machine per line, tab-separated:
/// `id  name  state  ip  user  keyPath  sshHost  sshPort`
@MainActor
final class MachineIndex {
    static let shared = MachineIndex()

    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Orbit/machines.tsv")
    }

    private var timer: Timer?
    private var lastText = ""

    func start(library: VMLibrary) {
        guard timer == nil else { return }
        write(library: library)
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.write(library: library) }
        }
    }

    private func write(library: VMLibrary) {
        let text = Self.render(library.vms.map(Self.row(for:)))
        guard text != lastText else { return }
        lastText = text
        do {
            try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: Self.url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.url.path)
        } catch {
            Log.library.error("Couldn't update the machine list for the command-line tool: \(error.localizedDescription, privacy: .public)")
        }
    }

    struct Row: Equatable {
        var id: String, name: String, state: String, ip: String
        var user: String, keyPath: String, sshHost: String, sshPort: String
    }

    private static func row(for vm: VMInstance) -> Row {
        let target = SSHAccess.target(engine: vm.config.engine, guestIP: vm.guestIPAddress, portForwards: vm.config.network.portForwards)
        return Row(id: vm.config.id.uuidString, name: vm.config.name, state: vm.state.label.replacingOccurrences(of: "…", with: "").lowercased(), ip: vm.guestIPAddress ?? "",
                   user: vm.config.sshUser.flatMap { SSHAccess.isValidUser($0) ? $0 : nil } ?? "", keyPath: vm.config.sshKeyPath ?? "",
                   sshHost: target?.host ?? "", sshPort: target.map { String($0.port) } ?? "")
    }

    /// Tabs and line breaks would break the format, so they become spaces.
    static func clean(_ text: String) -> String {
        text.map { $0 == "\t" || $0.isNewline ? " " : $0 }.reduce(into: "") { $0.append($1) }
    }

    static func render(_ rows: [Row]) -> String {
        rows.map { [$0.id, $0.name, $0.state, $0.ip, $0.user, $0.keyPath, $0.sshHost, $0.sshPort].map(clean).joined(separator: "\t") }
            .joined(separator: "\n") + (rows.isEmpty ? "" : "\n")
    }
}

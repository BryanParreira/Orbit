import AppKit
import Foundation
import Observation

/// Linux containers through Apple's open-source `container` tool (github.com/apple/container),
/// which runs each container in its own lightweight virtual machine on Apple Virtualization.
///
/// Orbit doesn't bundle or install it: it is a separate, signed package from Apple. When it is
/// installed, Orbit lists containers and runs, stops, removes and opens a shell in them. Every
/// call passes arguments directly to the tool (never through a shell), and names and image
/// references are checked first so a value can't be read as an option.
@Observable
@MainActor
final class ContainerService {
    static let shared = ContainerService()

    struct Container: Identifiable, Equatable {
        var id: String
        var image: String
        var status: String
        var address: String?

        var isRunning: Bool { status.lowercased() == "running" }
    }

    enum Failure: LocalizedError {
        case notInstalled
        case invalidName
        case invalidImage
        case tool(String)

        var errorDescription: String? {
            switch self {
            case .notInstalled: "Apple's container tool isn't installed. Download the installer from github.com/apple/container/releases, then run “container system start” once."
            case .invalidName: "A container name can use letters, numbers, dots, dashes and underscores, and must start with a letter or number."
            case .invalidImage: "That doesn't look like an image name, such as “alpine:latest” or “docker.io/library/nginx”."
            case .tool(let message): message
            }
        }
    }

    private(set) var containers: [Container] = []
    private(set) var isRefreshing = false
    private(set) var lastError: String?
    /// The service behind the tool isn't running (`container system start`).
    private(set) var needsSystemStart = false

    static let searchPaths = ["/usr/local/bin/container", "/opt/homebrew/bin/container"]

    var binary: URL? {
        Self.searchPaths.map(URL.init(fileURLWithPath:)).first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    var isInstalled: Bool { binary != nil }

    // MARK: - Validation

    nonisolated static func isValidName(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.-]{0,62}/) != nil
    }

    /// `[registry[:port]/]path[:tag][@sha256:digest]`, and never starting with "-".
    nonisolated static func isValidImage(_ image: String) -> Bool {
        image.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._\/:-]{0,254}(@sha256:[0-9a-f]{64})?/) != nil
    }

    // MARK: - Commands

    func refresh() async {
        guard let binary else { containers = []; return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let output = try await Self.run(binary, ["list", "--all", "--format", "json"])
            containers = Self.parse(list: output)
            needsSystemStart = false
            lastError = nil
        } catch {
            let message = error.localizedDescription
            needsSystemStart = message.localizedCaseInsensitiveContains("system start") || message.localizedCaseInsensitiveContains("XPC")
            lastError = needsSystemStart ? "The container service isn't running. Start it, then try again." : message
        }
    }

    func startSystem() async {
        guard let binary else { return }
        do {
            try await Self.run(binary, ["system", "start"])
        } catch {
            lastError = error.localizedDescription
        }
        await refresh()
    }

    /// Run `image` in the background. `publish` maps Mac ports to container ports on 127.0.0.1
    /// only, so a container is never reachable from the network unless the user does that
    /// themselves in Terminal.
    func run(image: String, name: String?, publish: [(host: Int, container: Int)] = [], removeWhenStopped: Bool = true) async throws {
        guard let binary else { throw Failure.notInstalled }
        guard Self.isValidImage(image) else { throw Failure.invalidImage }
        var args = ["run", "--detach"]
        if removeWhenStopped { args.append("--rm") }
        if let name, !name.isEmpty {
            guard Self.isValidName(name) else { throw Failure.invalidName }
            args += ["--name", name]
        }
        for port in publish where PackageValidator.validPorts.contains(port.host) && PackageValidator.validPorts.contains(port.container) {
            args += ["--publish", "127.0.0.1:\(port.host):\(port.container)"]
        }
        args.append(image)
        try await Self.run(binary, args)
        await refresh()
    }

    func stop(_ container: Container) async {
        await perform(["stop", container.id])
    }

    func start(_ container: Container) async {
        await perform(["start", container.id])
    }

    func delete(_ container: Container) async {
        await perform(["delete", "--force", container.id])
    }

    /// Arguments for `container logs`: the last `lines` lines of one container, or of its boot log.
    nonisolated static func logArguments(id: String, lines: Int, boot: Bool) -> [String]? {
        guard isValidName(id) else { return nil }
        return ["logs"] + (boot ? ["--boot"] : []) + ["-n", "\(min(max(lines, 1), 5000))", id]
    }

    /// The end of a container's output, for the log viewer. Capped, so a chatty container
    /// can't fill memory.
    func logs(for container: Container, lines: Int = 500, boot: Bool = false) async throws -> String {
        guard let binary else { throw Failure.notInstalled }
        guard let args = Self.logArguments(id: container.id, lines: lines, boot: boot) else { throw Failure.invalidName }
        let output = try await Self.run(binary, args)
        return output.count > 400_000 ? String(output.suffix(400_000)) : output
    }

    /// A shell inside the container, in Terminal (a .command file: no automation permission).
    func openShell(_ container: Container) throws {
        guard let binary else { throw Failure.notInstalled }
        guard Self.isValidName(container.id) else { throw Failure.invalidName }
        let script = SSHAccess.script(for: [binary.path, "exec", "--interactive", "--tty", container.id, "/bin/sh"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-ssh", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("container-\(UUID().uuidString.prefix(8)).command")
        try Data(script.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        guard NSWorkspace.shared.open(file) else { throw SSHAccess.Failure.couldNotOpen }
        Task {
            try? await Task.sleep(for: .seconds(30))
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func perform(_ args: [String]) async {
        guard let binary else { return }
        guard let id = args.last, Self.isValidName(id) else { lastError = Failure.invalidName.localizedDescription; return }
        do {
            try await Self.run(binary, args)
        } catch {
            lastError = error.localizedDescription
        }
        await refresh()
    }

    // MARK: - Parsing

    /// `container list --format json`: an array of containers. Read tolerantly, since the
    /// tool is young and its output may gain or move fields.
    nonisolated static func parse(list output: String) -> [Container] {
        guard let start = output.firstIndex(where: { $0 == "[" }),
              let items = try? JSONSerialization.jsonObject(with: Data(output[start...].utf8)) as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            let configuration = item["configuration"] as? [String: Any] ?? [:]
            guard let id = (configuration["id"] as? String) ?? (item["id"] as? String), isValidName(id) else { return nil }
            let imageInfo = configuration["image"] as? [String: Any]
            let image = (imageInfo?["reference"] as? String) ?? (configuration["image"] as? String) ?? (item["image"] as? String) ?? ""
            let status = (item["status"] as? String) ?? (item["state"] as? String) ?? "unknown"
            let networks = item["networks"] as? [[String: Any]] ?? []
            let address = (networks.first?["address"] as? String)?.split(separator: "/").first.map(String.init)
            return Container(id: id, image: image, status: status, address: address)
        }
        .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    @discardableResult
    nonisolated static func run(_ binary: URL, _ arguments: [String]) async throws -> String {
        do {
            return try await DiskImageService.run(binary, arguments)
        } catch DiskImageError.toolFailed(_, let output) {
            throw Failure.tool(output.isEmpty ? "The container tool failed." : output)
        }
    }
}

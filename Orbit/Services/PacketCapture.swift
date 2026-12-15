import Foundation
import Observation

/// Traffic captures of lab networks, saved as pcap files and read in Orbit.
///
/// - Machines on the Apple engine share a private vmnet network. Its host side is a bridge
///   interface on this Mac, which `tcpdump` can record. Opening it needs administrator rights,
///   so a capture first tries without them and, only when the user asks, runs `tcpdump` through
///   the system's own password prompt for a fixed length of time (Orbit never sees the password).
/// - QEMU machines in a lab are each cut off on their own network, so a capture is taken at the
///   machine's own network card (QEMU's `filter-dump`) every time one starts, when the lab asks.
@Observable
@MainActor
final class PacketCapture {
    static let shared = PacketCapture()

    struct CaptureFile: Identifiable, Hashable {
        var id: URL { url }
        let url: URL
        let date: Date
        let bytes: Int
    }

    enum Failure: LocalizedError {
        case noNetwork
        case needsAdministrator
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .noNetwork: "The lab's network isn't up. Start one of its machines first, then capture."
            case .needsAdministrator: "Recording a network needs administrator rights on this Mac."
            case .failed(let message): message
            }
        }
    }

    private(set) var isCapturing = false
    private(set) var captureEnds: Date?
    private(set) var lastError: String?
    /// The capture offered an administrator prompt after it was refused.
    private(set) var needsAdministrator = false
    @ObservationIgnored private var process: Process?

    nonisolated static let tcpdump = URL(fileURLWithPath: "/usr/sbin/tcpdump")

    nonisolated static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Orbit/Captures", isDirectory: true)
    }

    nonisolated static func folder(for lab: UUID) -> URL {
        root.appendingPathComponent(lab.uuidString, isDirectory: true)
    }

    // MARK: - Files

    func captures(for lab: UUID) -> [CaptureFile] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: Self.folder(for: lab), includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
        return urls.filter { $0.lastPathComponent.contains(".pcap") }.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return CaptureFile(url: url, date: values?.contentModificationDate ?? .distantPast, bytes: values?.fileSize ?? 0)
        }
        .sorted { $0.date > $1.date }
    }

    func delete(_ file: CaptureFile) {
        try? FileManager.default.removeItem(at: file.url)
    }

    nonisolated private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    /// Where a machine's traffic goes when its lab records it, or nil when it doesn't.
    func qemuCapturePath(for config: VMConfiguration) -> URL? {
        guard config.network.mode == .lab, let id = config.network.labID,
              LabStore.shared.lab(with: id)?.capturesQEMUTraffic == true else { return nil }
        let folder = Self.folder(for: id)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        let name = config.name.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.prefix(24)
        return folder.appendingPathComponent("\(String(String.UnicodeScalarView(name)))-\(Self.stamp.string(from: Date())).pcap")
    }

    // MARK: - Interface

    nonisolated static func isValidInterface(_ name: String) -> Bool {
        name.wholeMatch(of: /(bridge|vmenet|vmnet|en)[0-9]{1,4}/) != nil
    }

    /// The host-side interface that carries `gateway` (the lab network's address on this Mac).
    nonisolated static func interface(forGateway gateway: String) -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor?.pointee {
            defer { cursor = entry.ifa_next }
            guard let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(MemoryLayout<sockaddr_in>.size)
            guard getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            if String(cString: host) == gateway {
                let name = String(cString: entry.ifa_name)
                return isValidInterface(name) ? name : nil
            }
        }
        return nil
    }

    // MARK: - Recording

    /// The arguments for tcpdump: this one interface, no name lookups, written as it arrives,
    /// stopping by itself after `seconds`.
    nonisolated static func arguments(interface: String, file: URL, seconds: Int, dropPrivilegesTo user: String? = nil) -> [String] {
        var args = ["-i", interface, "-n", "-U", "-G", "\(seconds)", "-W", "1"]
        if let user { args += ["-Z", user] }
        args += ["-w", file.path]
        return args
    }

    /// Record a lab's network on this Mac for `seconds`. Without administrator rights the capture
    /// is refused and `needsAdministrator` is set; call again with `elevated: true` to go through
    /// the system's password prompt.
    func startHostCapture(lab: UUID, seconds: Int, elevated: Bool) async {
        guard !isCapturing else { return }
        lastError = nil
        needsAdministrator = false
        guard let gateway = VmnetNetworkManager.shared.labGateways[lab], let interface = Self.interface(forGateway: gateway) else {
            lastError = Failure.noNetwork.localizedDescription
            return
        }
        let seconds = min(max(seconds, 10), 3600)
        let folder = Self.folder(for: lab)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            lastError = error.localizedDescription
            return
        }
        let file = folder.appendingPathComponent("lab-\(Self.stamp.string(from: Date())).pcap")
        isCapturing = true
        captureEnds = Date().addingTimeInterval(TimeInterval(seconds))
        defer {
            isCapturing = false
            captureEnds = nil
            process = nil
        }
        do {
            if elevated {
                try await Self.runElevated(interface: interface, file: file, seconds: seconds)
            } else {
                try await runPlain(interface: interface, file: file, seconds: seconds)
            }
        } catch Failure.needsAdministrator {
            needsAdministrator = true
            lastError = Failure.needsAdministrator.localizedDescription
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Stop a capture Orbit started without administrator rights. (One started with them runs
    /// to its time limit; stopping it would need the password again.)
    func stop() {
        process?.terminate()
    }

    private func runPlain(interface: String, file: URL, seconds: Int) async throws {
        let process = Process()
        process.executableURL = Self.tcpdump
        process.arguments = Self.arguments(interface: interface, file: file, seconds: seconds)
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice
        self.process = process
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if status != 0, status != 15 {
            if output.contains("Permission denied") || output.contains("cannot open BPF") {
                throw Failure.needsAdministrator
            }
            throw Failure.failed(output.split(separator: "\n").last.map(String.init) ?? "tcpdump failed.")
        }
    }

    /// `osascript … with administrator privileges`: macOS asks for the password itself.
    nonisolated private static func runElevated(interface: String, file: URL, seconds: Int) async throws {
        guard isValidInterface(interface), NSUserName().wholeMatch(of: /[A-Za-z0-9_.-]{1,64}/) != nil else {
            throw Failure.failed("This capture can't be started safely.")
        }
        let args = arguments(interface: interface, file: file, seconds: seconds, dropPrivilegesTo: NSUserName())
        let command = ([tcpdump.path] + args).map(shellQuote).joined(separator: " ") + " >/dev/null 2>&1 &"
        let script = "do shell script \"\(command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
        do {
            try await DiskImageService.run(URL(fileURLWithPath: "/usr/bin/osascript"), ["-e", script])
        } catch {
            let text = error.localizedDescription
            throw Failure.failed(text.contains("-128") || text.localizedCaseInsensitiveContains("cancel") ? "Capture cancelled." : text)
        }
        // the capture runs on its own for `seconds`; wait so the interface shows it as recording
        try? await Task.sleep(for: .seconds(seconds))
    }

    nonisolated static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

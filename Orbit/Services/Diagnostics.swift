import AppKit
import OSLog
import UniformTypeIdentifiers

/// Builds a plain-text report a person can read, save and attach to a bug report.
///
/// Nothing is sent anywhere. Machine names, file paths, the user's name and MAC addresses are
/// left out; what remains is what is needed to understand why a machine misbehaved.
@MainActor
enum Diagnostics {
    static func report(library: VMLibrary) async -> String {
        var lines: [String] = []
        let info = Bundle.main.infoDictionary
        lines.append("Orbit diagnostics")
        lines.append("Generated: \(Date.now.formatted(date: .abbreviated, time: .standard))")
        lines.append("")
        lines.append("== App ==")
        lines.append("Version: \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))")
        lines.append("macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("Chip: \(HostInfo.chipName), \(HostInfo.totalCPUs) cores (\(HostInfo.performanceCores) performance)")
        lines.append("Memory: \(HostInfo.memoryMiB.formattedMemory)")
        if let free = HostInfo.freeSpaceBytes(at: library.rootURL) {
            lines.append("Free space where machines are kept: \(free.formattedBytes)")
        }
        lines.append("Instant snapshots (APFS): \(HostInfo.supportsCloning(at: library.rootURL) ? "yes" : "no")")
        lines.append("Nested virtualization: \(HostInfo.supportsNestedVirtualization ? "supported" : "not supported")")
        lines.append("QEMU: \(HostInfo.isQEMUInstalled ? "installed" : "not installed")")
        lines.append("")
        lines.append("== Machines (\(library.vms.count)) ==")
        for (index, vm) in library.vms.enumerated() {
            let c = vm.config
            lines.append("#\(index + 1): \(c.guestOS.displayName), \(c.architecture.displayName), engine \(c.engine.rawValue), "
                + "\(c.cpuCount) cores, \(c.memoryMiB.formattedMemory), \(c.disks.count) disks (\(c.totalDiskGiB) GB), "
                + "network \(c.network.mode.rawValue), state \(String(describing: vm.state)), "
                + "\(vm.snapshots.count) snapshots, saved state \(vm.hasSavedState ? "yes" : "no"), "
                + "disk performance \(c.diskPerformance.rawValue)")
        }
        lines.append("")
        lines.append("== Recent log ==")
        lines.append(contentsOf: await recentLog())
        return lines.joined(separator: "\n")
    }

    private static func recentLog() async -> [String] {
        await Task.detached(priority: .utility) { () -> [String] in
            do {
                let store = try OSLogStore(scope: .currentProcessIdentifier)
                let since = store.position(date: Date().addingTimeInterval(-24 * 3600))
                let predicate = NSPredicate(format: "subsystem == %@", Log.subsystem)
                let entries = try store.getEntries(at: since, matching: predicate).compactMap { $0 as? OSLogEntryLog }
                let format = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
                return entries.suffix(500).map { "\($0.date.formatted(format)) [\($0.category)] \(redact($0.composedMessage))" }
            } catch {
                return ["(log unavailable: \(error.localizedDescription))"]
            }
        }.value
    }

    /// Home folder and user name never belong in a report.
    nonisolated static func redact(_ text: String) -> String {
        text.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            .replacingOccurrences(of: NSUserName(), with: "<user>")
    }

    static func export(library: VMLibrary) {
        Task {
            let text = await report(library: library)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "Orbit Diagnostics.txt"
            panel.allowedContentTypes = [.plainText]
            panel.message = "This report contains no machine names, file paths or personal data. Orbit doesn't send it anywhere; attach it to a bug report if you want help."
            panel.prompt = "Save Report"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                LibraryDropHandler.presentError(error)
            }
        }
    }
}

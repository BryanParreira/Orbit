import Foundation
import Observation

/// A group of machines that run together on a private network of their own: an attack box and
/// its targets, a small cluster, a client and a server. The lab only holds a name and notes;
/// which machines belong to it is recorded in each machine (`network.labID`), so a machine is in
/// at most one lab and the two can never disagree.
///
/// Isolation: on the Apple engine the lab is a vmnet host-mode network of its own (its own
/// subnet, no route to the internet or the local network; this Mac can reach the machines).
/// QEMU machines can't join a vmnet network without root, so in a lab they are cut off on their
/// own (QEMU `restrict=on`): reachable only through port forwards on 127.0.0.1.
struct Lab: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var notes = ""
    var createdAt = Date()
    /// Record the traffic of QEMU machines in this lab each time they start (a pcap per machine).
    var capturesQEMUTraffic: Bool?
    /// The template the lab was made from, when it was.
    var templateID: String?
}

@Observable
@MainActor
final class LabStore {
    static let shared = LabStore()

    private(set) var labs: [Lab] = []
    @ObservationIgnored private let url: URL

    nonisolated static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Orbit/labs.json")
    }

    init(url: URL = LabStore.defaultURL) {
        self.url = url
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([Lab].self, from: data) {
            labs = saved
        }
    }

    func lab(with id: UUID) -> Lab? {
        labs.first { $0.id == id }
    }

    @discardableResult
    func create(named name: String) -> Lab {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let lab = Lab(name: uniqueName(trimmed.isEmpty ? "Lab" : String(trimmed.prefix(64))))
        labs.append(lab)
        save()
        return lab
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = labs.firstIndex(where: { $0.id == id }) else { return }
        labs[i].name = String(trimmed.prefix(64))
        save()
    }

    func setCapturesQEMUTraffic(_ id: UUID, to value: Bool) {
        guard let i = labs.firstIndex(where: { $0.id == id }) else { return }
        labs[i].capturesQEMUTraffic = value ? true : nil
        save()
    }

    func setTemplate(_ id: UUID, _ templateID: String?) {
        guard let i = labs.firstIndex(where: { $0.id == id }) else { return }
        labs[i].templateID = templateID
        save()
    }

    func setNotes(_ id: UUID, to notes: String) {
        guard let i = labs.firstIndex(where: { $0.id == id }) else { return }
        labs[i].notes = notes
        save()
    }

    /// Machines in the lab, in the order they start.
    func members(of lab: UUID, in library: VMLibrary) -> [VMInstance] {
        library.vms.filter { $0.config.network.labID == lab && $0.config.network.mode == .lab }
            .sorted { $0.config.createdAt < $1.config.createdAt }
    }

    /// Put a machine on the lab's network. Takes effect the next time it starts.
    func add(_ vm: VMInstance, to lab: UUID) {
        guard self.lab(with: lab) != nil else { return }
        vm.config.network.labID = lab
        vm.config.network.mode = .lab
        // a lab is private: nothing on this Mac's network reaches into it
        vm.config.network.portForwards.removeAll { $0.isExposedToNetwork }
    }

    /// Take a machine out of its lab. It is left disconnected rather than given internet
    /// access, because a machine kept in a lab may be one that shouldn't have it.
    func remove(_ vm: VMInstance) {
        vm.config.network.labID = nil
        vm.config.network.labRole = nil
        if vm.config.network.mode == .lab { vm.config.network.mode = .none }
    }

    /// Delete the lab (never its machines; they are disconnected).
    func delete(_ id: UUID, library: VMLibrary) {
        for vm in members(of: id, in: library) { remove(vm) }
        // machines that point at the lab with another mode, too
        for vm in library.vms where vm.config.network.labID == id { vm.config.network.labID = nil }
        labs.removeAll { $0.id == id }
        save()
    }

    func startAll(_ id: UUID, library: VMLibrary) async {
        for vm in members(of: id, in: library) where vm.state == .stopped {
            await vm.start()
        }
    }

    func stopAll(_ id: UUID, library: VMLibrary) async {
        await withTaskGroup(of: Void.self) { group in
            for vm in members(of: id, in: library) where vm.state.isActive {
                group.addTask { @MainActor in await vm.requestStop() }
            }
        }
    }

    func uniqueName(_ base: String) -> String {
        var name = base
        var n = 2
        while labs.contains(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
            name = "\(base) \(n)"
            n += 1
        }
        return name
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(labs)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            Log.library.error("Couldn't save labs: \(error.localizedDescription, privacy: .public)")
        }
    }
}

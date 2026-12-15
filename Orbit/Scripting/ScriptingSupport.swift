import AppKit

/// Orbit's AppleScript and JXA support (`Orbit.sdef`):
///
///     tell application "Orbit" to get name of every machine
///     tell application "Orbit" to start machine "Kali"
///
/// macOS asks the user before another app may control Orbit this way, so unlike an orbit://
/// link a script may start a machine without a prompt of Orbit's own. It can't delete one.
@objc(OrbitScriptMachine)
final class OrbitScriptMachine: NSObject {
    let machineID: UUID

    init(id: UUID) {
        machineID = id
        super.init()
    }

    @MainActor
    var vm: VMInstance? { VMLibrary.shared.vm(with: machineID) }

    // MainActor state read from scripting callbacks, which Cocoa makes on the main thread
    @objc var uniqueID: String { machineID.uuidString }
    @objc var name: String { MainActor.assumeIsolated { vm?.config.name ?? "" } }
    @objc var stateName: String { MainActor.assumeIsolated { vm.map { Self.name(of: $0.state) } ?? "stopped" } }
    @objc var guestSystem: String { MainActor.assumeIsolated { vm?.config.guestOS.rawValue ?? "" } }
    @objc var ipAddress: String { MainActor.assumeIsolated { vm?.guestIPAddress ?? "" } }
    @objc var labName: String {
        MainActor.assumeIsolated {
            vm?.config.network.labID.flatMap { LabStore.shared.lab(with: $0)?.name } ?? ""
        }
    }

    override var objectSpecifier: NSScriptObjectSpecifier? {
        guard let appDescription = NSScriptClassDescription(for: NSApplication.self) else { return nil }
        return NSUniqueIDSpecifier(containerClassDescription: appDescription, containerSpecifier: nil,
                                   key: "scriptMachines", uniqueID: machineID.uuidString)
    }

    static func name(of state: VMState) -> String {
        switch state {
        case .stopped: "stopped"
        case .starting, .resuming, .restoring: "starting"
        case .running: "running"
        case .paused, .pausing: "paused"
        case .saving, .stopping: "stopping"
        case .installing: "installing"
        }
    }
}

extension NSApplication {
    @objc var scriptMachines: [OrbitScriptMachine] {
        MainActor.assumeIsolated { VMLibrary.shared.vms.map { OrbitScriptMachine(id: $0.id) } }
    }

    @objc func valueInScriptMachines(withUniqueID id: String) -> OrbitScriptMachine? {
        MainActor.assumeIsolated {
            UUID(uuidString: id).flatMap { VMLibrary.shared.vm(with: $0) }.map { OrbitScriptMachine(id: $0.id) }
        }
    }

    @objc func valueInScriptMachines(withName name: String) -> OrbitScriptMachine? {
        MainActor.assumeIsolated {
            VMLibrary.shared.vms.first { $0.config.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
                .map { OrbitScriptMachine(id: $0.id) }
        }
    }
}

/// Base for the commands: finds the machine, runs the action on the main actor and reports
/// back when it is done (starting a machine takes a while).
class OrbitMachineCommand: NSScriptCommand {
    @MainActor
    func perform(on vm: VMInstance) async throws {}

    override func performDefaultImplementation() -> Any? {
        guard let target = directParameter as? OrbitScriptMachine else {
            scriptErrorNumber = errAEWrongDataType
            scriptErrorString = "Choose a machine, for example: machine \"Kali\"."
            return nil
        }
        suspendExecution()
        Task { @MainActor in
            guard let vm = target.vm else {
                self.scriptErrorNumber = errAENoSuchObject
                self.scriptErrorString = "That machine no longer exists."
                self.resumeExecution(withResult: nil)
                return
            }
            do {
                try await self.perform(on: vm)
            } catch {
                self.scriptErrorNumber = Int(errAEEventFailed)
                self.scriptErrorString = error.localizedDescription
            }
            self.resumeExecution(withResult: nil)
        }
        return nil
    }
}

@objc(OrbitStartCommand)
final class OrbitStartCommand: OrbitMachineCommand {
    @MainActor
    override func perform(on vm: VMInstance) async throws {
        guard vm.state == .stopped || vm.state == .paused else { return }
        if vm.state == .paused { await vm.resume() } else { await vm.start() }
        if let error = vm.lastError { throw VMError.invalidConfiguration(error) }
    }
}

@objc(OrbitSuspendCommand)
final class OrbitSuspendCommand: OrbitMachineCommand {
    @MainActor
    override func perform(on vm: VMInstance) async throws {
        guard vm.state == .running else { throw VMError.invalidConfiguration("“\(vm.config.name)” isn't running.") }
        guard vm.canSuspend else { throw VMError.unsupported("Suspending this machine. Use shut down instead") }
        await vm.suspend()
    }
}

@objc(OrbitShutDownCommand)
final class OrbitShutDownCommand: OrbitMachineCommand {
    @MainActor
    override func perform(on vm: VMInstance) async throws {
        guard vm.state == .running || vm.state == .paused else { throw VMError.invalidConfiguration("“\(vm.config.name)” isn't running.") }
        await vm.requestStop()
    }
}

@objc(OrbitSnapshotCommand)
final class OrbitSnapshotCommand: OrbitMachineCommand {
    @objc var snapshotName: String? { evaluatedArguments?["snapshotName"] as? String }

    @MainActor
    override func perform(on vm: VMInstance) async throws {
        let label = snapshotName.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) }
            ?? "Script · \(Date.now.formatted(date: .abbreviated, time: .shortened))"
        await vm.takeSnapshot(named: label)
        if let error = vm.lastError { throw VMError.invalidConfiguration(error) }
    }
}

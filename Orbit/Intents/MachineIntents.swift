import AppIntents
import CoreSpotlight

/// A virtual machine, as Shortcuts, Siri and Spotlight see it.
struct MachineEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Virtual Machine")
    static let defaultQuery = MachineQuery()

    let id: UUID
    let name: String
    let system: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(system)", image: .init(systemName: "desktopcomputer"))
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = CSSearchableItemAttributeSet(contentType: .item)
        attributes.displayName = name
        attributes.contentDescription = "\(system) virtual machine"
        attributes.keywords = ["virtual machine", "VM", "Orbit", system]
        return attributes
    }

    @MainActor
    init(_ vm: VMInstance) {
        id = vm.id
        name = vm.config.name
        system = vm.config.guestOS.displayName
    }
}

struct MachineQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [MachineEntity] {
        VMLibrary.shared.vms.filter { identifiers.contains($0.id) }.map(MachineEntity.init)
    }

    @MainActor
    func entities(matching string: String) async throws -> [MachineEntity] {
        VMLibrary.shared.vms.filter { $0.config.name.localizedCaseInsensitiveContains(string) }.map(MachineEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [MachineEntity] {
        VMLibrary.shared.vms.map(MachineEntity.init)
    }
}

enum MachineIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notFound
    case notRunning(String)
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notFound: "That machine no longer exists."
        case .notRunning(let name): "“\(name)” isn't running."
        case .failed(let message): "\(message)"
        }
    }
}

@MainActor
private func machine(_ entity: MachineEntity) throws -> VMInstance {
    guard let vm = VMLibrary.shared.vm(with: entity.id) else { throw MachineIntentError.notFound }
    return vm
}

/// Fails the shortcut with the reason when the action left an error behind.
@MainActor
private func throwIfFailed(_ vm: VMInstance) throws {
    if let message = vm.lastError {
        vm.lastError = nil
        throw MachineIntentError.failed(message)
    }
}

struct StartMachineIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Virtual Machine"
    static let description = IntentDescription("Starts a machine, or resumes it where it was suspended or paused.")

    @Parameter(title: "Machine") var machine: MachineEntity

    static var parameterSummary: some ParameterSummary { Summary("Start \(\.$machine)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        let vm = try Orbit.machine(machine)
        switch vm.state {
        case .stopped: await vm.start()
        case .paused: await vm.resume()
        default: break
        }
        try throwIfFailed(vm)
        return .result()
    }
}

struct ShutDownMachineIntent: AppIntent {
    static let title: LocalizedStringResource = "Shut Down Virtual Machine"
    static let description = IntentDescription("Asks the guest system to shut down cleanly.")

    @Parameter(title: "Machine") var machine: MachineEntity

    static var parameterSummary: some ParameterSummary { Summary("Shut down \(\.$machine)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        let vm = try Orbit.machine(machine)
        guard vm.state == .running else { throw MachineIntentError.notRunning(vm.config.name) }
        await vm.requestStop()
        try throwIfFailed(vm)
        return .result()
    }
}

struct SuspendMachineIntent: AppIntent {
    static let title: LocalizedStringResource = "Suspend Virtual Machine"
    static let description = IntentDescription("Saves the machine's memory to disk so it can resume exactly where it was.")

    @Parameter(title: "Machine") var machine: MachineEntity

    static var parameterSummary: some ParameterSummary { Summary("Suspend \(\.$machine)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        let vm = try Orbit.machine(machine)
        guard vm.state == .running else { throw MachineIntentError.notRunning(vm.config.name) }
        await vm.suspend()
        try throwIfFailed(vm)
        return .result()
    }
}

struct TakeSnapshotIntent: AppIntent {
    static let title: LocalizedStringResource = "Take Snapshot"
    static let description = IntentDescription("Takes an instant snapshot of a machine.")

    @Parameter(title: "Machine") var machine: MachineEntity
    @Parameter(title: "Name") var name: String?

    static var parameterSummary: some ParameterSummary { Summary("Take a snapshot of \(\.$machine)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        let vm = try Orbit.machine(machine)
        await vm.takeSnapshot(named: name ?? Date.now.formatted(date: .abbreviated, time: .shortened))
        try throwIfFailed(vm)
        return .result()
    }
}

struct GuestAddressIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Virtual Machine IP Address"
    static let description = IntentDescription("The network address of a running machine.")

    @Parameter(title: "Machine") var machine: MachineEntity

    static var parameterSummary: some ParameterSummary { Summary("Get the IP address of \(\.$machine)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let vm = try Orbit.machine(machine)
        guard vm.state == .running else { throw MachineIntentError.notRunning(vm.config.name) }
        vm.refreshGuestAddress()
        guard let address = vm.guestIPAddress else { throw MachineIntentError.failed("“\(vm.config.name)” hasn't got an address yet. Try again in a few seconds.") }
        return .result(value: address)
    }
}

struct OpenMachineIntent: AppIntent, OpenIntent {
    static let title: LocalizedStringResource = "Open Virtual Machine"
    static let openAppWhenRun = true

    @Parameter(title: "Machine") var target: MachineEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        let vm = try Orbit.machine(target)
        AppRouter.shared.selection = vm.id
        AppRouter.shared.showLibrary()
        return .result()
    }
}

struct OrbitShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartMachineIntent(), phrases: ["Start \(\.$machine) in \(.applicationName)"],
                    shortTitle: "Start", systemImageName: "play.fill")
        AppShortcut(intent: ShutDownMachineIntent(), phrases: ["Shut down \(\.$machine) in \(.applicationName)"],
                    shortTitle: "Shut Down", systemImageName: "power")
        AppShortcut(intent: SuspendMachineIntent(), phrases: ["Suspend \(\.$machine) in \(.applicationName)"],
                    shortTitle: "Suspend", systemImageName: "moon.fill")
        AppShortcut(intent: TakeSnapshotIntent(), phrases: ["Snapshot \(\.$machine) in \(.applicationName)"],
                    shortTitle: "Snapshot", systemImageName: "camera.fill")
    }
}

/// Keeps Spotlight's list of machines in step with the library.
@MainActor
enum SpotlightIndexer {
    static func reindex(_ library: VMLibrary) {
        // machine names can say what they are for; people who'd rather they weren't in the
        // system-wide index can turn it off (Settings → Privacy)
        let enabled = UserDefaults.standard.object(forKey: PreferenceKey.spotlightIndexing) as? Bool ?? true
        let entities = enabled ? library.vms.map(MachineEntity.init) : []
        Task.detached(priority: .utility) {
            do {
                let index = CSSearchableIndex.default()
                try await index.deleteAllSearchableItems()
                guard !entities.isEmpty else { return }
                try await index.indexAppEntities(entities)
            } catch {
                Log.library.error("Spotlight indexing failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

import Foundation

/// A ready-made lab layout: the roles its machines play. A template holds no disks. Making a
/// lab from one means choosing a machine for each role: an existing machine is joined as it is,
/// or cloned first (instant on APFS), so the original stays out of the lab.
struct LabTemplate: Identifiable, Hashable {
    struct Role: Hashable {
        var name: String
        /// What this machine does in the lab; becomes part of the lab's notes.
        var purpose: String
        /// A guest that suits the role, shown next to the picker.
        var suggestion: String
    }

    var id: String
    var name: String
    var summary: String
    var symbol: String
    var roles: [Role]

    /// Every machine on one lab network has one network card, so a template can't describe a
    /// router that sits between two networks. The layouts below are flat networks.
    static let all: [LabTemplate] = [
        LabTemplate(
            id: "attack-target", name: "Attacker and Target",
            summary: "A Kali or Parrot machine against one machine you are authorized to test.", symbol: "scope",
            roles: [
                Role(name: "Attacker", purpose: "Runs the tools.", suggestion: "Kali Linux or Parrot Security"),
                Role(name: "Target", purpose: "The machine under test.", suggestion: "A system you are authorized to test"),
            ]),
        LabTemplate(
            id: "attack-web-db", name: "Web Application Range",
            summary: "An attacker, a web server and the database behind it.", symbol: "network",
            roles: [
                Role(name: "Attacker", purpose: "Runs the tools.", suggestion: "Kali Linux or Parrot Security"),
                Role(name: "Web Server", purpose: "Serves the application under test.", suggestion: "Ubuntu or Debian Server"),
                Role(name: "Database", purpose: "Holds the application's data.", suggestion: "Ubuntu or Debian Server"),
            ]),
        LabTemplate(
            id: "attack-target-monitor", name: "Detection Lab",
            summary: "An attacker, a target and a sensor to watch what the attack looks like.", symbol: "waveform.path.ecg",
            roles: [
                Role(name: "Attacker", purpose: "Generates the traffic.", suggestion: "Kali Linux or Parrot Security"),
                Role(name: "Target", purpose: "The machine under attack.", suggestion: "Any Linux"),
                Role(name: "Sensor", purpose: "Runs an IDS or log collector (Suricata, Zeek, Wazuh).", suggestion: "Ubuntu Server"),
            ]),
        LabTemplate(
            id: "client-server", name: "Client and Server",
            summary: "A server and the client that talks to it.", symbol: "laptopcomputer.and.iphone",
            roles: [
                Role(name: "Server", purpose: "Offers a service.", suggestion: "Any Linux"),
                Role(name: "Client", purpose: "Uses the service.", suggestion: "Any system"),
            ]),
        LabTemplate(
            id: "cluster", name: "Three-Node Cluster",
            summary: "A control node and two workers for Kubernetes, Swarm or a database cluster.", symbol: "square.stack.3d.up",
            roles: [
                Role(name: "Control", purpose: "Runs the control plane.", suggestion: "Ubuntu or Debian Server"),
                Role(name: "Worker 1", purpose: "Runs workloads.", suggestion: "Ubuntu or Debian Server"),
                Role(name: "Worker 2", purpose: "Runs workloads.", suggestion: "Ubuntu or Debian Server"),
            ]),
    ]

    static func template(id: String) -> LabTemplate? { all.first { $0.id == id } }

    /// How a role's machine joins the lab.
    enum Source {
        case existing(VMInstance)
        case clone(of: VMInstance)
    }

    /// The text a new lab starts with in its notes.
    var notes: String {
        roles.map { "\($0.name): \($0.purpose)" }.joined(separator: "\n")
    }
}

extension LabStore {
    /// Make a lab from a template. `sources` holds a choice for each role to fill; a role left
    /// out stays empty. A machine that is running can't change network, so it is refused first.
    @discardableResult
    func create(from template: LabTemplate, named name: String, sources: [String: LabTemplate.Source], library: VMLibrary) async throws -> Lab {
        for source in sources.values {
            if case .existing(let vm) = source, vm.state.isActive {
                throw VMError.invalidConfiguration("Shut down “\(vm.config.name)” before adding it to a lab, or clone it instead.")
            }
        }
        let lab = create(named: name.isEmpty ? template.name : name)
        setNotes(lab.id, to: template.notes)
        setTemplate(lab.id, template.id)
        for role in template.roles {
            guard let source = sources[role.name] else { continue }
            let machine: VMInstance
            switch source {
            case .existing(let vm):
                machine = vm
            case .clone(let original):
                machine = try await library.duplicate(original)
                machine.config.name = library.uniqueName("\(lab.name) \(role.name)")
                machine.config.isTemplate = false
            }
            add(machine, to: lab.id)
            machine.config.network.labRole = role.name
            machine.saveNow()
        }
        return lab
    }
}

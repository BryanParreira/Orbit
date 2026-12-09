import AppKit
import Foundation

/// `orbit://` links, for scripts, launchers and notes: `open orbit://start/Dev`.
///
/// Forms: `orbit://<action>/<machine name or id>`, where the action is `show`, `start`,
/// `suspend` or `ssh`. Links can't shut a machine down or delete anything: any web page can
/// open one, so only harmless actions are allowed, and starting a machine (which can reach the
/// network, and spends memory) asks first unless the user said not to.
enum OrbitURL {
    static let scheme = "orbit"

    enum Action: String, CaseIterable {
        case show, start, suspend, ssh
    }

    struct Command: Equatable {
        var action: Action
        var machine: String
    }

    static func parse(_ url: URL) -> Command? {
        guard url.scheme?.lowercased() == scheme, let host = url.host(percentEncoded: false)?.lowercased(),
              let action = Action(rawValue: host) else { return nil }
        let name = url.path(percentEncoded: false).split(separator: "/", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        guard !name.isEmpty else { return nil }
        return Command(action: action, machine: name)
    }

    @MainActor
    static func machine(named name: String, in library: VMLibrary) -> VMInstance? {
        if let id = UUID(uuidString: name), let vm = library.vm(with: id) { return vm }
        return library.vms.first { $0.config.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    /// A web page could open `orbit://start/…` without the user meaning to start anything.
    @MainActor
    static func confirmStart(_ vm: VMInstance) -> Bool {
        if UserDefaults.standard.bool(forKey: PreferenceKey.trustsOrbitLinks) { return true }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Start “\(vm.config.name)”?"
        alert.informativeText = "A link or the orbit command asked Orbit to start this machine. If you didn't just do that, click Cancel."
        alert.addButton(withTitle: "Start")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again for links and the orbit command"
        let answer = alert.runModal()
        if answer == .alertFirstButtonReturn, alert.suppressionButton?.state == .on {
            UserDefaults.standard.set(true, forKey: PreferenceKey.trustsOrbitLinks)
        }
        return answer == .alertFirstButtonReturn
    }

    @MainActor
    static func handle(_ url: URL, library: VMLibrary) async {
        guard let command = parse(url) else {
            Log.library.error("Ignored an unsupported orbit:// link")
            return
        }
        guard let vm = machine(named: command.machine, in: library) else {
            Log.library.error("orbit:// link names a machine that doesn't exist")
            return
        }
        if command.action == .start || command.action == .ssh, vm.state == .stopped, !confirmStart(vm) {
            return
        }
        switch command.action {
        case .show:
            AppRouter.shared.selection = vm.id
            AppRouter.shared.showLibrary()
        case .start:
            if vm.state == .stopped { await vm.start() }
        case .suspend:
            if vm.state == .running, vm.canSuspend { await vm.suspend() }
        case .ssh:
            if vm.state == .stopped { await vm.start() }
            // the guest needs a moment to boot and get an address
            for _ in 0..<60 where vm.guestIPAddress == nil && vm.config.engine == .apple {
                try? await Task.sleep(for: .seconds(1))
            }
            VMActions.openTerminal(vm)
        }
    }
}

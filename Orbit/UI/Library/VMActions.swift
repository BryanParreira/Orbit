import SwiftUI

/// Actions shared by the sidebar, detail view, menu bar and display window.
@MainActor
enum VMActions {
    static func startAndShow(_ vm: VMInstance, openWindow: OpenWindowAction, options: StartOptions = []) async {
        guard vm.installStatus == nil else { return }
        if vm.hasEmbeddedDisplay {
            openWindow(id: SceneID.display, value: vm.id)
        }
        switch vm.state {
        case .stopped: await vm.start(options: options)
        case .paused: await vm.resume()
        default: break
        }
        if !vm.hasEmbeddedDisplay {
            (vm.backend as? QEMUBackend)?.bringToFront()
        }
    }

    /// Go back to `snapshot` after the user confirms; the current state is replaced.
    static func confirmRevert(_ vm: VMInstance, to snapshot: VMSnapshot) {
        let alert = NSAlert()
        alert.messageText = "Revert “\(vm.config.name)” to “\(snapshot.name)”?"
        alert.informativeText = vm.state.isActive
            ? "The machine is turned off and everything since that snapshot is lost. Take a snapshot first to keep it."
            : "Everything since that snapshot is lost. Take a snapshot first to keep it."
        alert.addButton(withTitle: "Revert")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { await vm.restore(snapshot) }
    }

    /// Opens the delete sheet, which shows what will be removed before anything happens.
    static func confirmDelete(_ vm: VMInstance, library: VMLibrary) {
        AppRouter.shared.showLibrary()
        AppRouter.shared.deleting = vm
    }

    /// Ask for a folder to keep machines in, on any drive.
    static func chooseFolder(message: String, prompt: String, startingAt directory: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.message = message
        panel.prompt = prompt
        panel.directoryURL = directory
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Move a machine to a folder the user picks, such as an external drive.
    static func move(_ vm: VMInstance, library: VMLibrary) {
        guard let folder = chooseFolder(message: "Choose where to keep “\(vm.config.name)”. Everything it uses moves with it.",
                                        prompt: "Move Here", startingAt: vm.bundle.url.deletingLastPathComponent()) else { return }
        Task {
            do {
                let moved = try await library.move(vm, to: folder)
                if AppRouter.shared.selection == vm.id { AppRouter.shared.selection = moved.id }
            } catch {
                vm.report(error)
            }
        }
    }

    static func moveToLibrary(_ vm: VMInstance, library: VMLibrary) {
        Task {
            do {
                try await library.move(vm, to: library.rootURL)
            } catch {
                vm.report(error)
            }
        }
    }

    /// Copy a machine to a folder the user picks, and reveal the result.
    static func backUp(_ vm: VMInstance, library: VMLibrary) {
        guard let folder = chooseFolder(message: "Choose where to save a backup of “\(vm.config.name)”. Use another drive to be safe from a disk failure.",
                                        prompt: "Back Up Here") else { return }
        Task {
            do {
                let backup = try await library.backUp(vm, to: folder)
                Notifier.post(title: "Backup of “\(vm.config.name)” finished", body: backup.lastPathComponent)
                NSWorkspace.shared.activateFileViewerSelecting([backup])
            } catch {
                vm.report(error)
            }
        }
    }

    static func exportArchive(_ vm: VMInstance, library: VMLibrary) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(vm.config.name).\(VMBundle.fileExtension).zip"
        panel.message = "Export “\(vm.config.name)” as one file to open on another Mac. Snapshots and saved memory are left out."
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let file = try await library.exportArchive(vm, to: url)
                Notifier.post(title: "Exported “\(vm.config.name)”", body: file.lastPathComponent)
                NSWorkspace.shared.activateFileViewerSelecting([file])
            } catch {
                vm.report(error)
            }
        }
    }

    static func createFromTemplate(_ template: VMInstance, library: VMLibrary) {
        Task {
            do {
                let machine = try await library.createFromTemplate(template)
                AppRouter.shared.selection = machine.id
            } catch {
                template.report(error)
            }
        }
    }

    static func cloneSnapshot(_ snapshot: VMSnapshot, of vm: VMInstance, library: VMLibrary) {
        Task {
            do {
                let copy = try await library.cloneFromSnapshot(snapshot, of: vm)
                AppRouter.shared.selection = copy.id
            } catch {
                vm.report(error)
            }
        }
    }

    static func duplicate(_ vm: VMInstance, library: VMLibrary) {
        Task {
            do {
                let copy = try await library.duplicate(vm)
                AppRouter.shared.selection = copy.id
            } catch {
                vm.report(error)
            }
        }
    }
}

extension VMActions {
    /// ssh into the machine from Terminal; says what's wrong when it can't.
    static func openTerminal(_ vm: VMInstance) {
        do {
            try SSHAccess.openTerminal(for: vm)
        } catch {
            vm.lastError = error.localizedDescription
        }
    }
}

struct VMActionsMenu: View {
    let vm: VMInstance
    @Environment(VMLibrary.self) private var library
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            switch vm.state {
            case .stopped:
                Button("Start", systemImage: "play.fill") { Task { await VMActions.startAndShow(vm, openWindow: openWindow) } }
                    .disabled(vm.installStatus != nil)
                Menu("Start Options") {
                    Button("Disposable Session", systemImage: "trash.slash") {
                        Task { await VMActions.startAndShow(vm, openWindow: openWindow, options: .disposable) }
                    }
                    if vm.hasSavedState {
                        Button("Cold Boot (discard saved state)", systemImage: "snowflake") {
                            Task { await VMActions.startAndShow(vm, openWindow: openWindow, options: .coldBoot) }
                        }
                    }
                    if vm.config.guestOS == .macOS {
                        Button("Recovery Mode", systemImage: "lifepreserver") {
                            Task { await VMActions.startAndShow(vm, openWindow: openWindow, options: .recovery) }
                        }
                    }
                }
            case .paused:
                Button("Resume", systemImage: "play.fill") { Task { await vm.resume() } }
                Button("Shut Down", systemImage: "power") { Task { await vm.requestStop() } }
            case .running:
                if vm.hasEmbeddedDisplay {
                    Button("Show Display", systemImage: "display") { openWindow(id: SceneID.display, value: vm.id) }
                }
                if vm.config.guestOS != .windows {
                    Button("Open in Terminal", systemImage: "terminal") { VMActions.openTerminal(vm) }
                }
                Button("Pause", systemImage: "pause.fill") { Task { await vm.pause() } }
                if vm.canSuspend {
                    Button("Suspend", systemImage: "moon.zzz.fill") { Task { await vm.suspend() } }
                }
                Button("Shut Down", systemImage: "power") { Task { await vm.requestStop() } }
                Button("Force Stop", systemImage: "bolt.slash.fill") { Task { await vm.forceStop() } }
            default:
                Button("Force Stop", systemImage: "bolt.slash.fill") { Task { await vm.forceStop() } }
                    .disabled(vm.state == .installing)
            }
            Divider()
            if vm.config.isTemplate {
                Button("New Machine from Template", systemImage: "plus.rectangle.on.rectangle") { VMActions.createFromTemplate(vm, library: library) }
            }
            Button("Duplicate", systemImage: "plus.square.on.square") { VMActions.duplicate(vm, library: library) }
                .disabled(vm.state.isActive)
            Button(vm.config.isTemplate ? "Stop Using as Template" : "Use as Template", systemImage: "square.on.square.dashed") {
                vm.config.isTemplate.toggle()
            }
            Menu("Lab", systemImage: "square.stack.3d.up") {
                ForEach(LabStore.shared.labs) { lab in
                    Button(lab.name) { LabStore.shared.add(vm, to: lab.id) }
                        .disabled(vm.config.network.labID == lab.id && vm.config.network.mode == .lab)
                }
                Button("New Lab with This Machine") {
                    let lab = LabStore.shared.create(named: "\(vm.config.name) Lab")
                    LabStore.shared.add(vm, to: lab.id)
                    AppRouter.shared.selection = lab.id
                }
                if vm.config.network.mode == .lab {
                    Divider()
                    Button("Remove from Lab") { LabStore.shared.remove(vm) }
                }
            }
            .disabled(vm.state.isActive)
            Button("Move…", systemImage: "externaldrive") { VMActions.move(vm, library: library) }
                .disabled(vm.state.isActive || vm.installStatus != nil)
            if library.isOutsideLibrary(vm) {
                Button("Move to Library", systemImage: "tray.and.arrow.down") { VMActions.moveToLibrary(vm, library: library) }
                    .disabled(vm.state.isActive || vm.installStatus != nil)
            }
            Button("Back Up…", systemImage: "externaldrive.badge.timemachine") { VMActions.backUp(vm, library: library) }
                .disabled(vm.state.isActive || vm.installStatus != nil)
            Button("Export as File…", systemImage: "square.and.arrow.up") { VMActions.exportArchive(vm, library: library) }
                .disabled(vm.state.isActive || vm.installStatus != nil)
            Button("Show in Finder", systemImage: "folder") { library.revealInFinder(vm) }
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { VMActions.confirmDelete(vm, library: library) }
                .disabled(vm.state == .installing)
        }
    }
}

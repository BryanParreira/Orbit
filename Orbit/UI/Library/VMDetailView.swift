import SwiftUI

struct VMDetailView: View {
    let vm: VMInstance
    @Environment(AppRouter.self) private var router

    var body: some View {
        @Bindable var router = router
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HeaderView(vm: vm)
                PreviewView(vm: vm)
                Banners(vm: vm)
                OverviewGrid(vm: vm)
                SnapshotsSection(vm: vm)
                NotesSection(vm: vm)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: 1000)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        // the header shows the name; the window keeps it for the Window menu and Mission Control
        .navigationTitle(vm.config.name)
        .toolbar(removing: .title)
        .inspector(isPresented: $router.isShowingInspector) {
            VMSettingsView(vm: vm)
                .inspectorColumnWidth(min: 330, ideal: 370, max: 480)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    router.isShowingInspector.toggle()
                } label: {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }
                .help("Settings (⌘I)")
            }
        }
        .errorAlert(for: vm)
    }
}

// MARK: - Header

private struct HeaderView: View {
    let vm: VMInstance

    var body: some View {
        // actions move under the title when the pane is narrow (sidebar and inspector both open)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                identity
                Spacer(minLength: 16)
                ActionBar(vm: vm)
            }
            VStack(alignment: .leading, spacing: 14) {
                identity
                ActionBar(vm: vm)
            }
        }
    }

    private var identity: some View {
        HStack(alignment: .center, spacing: 16) {
            OSArtwork(config: vm.config, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(vm.config.name)
                    .font(.system(size: 26, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 8) {
                    StatusDot(state: vm.state)
                    Text(statusText)
                    if let since = vm.startedAt, vm.state == .running {
                        Text("·")
                        UptimeText(since: since)
                    }
                    Text("·")
                    Text(subtitle)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
    }

    private var statusText: String {
        if let status = vm.installStatus { return status }
        if vm.state == .stopped && vm.hasSavedState { return "Suspended" }
        return vm.isDisposableRun ? "\(vm.state.label) · Disposable" : vm.state.label
    }

    private var subtitle: String {
        var parts = [vm.config.guestOS.displayName]
        switch vm.config.engine {
        case .apple: parts.append("Apple Virtualization")
        case .qemu: parts.append(vm.config.architecture.isNative ? "QEMU · HVF" : "QEMU · Emulated")
        }
        return parts.joined(separator: " · ")
    }
}

private struct ActionBar: View {
    let vm: VMInstance
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                switch vm.state {
                case .stopped:
                    Button { Task { await VMActions.startAndShow(vm, openWindow: openWindow) } } label: {
                        Label(vm.hasSavedState ? "Resume" : "Start", systemImage: "play.fill")
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(vm.installStatus != nil)
                case .running:
                    if vm.hasEmbeddedDisplay {
                        Button { openWindow(id: SceneID.display, value: vm.id) } label: {
                            Label("Open", systemImage: "macwindow").padding(.horizontal, 4)
                        }
                        .buttonStyle(.glassProminent)
                    }
                    if vm.config.guestOS != .windows {
                        Button { VMActions.openTerminal(vm) } label: {
                            Image(systemName: "terminal").frame(width: 18, height: 18)
                        }
                        .help("Open in Terminal (ssh)")
                        .accessibilityLabel("Open in Terminal")
                    }
                    iconButton("Pause", "pause.fill") { await vm.pause() }
                    if vm.canSuspend && !vm.isDisposableRun {
                        iconButton("Suspend", "moon.fill") { await vm.suspend() }
                    }
                    iconButton("Shut Down", "power") { await vm.requestStop() }
                case .paused:
                    Button { Task { await vm.resume() } } label: {
                        Label("Resume", systemImage: "play.fill").padding(.horizontal, 4)
                    }
                    .buttonStyle(.glassProminent)
                    iconButton("Stop", "stop.fill") { await vm.forceStop() }
                default:
                    iconButton("Force Stop", "stop.fill") { await vm.forceStop() }
                        .disabled(vm.state == .installing)
                }
                Menu {
                    VMActionsMenu(vm: vm)
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 18, height: 18)
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.glass)
                .fixedSize()
            }
            .buttonStyle(.glass)
            .controlSize(.large)
        }
        .tint(Theme.ink)
    }

    private func iconButton(_ title: String, _ symbol: String, action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            Image(systemName: symbol).frame(width: 18, height: 18)
        }
        .help(title)
        .accessibilityLabel(title)
    }
}

// MARK: - Preview

/// The guest's screen in a quiet bezel; the last frame when stopped.
private struct PreviewView: View {
    let vm: VMInstance
    @Environment(\.openWindow) private var openWindow
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.heroRadius, style: .continuous)
        Color.black
            .frame(maxWidth: .infinity)
            .frame(height: 380)
            .overlay { screen }
            .overlay { center }
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.white.opacity(0.08)) }
            .shadow(color: .black.opacity(0.22), radius: 24, y: 12)
            .onHover { hovering = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(vm.config.name) screen, \(vm.state.label)")
            .onTapGesture(count: 2) {
                Task { await VMActions.startAndShow(vm, openWindow: openWindow) }
            }
    }

    @ViewBuilder
    private var screen: some View {
        if let image = vm.screenshot {
            // fit, not fill: the whole guest screen, letterboxed, never cropped
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .opacity(vm.state == .running ? 1 : 0.45)
                .grayscale(vm.state == .running ? 0 : 1)
        } else {
            ZStack {
                RadialGradient(colors: [Color.white.opacity(0.07), .clear], center: .center, startRadius: 0, endRadius: 420)
                // the progress card sits where the logo is; behind its glass the logo shows as a smudge
                if vm.installStatus == nil && vm.state != .installing {
                    OSArtwork(config: vm.config, size: 76)
                        .environment(\.colorScheme, .dark)
                        .opacity(0.9)
                }
            }
        }
    }

    @ViewBuilder
    private var center: some View {
        if vm.installStatus != nil || vm.state == .installing {
            InstallProgressCard(vm: vm)
                .environment(\.colorScheme, .dark)
        } else if vm.state == .stopped || vm.state == .paused {
            Button {
                Task { await VMActions.startAndShow(vm, openWindow: openWindow) }
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .offset(x: 2)
                    .frame(width: 72, height: 72)
                    .background(Circle().fill(.white.opacity(hovering ? 0.2 : 0.12)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .scaleEffect(hovering ? 1.05 : 1)
            .animation(.spring(duration: 0.3), value: hovering)
            .help(vm.hasSavedState ? "Resume where you left off" : "Start")
            .accessibilityLabel(vm.hasSavedState ? "Resume \(vm.config.name)" : "Start \(vm.config.name)")
        } else if vm.state == .running && vm.hasEmbeddedDisplay {
            Button {
                openWindow(id: SceneID.display, value: vm.id)
            } label: {
                Label("Open Display", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 16).padding(.vertical, 9)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .glassEffect(.regular.interactive(), in: .capsule)
            .environment(\.colorScheme, .dark)
            .opacity(hovering ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: hovering)
        } else if vm.state.isBusy {
            ProgressView().controlSize(.large).tint(.white)
        }
    }
}

private struct InstallProgressCard: View {
    let vm: VMInstance

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(vm.installStatus ?? "Installing…")
                .font(.headline)
            if let download = vm.activeDownload {
                ProgressView(value: download.fraction)
                HStack {
                    Text("\(download.receivedBytes.formattedBytes) of \(download.expectedBytes > 0 ? download.expectedBytes.formattedBytes : "…")")
                    Spacer()
                    if download.isReconnecting {
                        Text("Connection dropped, reconnecting…")
                    } else if download.bytesPerSecond > 0 {
                        Text("\(Int64(download.bytesPerSecond).formattedBytes)/s")
                    }
                    if let eta = download.etaSeconds {
                        Text("· \(eta.formattedDuration)")
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                Button("Cancel") { download.cancel() }
                    .controlSize(.small)
            } else if let progress = vm.installProgress {
                ProgressView(value: progress)
                HStack {
                    Text("\(Int(progress * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { vm.cancelInstallation() }
                        .controlSize(.small)
                }
            } else {
                ProgressView().progressViewStyle(.linear)
            }
        }
        .tint(.white)
        .frame(width: 340)
        .padding(18)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}

// MARK: - Banners

private struct Banners: View {
    let vm: VMInstance

    var body: some View {
        let items = VStack(spacing: 8) {
            if vm.hasSavedState && vm.state == .stopped {
                Banner(symbol: "moon.fill", title: "Suspended",
                       message: "Memory is saved. Start resumes exactly where you left off.") {
                    Button("Discard") { vm.discardSavedState() }
                }
            }
            if vm.config.installerMedia != nil, vm.state == .running, vm.installStatus == nil,
               let started = vm.startedAt, Date().timeIntervalSince(started) < 300,
               let note = OSTemplate.template(id: vm.config.templateID)?.firstBootNote {
                Banner(symbol: "clock", title: "Starting the installer", message: note, wraps: true) { EmptyView() }
            }
            if let installer = vm.config.installerMedia, vm.installStatus == nil {
                Banner(symbol: "opticaldisc", title: "Installer attached",
                       message: URL(fileURLWithPath: installer.path).lastPathComponent) {
                    InstallGuideButton(vm: vm)
                    Button("Eject") { vm.ejectInstaller() }
                        .disabled(vm.state.isActive)
                        .help(vm.state.isActive ? "Shut down to eject" : "Remove the installer once the OS is installed")
                }
            }
            if vm.config.engine == .qemu && !HostInfo.isQEMUInstalled {
                Banner(symbol: "shippingbox", title: "QEMU required",
                       message: "Install it from Settings → Engines, or run brew install qemu.") {
                    SettingsLink { Text("Settings") }
                }
            } else if vm.config.engine == .qemu && vm.config.qemu.tpm && HostInfo.swtpm == nil {
                Banner(symbol: "shippingbox", title: "swtpm required",
                       message: "This machine was set up with a TPM chip, which needs swtpm. Run brew install swtpm in Terminal.") {
                    SettingsLink { Text("Settings") }
                }
            }
        }
        items
    }
}

private struct Banner<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String
    /// Longer explanations wrap instead of being cut off.
    var wraps = false
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 22)
            Text(title).font(.callout.weight(.semibold))
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(wraps ? 4 : 1)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: wraps)
            Spacer()
            actions.controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .surface(radius: 12)
    }
}

// MARK: - Overview

private struct OverviewGrid: View {
    let vm: VMInstance
    @Environment(VMLibrary.self) private var library

    private var drive: String {
        (try? vm.bundle.url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? "This Mac"
    }

    private var folder: String {
        guard library.isOutsideLibrary(vm) else { return "Orbit library" }
        return (vm.bundle.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    var body: some View {
        let c = vm.config
        let diskTotal = Int64(c.totalDiskGiB) * 1_073_741_824
        Card(title: "Overview") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], spacing: 12) {
                SpecTile(symbol: "cpu", caption: "Processor", value: "\(c.cpuCount) cores",
                         detail: vm.hostCPUPercent.map { "Using \(Int($0.rounded()))% of one core" }
                            ?? c.architecture.displayName + (c.architecture.isNative ? " · native" : " · emulated"),
                         usage: vm.hostCPUPercent.map { min(1, $0 / 100 / Double(max(1, c.cpuCount))) },
                         history: vm.cpuHistory)
                SpecTile(symbol: "memorychip", caption: "Memory", value: c.memoryMiB.formattedMemory,
                         detail: vm.hostResidentBytes.map { "\($0.formattedBytes) in use on this Mac" }
                            ?? "of \(HostInfo.memoryMiB.formattedMemory) on this Mac",
                         usage: vm.hostResidentBytes.map { Double($0) / Double(max(1, c.memoryMiB) * 1_048_576) }
                            ?? Double(c.memoryMiB) / Double(max(1, HostInfo.memoryMiB)),
                         history: vm.memoryHistory)
                SpecTile(symbol: "internaldrive", caption: "Storage", value: vm.diskUsageBytes.formattedBytes,
                         detail: "used of \(c.totalDiskGiB) GB",
                         usage: diskTotal > 0 ? Double(vm.diskUsageBytes) / Double(diskTotal) : nil)
                SpecTile(symbol: "network", caption: "Network", value: c.network.mode.displayName,
                         detail: vm.guestIPAddress.map { "IP \($0)" } ?? (c.network.mode == .none ? nil : c.network.macAddress))
                    .contentShape(.rect)
                    .contextMenu {
                        if let ip = vm.guestIPAddress {
                            Button("Copy IP Address") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(ip, forType: .string)
                            }
                        }
                        Button("Copy MAC Address") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(c.network.macAddress, forType: .string)
                        }
                    }
                    .help(vm.guestIPAddress == nil ? "The machine's address appears here once it is running" : "Control-click to copy the address")
                SpecTile(symbol: "display", caption: "Display", value: "\(c.display.widthPixels) × \(c.display.heightPixels)",
                         detail: c.display.dynamicResolution ? "Follows window size" : "Fixed")
                SpecTile(symbol: "bolt", caption: "Engine", value: c.engine == .apple ? "Apple Virtualization" : "QEMU",
                         detail: "\(c.diskPerformance.displayName) disk I/O")
                SpecTile(symbol: "externaldrive", caption: "Location", value: drive, detail: folder)
                    .contentShape(.rect)
                    .onTapGesture { library.revealInFinder(vm) }
                    .help("Show in Finder. To keep it somewhere else, choose Move… from the machine's menu.")
            }
        }
    }
}

// MARK: - Snapshots

private struct SnapshotsSection: View {
    let vm: VMInstance
    @State private var isNaming = false
    @State private var name = ""

    private var canSnapshot: Bool {
        !vm.state.isBusy && vm.installStatus == nil && !(vm.state.isActive && !vm.canSuspend) && !vm.isDisposableRun
    }

    var body: some View {
        Card(title: "Snapshots") {
            Button {
                name = Date.now.formatted(date: .abbreviated, time: .shortened)
                isNaming = true
            } label: {
                Label("Take Snapshot", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            .disabled(!canSnapshot)
        } content: {
            if vm.snapshots.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "square.stack.3d.up")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No snapshots").font(.callout.weight(.medium))
                        Text("Instant APFS clones. They use no space until the machine changes.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .surface()
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 14) {
                        ForEach(vm.snapshots) { snapshot in
                            SnapshotThumb(vm: vm, snapshot: snapshot)
                        }
                    }
                    .padding(.bottom, 4)
                }
                .scrollIndicators(.hidden)
            }
        }
        .alert("New Snapshot", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Take Snapshot") { Task { await vm.takeSnapshot(named: name) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(vm.state.isActive ? "The machine pauses for a moment while its memory is saved." : "Captures the disks as they are now.")
        }
    }
}

private struct SnapshotThumb: View {
    let vm: VMInstance
    let snapshot: VMSnapshot
    @State private var confirmRestore = false
    @State private var hovering = false
    @State private var isEditingNote = false
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Color.black
                if let image = NSImage(contentsOf: SnapshotStore.screenshotURL(for: snapshot, in: vm.bundle)) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    OSArtwork(config: vm.config, size: 32).environment(\.colorScheme, .dark)
                }
            }
            .frame(width: 176, height: 110)
            .clipShape(.rect(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline)
            }
            .overlay(alignment: .bottomTrailing) {
                if hovering {
                    Button("Restore") { confirmRestore = true }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .environment(\.colorScheme, .dark)
                        .padding(6)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(snapshot.name).font(.callout.weight(.medium)).lineLimit(1)
                    if snapshot.locked {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .help("Locked: never removed automatically")
                    }
                    if snapshot.includesMemory {
                        Image(systemName: "memorychip")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .help("Includes memory: restores to the running state")
                    }
                }
                Text(snapshot.createdAt, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let text = snapshot.note {
                    Text(text).font(.caption).foregroundStyle(.tertiary).lineLimit(2)
                }
            }
        }
        .frame(width: 176)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Restore…", systemImage: "clock.arrow.circlepath") { confirmRestore = true }
            Button(snapshot.note == nil ? "Add Note…" : "Edit Note…", systemImage: "note.text") {
                note = snapshot.note ?? ""
                isEditingNote = true
            }
            Button(snapshot.locked ? "Unlock" : "Lock", systemImage: snapshot.locked ? "lock.open" : "lock") {
                vm.edit(snapshot, locked: !snapshot.locked)
            }
            Button("Clone to New Machine", systemImage: "square.on.square") {
                VMActions.cloneSnapshot(snapshot, of: vm, library: .shared)
            }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { vm.delete(snapshot) }
                .disabled(snapshot.locked)
        }
        .alert("Note for “\(snapshot.name)”", isPresented: $isEditingNote) {
            TextField("What this snapshot is for", text: $note)
            Button("Save") { vm.edit(snapshot, note: note) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Restore “\(snapshot.name)”?", isPresented: $confirmRestore) {
            Button("Restore", role: .destructive) { Task { await vm.restore(snapshot) } }
        } message: {
            Text("The machine's current state is replaced. Take a snapshot first to keep it.")
        }
    }
}

// MARK: - Notes

private struct NotesSection: View {
    let vm: VMInstance

    var body: some View {
        @Bindable var vm = vm
        Card(title: "Notes") {
            TextField("What this machine is for, login hints, setup steps…", text: $vm.config.notes, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(3...12)
                .padding(14)
                .surface()
        }
    }
}

// MARK: - Error alert

extension View {
    func errorAlert(for vm: VMInstance) -> some View {
        modifier(ErrorAlert(vm: vm))
    }
}

private struct ErrorAlert: ViewModifier {
    let vm: VMInstance
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    /// Offer the fix when the message points at one.
    private var suggestsSettings: Bool {
        guard let text = vm.lastError else { return false }
        return text.contains("Settings") || text.localizedCaseInsensitiveContains("free up space") || text.contains("disk is full")
    }

    func body(content: Content) -> some View {
        content.alert("“\(vm.config.name)” needs attention",
                      isPresented: Binding(get: { vm.lastError != nil }, set: { if !$0 { vm.lastError = nil } })) {
            Button("OK", role: .cancel) { vm.lastError = nil }
            if suggestsSettings {
                Button(vm.lastError?.contains("(⌘I)") == true ? "Open Machine Settings" : "Open Storage Settings") {
                    let machineSettings = vm.lastError?.contains("(⌘I)") == true
                    vm.lastError = nil
                    if machineSettings {
                        AppRouter.shared.showLibrary()
                        AppRouter.shared.selection = vm.id
                        AppRouter.shared.isShowingInspector = true
                    } else {
                        openSettings()
                    }
                }
            }
            Button("Export Diagnostics…") {
                vm.lastError = nil
                Diagnostics.export(library: .shared)
            }
        } message: {
            Text(vm.lastError ?? "")
        }
    }
}

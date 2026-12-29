import SwiftUI
import Virtualization

/// Live inspector instead of UTM's modal settings dialog: edits save automatically.
struct VMSettingsView: View {
    let vm: VMInstance

    var body: some View {
        @Bindable var vm = vm
        Form {
            Section {
                SummaryHeader(vm: vm)
            }
            GeneralSection(config: $vm.config)
            SystemSection(config: $vm.config)
            DisplaySection(config: $vm.config)
            StorageSection(vm: vm)
            NetworkSection(config: $vm.config)
            SharingSection(config: $vm.config)
            AdvancedSection(vm: vm, config: $vm.config)
        }
        .formStyle(.grouped)
    }
}

/// Who this machine is, at a glance, and whether edits apply now or on next start.
private struct SummaryHeader: View {
    let vm: VMInstance

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                OSArtwork(config: vm.config, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.config.name).font(.headline).lineLimit(1)
                    Text("\(vm.config.guestOS.displayName) · \(vm.config.engine == .apple ? "Native" : "QEMU") · \(vm.config.specLine)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if vm.state.isActive {
                Label("Changes apply the next time the machine starts. Shared folders and text size update right away.", systemImage: "clock.arrow.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if vm.hasSavedState {
                Label("Suspended. Changing processor, memory or storage makes the next start a fresh boot.", systemImage: "moon")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Label("Changes save automatically.", systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct GeneralSection: View {
    @Binding var config: VMConfiguration
    @State private var tagText = ""

    var body: some View {
        Section("General") {
            TextField("Name", text: $config.name)
            TextField("Tags", text: $tagText, prompt: Text("work, testing, client-x"))
                .onAppear { tagText = config.tags.joined(separator: ", ") }
                .onChange(of: tagText) {
                    config.tags = tagText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                }
            Toggle(isOn: $config.isTemplate) {
                Text("Use as a template")
                Text("Right-click it for New Machine from Template: an instant clone with its own identity.")
            }
            LabeledContent("Engine", value: config.engine.displayName)
            LabeledContent("Guest", value: "\(config.guestOS.displayName) · \(config.architecture.displayName)")
            if config.engine == .qemu {
                Picker("Guest type", selection: $config.guestOS) {
                    ForEach([GuestOS.linux, .windows, .other]) { Text($0.displayName).tag($0) }
                }
            }
        }
    }
}

/// Ready-made sizes so nobody has to reason about cores and gigabytes to get started.
private enum PerformancePreset: CaseIterable, Identifiable {
    case light, balanced, maximum
    var id: Self { self }

    var title: String {
        switch self {
        case .light: "Light"
        case .balanced: "Balanced"
        case .maximum: "Maximum"
        }
    }

    func values(for os: GuestOS) -> (cpus: Int, memory: Int) {
        switch self {
        case .light: (2, os == .macOS || os == .windows ? 4096 : 2048)
        case .balanced: (HostInfo.recommendedCPUs, HostInfo.recommendedMemoryMiB(for: os))
        case .maximum: (HostInfo.maxCPUs, HostInfo.maxMemoryMiB)
        }
    }
}

private struct SystemSection: View {
    @Binding var config: VMConfiguration

    private var current: PerformancePreset? {
        PerformancePreset.allCases.first {
            let v = $0.values(for: config.guestOS)
            return v.cpus == config.cpuCount && v.memory == config.memoryMiB
        }
    }

    var body: some View {
        Section {
            // label above the control: a segmented picker beside its label can be wider than the
            // inspector, which makes the split view fight over column widths
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Performance")
                    Spacer()
                    if current == nil { Text("Custom").font(.caption).foregroundStyle(.secondary) }
                }
                Picker("Performance", selection: Binding(
                    get: { current },
                    set: { preset in
                        guard let preset else { return }
                        let v = preset.values(for: config.guestOS)
                        config.cpuCount = v.cpus
                        config.memoryMiB = v.memory
                    })) {
                    ForEach(PerformancePreset.allCases) { Text($0.title).tag(Optional($0)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            ResourceSlider(title: "CPU cores", symbol: "cpu", value: $config.cpuCount, range: 1...HostInfo.maxCPUs,
                           recommended: HostInfo.recommendedCPUs)
            ResourceSlider(title: "Memory", symbol: "memorychip", value: $config.memoryMiB, range: 1024...HostInfo.maxMemoryMiB, step: 512,
                           recommended: HostInfo.recommendedMemoryMiB(for: config.guestOS), format: { $0.formattedMemory })
            if config.engine == .apple && config.guestOS == .linux {
                Toggle(isOn: $config.nestedVirtualization) {
                    Text("Nested virtualization")
                    Text(HostInfo.supportsNestedVirtualization ? "Run KVM inside the guest." : "Requires an M3 or newer chip.")
                }
                .disabled(!HostInfo.supportsNestedVirtualization)
            }
        } header: {
            Text("System")
        } footer: {
            Text("This Mac has \(HostInfo.totalCPUs) cores (\(HostInfo.performanceCores) performance) and \(HostInfo.memoryMiB.formattedMemory). Maximum leaves enough for macOS.")
        }
    }
}

private struct DisplaySection: View {
    @Binding var config: VMConfiguration

    private static let presets: [(String, Int, Int)] = [
        ("1280 × 800", 1280, 800), ("1920 × 1080", 1920, 1080), ("1920 × 1200", 1920, 1200),
        ("2560 × 1440", 2560, 1440), ("2560 × 1600", 2560, 1600), ("2880 × 1800 (Retina)", 2880, 1800),
        ("3840 × 2160 (4K)", 3840, 2160),
    ]

    private var isMac: Bool { config.guestOS == .macOS }
    private var followsWindow: Bool { config.engine == .apple && config.display.dynamicResolution }

    var body: some View {
        Section {
            if config.engine == .apple && !isMac {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Text size")
                    Picker("Text size", selection: Binding(get: { config.display.effectiveScaling }, set: { config.display.scaling = $0 })) {
                        Text("Sharp").tag(DisplayScaling.sharp)
                        Text("Medium").tag(DisplayScaling.balanced)
                        Text("Large").tag(DisplayScaling.large)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(!followsWindow)
                    Text(followsWindow ? config.display.effectiveScaling.detail : "Turn on “Resize with window” to choose a text size.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if config.engine == .apple {
                Toggle(isOn: $config.display.dynamicResolution) {
                    Text("Resize with window")
                    Text("The guest's screen follows the window as you resize it.")
                }
            }
            if !followsWindow || isMac {
                Picker(isMac && followsWindow ? "Starting resolution" : "Resolution", selection: Binding(
                    get: { "\(config.display.widthPixels)x\(config.display.heightPixels)" },
                    set: { value in
                        let parts = value.split(separator: "x").compactMap { Int($0) }
                        if parts.count == 2 { config.display.widthPixels = parts[0]; config.display.heightPixels = parts[1] }
                    })) {
                    ForEach(Self.presets, id: \.0) { preset in
                        Text(preset.0).tag("\(preset.1)x\(preset.2)")
                    }
                    if !Self.presets.contains(where: { $0.1 == config.display.widthPixels && $0.2 == config.display.heightPixels }) {
                        Text("\(config.display.widthPixels) × \(config.display.heightPixels)").tag("\(config.display.widthPixels)x\(config.display.heightPixels)")
                    }
                }
            }
            if isMac {
                Picker("Pixel density", selection: $config.display.pixelsPerInch) {
                    Text("Standard (110 ppi)").tag(110)
                    Text("Retina (220 ppi)").tag(220)
                    if ![110, 220].contains(config.display.pixelsPerInch) {
                        Text("\(config.display.pixelsPerInch) ppi").tag(config.display.pixelsPerInch)
                    }
                }
            }
        } header: {
            Text("Display")
        }
    }
}

private struct StorageSection: View {
    let vm: VMInstance

    private func compact(_ disk: DiskConfiguration) {
        let url = vm.bundle.diskURL(for: disk)
        vm.installStatus = "Compacting…"
        Task {
            defer {
                vm.installStatus = nil
                vm.refreshFileState()
            }
            do {
                let result = try await DiskCompactor.compact(url)
                compactResult = result.reclaimed > 0
                    ? "Gave back \(result.reclaimed.formattedBytes). The disk now uses \(result.after.formattedBytes)."
                    : "Nothing to give back: the disk holds no blocks of zeros."
            } catch {
                vm.report(error)
            }
        }
    }
    @State private var resizing: DiskConfiguration?
    @State private var newSize = 64
    @State private var isPickingInstaller = false
    @State private var isPickingDisk = false
    @State private var confirmRemove: DiskConfiguration?
    @State private var compacting: DiskConfiguration?
    @State private var compactResult: String?

    var body: some View {
        @Bindable var vm = vm
        Section("Storage") {
            ForEach(vm.config.disks.filter { !$0.isRemovable }) { disk in
                LabeledContent {
                    HStack {
                        Text("\(disk.sizeGiB) GB · \(disk.interface.displayName)").foregroundStyle(.secondary)
                        Button("Resize…") {
                            newSize = disk.sizeGiB
                            resizing = disk
                        }
                        // a suspended guest's memory still describes the old size
                        .disabled(vm.state.isActive || !vm.snapshots.isEmpty || vm.hasSavedState)
                        .help(!vm.snapshots.isEmpty ? "Delete snapshots before resizing"
                              : vm.hasSavedState ? "Start and shut down the machine (or discard its saved state) before resizing" : "Grow the disk")
                        Button("Compact…") { compacting = disk }
                            .disabled(vm.state.isActive || vm.installStatus != nil)
                            .help("Give back space the guest no longer uses")
                        if vm.config.disks.filter({ !$0.isRemovable }).count > 1 {
                            Button {
                                confirmRemove = disk
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .disabled(vm.state.isActive)
                            .help("Remove this disk")
                        }
                    }
                } label: {
                    Label(URL(fileURLWithPath: disk.path).lastPathComponent, systemImage: "internaldrive")
                        .lineLimit(1)
                }
            }
            Button("Add Existing Disk…", systemImage: "plus") { isPickingDisk = true }
                .disabled(vm.state.isActive || vm.installStatus != nil || vm.config.guestOS == .macOS)
                .help("QCOW2, VMDK, VDI, VHD(X), RAW or ASIF. Converted automatically when needed.")
            LabeledContent {
                HStack {
                    if let installer = vm.config.installerMedia {
                        Text(URL(fileURLWithPath: installer.path).lastPathComponent)
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Button("Eject") { vm.ejectInstaller() }
                    } else {
                        Text("None").foregroundStyle(.tertiary)
                    }
                    Button("Choose…") { isPickingInstaller = true }
                }
                .disabled(vm.state.isActive)
            } label: {
                Label("Installer / CD", systemImage: "opticaldisc")
            }
            Picker("Disk performance", selection: $vm.config.diskPerformance) {
                ForEach(DiskPerformance.allCases) { Text($0.displayName).tag($0) }
            }
            Text(vm.config.diskPerformance.detail).font(.caption).foregroundStyle(.secondary)
        }
        .fileImporter(isPresented: $isPickingInstaller, allowedContentTypes: FileInspector.openPanelTypes) { result in
            if case .success(let url) = result { vm.attachInstallerChecked(url) }
        }
        .fileImporter(isPresented: $isPickingDisk, allowedContentTypes: FileInspector.openPanelTypes) { result in
            if case .success(let url) = result { Task { await vm.importDisk(url) } }
        }
        .confirmationDialog("Compact this disk?", isPresented: Binding(get: { compacting != nil }, set: { if !$0 { compacting = nil } }), presenting: compacting) { disk in
            Button("Compact") { compact(disk) }
        } message: { _ in
            Text("Orbit rewrites the disk without the blocks that hold only zeros, then swaps it in. It needs room for a second copy while it works and can take a few minutes. Zero the guest's free space first to get back the most.")
        }
        .alert("Disk Compacted", isPresented: Binding(get: { compactResult != nil }, set: { if !$0 { compactResult = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(compactResult ?? "")
        }
        .confirmationDialog("Remove this disk?", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }), presenting: confirmRemove) { disk in
            Button("Move to Trash", role: .destructive) { vm.removeDisk(disk) }
        } message: { _ in
            Text("The disk file is moved to the Trash.")
        }
        .sheet(item: $resizing) { disk in
            ResizeSheet(vm: vm, disk: disk, newSize: $newSize)
        }
    }
}

private struct ResizeSheet: View {
    let vm: VMInstance
    let disk: DiskConfiguration
    @Binding var newSize: Int
    @Environment(\.dismiss) private var dismiss
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Resize Disk").font(.title2.weight(.semibold))
            ResourceSlider(title: "New size", symbol: "internaldrive", value: $newSize, range: disk.sizeGiB...max(disk.sizeGiB + 8, 2048), step: 8, format: { "\($0) GB" })
            Text("Disks can only grow. Afterwards, extend the partition inside the guest (Disk Utility, GParted or diskpart).")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Resize") {
                    working = true
                    Task {
                        do {
                            try await DiskImageService.resize(at: vm.bundle.diskURL(for: disk), toGiB: newSize, currentGiB: disk.sizeGiB)
                            if let index = vm.config.disks.firstIndex(where: { $0.id == disk.id }) {
                                vm.config.disks[index].sizeGiB = newSize
                            }
                            vm.refreshFileState()
                        } catch {
                            vm.report(error)
                        }
                        working = false
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(working || newSize <= disk.sizeGiB)
            }
        }
        .padding(24)
        .frame(width: 420)
    }
}

private struct NetworkSection: View {
    @Binding var config: VMConfiguration

    /// Lab networks are joined from a lab (or the machine's Lab menu), never picked here
    /// without one. QEMU has no shared host-only network; its Host Only is fully isolated.
    private var modes: [NetworkMode] {
        var modes: [NetworkMode] = [.nat, .hostOnly, .bridged, .none]
        if config.network.mode == .lab { modes.append(.lab) }
        return modes
    }

    private var reach: String {
        if config.engine == .qemu && (config.network.mode == .hostOnly || config.network.mode == .lab) {
            return "Isolated: no internet, and no other machines. Only port forwards on this Mac reach it."
        }
        return config.network.mode.reachDescription
    }

    var body: some View {
        Section("Network") {
            Picker("Mode", selection: $config.network.mode) {
                ForEach(modes) { Text($0.displayName).tag($0) }
            }
            if config.network.mode == .lab {
                LabeledContent("Lab", value: config.network.labID.flatMap { LabStore.shared.lab(with: $0)?.name } ?? "None (it won't start)")
            }
            Text(reach).font(.caption).foregroundStyle(.secondary)
            if config.network.mode == .bridged {
                Picker("Interface", selection: Binding(get: { config.network.bridgeInterface ?? "" }, set: { config.network.bridgeInterface = $0.isEmpty ? nil : $0 })) {
                    Text("Automatic").tag("")
                    ForEach(VZBridgedNetworkInterface.networkInterfaces, id: \.identifier) { interface in
                        Text(interface.localizedDisplayName ?? interface.identifier).tag(interface.identifier)
                    }
                }
                BridgeHelperRow()
            }
            if config.network.mode != .none {
                LabeledContent("MAC address") {
                    HStack {
                        Text(config.network.macAddress).font(.body.monospaced()).textSelection(.enabled)
                        Button {
                            config.network.macAddress = NetworkConfiguration.randomMACAddress()
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.borderless)
                        .help("Generate a new address")
                    }
                }
                Toggle("New MAC address on every start", isOn: Binding(
                    get: { config.network.randomizeMACOnStart ?? false },
                    set: { config.network.randomizeMACOnStart = $0 }))
                Text("Networks the guest joins see a different network card each session. A suspended machine keeps its address until it is shut down.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if config.network.mode == .nat || (config.engine == .qemu && config.network.mode != .none && config.network.mode != .bridged) {
                PortForwardEditor(forwards: $config.network.portForwards)
                if !config.network.portForwards.isEmpty {
                    Text(config.network.portForwards.contains(where: \.isExposedToNetwork)
                         ? "Ports marked “Network” can be reached by other devices at this Mac's address. The rest only from this Mac. Changes apply the next time the machine starts."
                         : "Only this Mac can connect (127.0.0.1). Changes apply the next time the machine starts.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Bridged networking needs Orbit's helper, installed once for all machines.
private struct BridgeHelperRow: View {
    @State private var installed = NetworkBridge.isInstalled
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        if installed {
            LabeledContent("Network helper") {
                Button("Remove…") { change { try await NetworkBridge.remove() } }.disabled(working)
            }
            Text("Other devices on your network can reach this machine directly. Changes apply the next time it starts.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Button("Turn On Bridged Networking…") { change { try await NetworkBridge.install() } }.disabled(working)
            Text("macOS asks for an administrator's password once. Orbit then installs a small helper that puts machines on your network, and does nothing else.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if NetworkBridge.shouldUpdateFirst() {
            Label("Update macOS first. On macOS 27.0, a bridged machine has been reported to make the whole Mac restart.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        }
        if let problem {
            Text(problem).font(.caption).foregroundStyle(.red)
        }
    }

    private func change(_ action: @escaping () async throws -> Void) {
        working = true
        problem = nil
        Task {
            do {
                try await action()
            } catch NetworkBridge.Failure.cancelled {
            } catch {
                problem = error.localizedDescription
            }
            installed = NetworkBridge.isInstalled
            working = false
        }
    }
}

private struct PortForwardEditor: View {
    @Binding var forwards: [PortForward]

    /// Binding by id, never by index: rows can be deleted while SwiftUI still holds bindings to them.
    private func binding<Value>(_ id: PortForward.ID, _ keyPath: WritableKeyPath<PortForward, Value>, default value: Value) -> Binding<Value> {
        Binding(
            get: { forwards.first { $0.id == id }?[keyPath: keyPath] ?? value },
            set: { newValue in
                if let i = forwards.firstIndex(where: { $0.id == id }) { forwards[i][keyPath: keyPath] = newValue }
            })
    }

    /// Ports are 1–65535; anything typed outside that is pulled back in.
    private func port(_ id: PortForward.ID, _ keyPath: WritableKeyPath<PortForward, Int>) -> Binding<Int> {
        let raw = binding(id, keyPath, default: 1)
        return Binding(get: { raw.wrappedValue },
                       set: { raw.wrappedValue = min(max($0, PackageValidator.validPorts.lowerBound), PackageValidator.validPorts.upperBound) })
    }

    var body: some View {
        ForEach(forwards) { forward in
            HStack {
                Picker("", selection: binding(forward.id, \.isUDP, default: false)) {
                    Text("TCP").tag(false)
                    Text("UDP").tag(true)
                }
                .labelsHidden()
                .frame(width: 70)
                TextField("Host", value: port(forward.id, \.hostPort), format: .number.grouping(.never))
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                TextField("Guest", value: port(forward.id, \.guestPort), format: .number.grouping(.never))
                Toggle("Network", isOn: Binding(
                    get: { forwards.first { $0.id == forward.id }?.isExposedToNetwork ?? false },
                    set: { value in
                        if let i = forwards.firstIndex(where: { $0.id == forward.id }) { forwards[i].allowsNetworkAccess = value }
                    }))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .help("Let other devices on your network connect to this port, not only this Mac")
                Button(role: .destructive) {
                    forwards.removeAll { $0.id == forward.id }
                } label: {
                    Image(systemName: "minus.circle.fill")
                }
                .buttonStyle(.borderless)
            }
        }
        Button("Add Port Forward", systemImage: "plus") {
            forwards.append(PortForward(hostPort: 2222, guestPort: 22))
        }
    }
}

private struct SharingSection: View {
    @Binding var config: VMConfiguration
    @State private var isPicking = false
    @State private var rosettaInstalling = false

    var body: some View {
        Section("Sharing") {
            ForEach(config.sharedFolders) { folder in
                HStack {
                    Label(folder.name, systemImage: "folder.fill")
                        .help(folder.path)
                    Spacer()
                    Toggle("Read only", isOn: Binding(
                        get: { config.sharedFolders.first { $0.id == folder.id }?.isReadOnly ?? false },
                        set: { value in
                            if let i = config.sharedFolders.firstIndex(where: { $0.id == folder.id }) { config.sharedFolders[i].isReadOnly = value }
                        }))
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                    Button(role: .destructive) {
                        config.sharedFolders.removeAll { $0.id == folder.id }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button("Add Shared Folder…", systemImage: "folder.badge.plus") { isPicking = true }
            if !config.sharedFolders.isEmpty || config.clipboardSharing || config.audioInput {
                Button("Stop Sharing Everything", systemImage: "hand.raised") {
                    config.sharedFolders = []
                    config.clipboardSharing = false
                    config.audioInput = false
                }
                .help("Removes every shared folder and turns off clipboard sharing and the microphone")
            }
            if !config.sharedFolders.isEmpty {
                Text(mountHint).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if config.guestOS != .macOS && config.engine == .apple {
                Toggle(isOn: $config.clipboardSharing) {
                    Text("Clipboard sharing")
                    Text("Needs spice-vdagent in the guest.")
                }
            }
            if config.guestOS == .linux && config.engine == .apple {
                rosettaRow
            }
            Toggle("Sound output", isOn: $config.audioOutput)
            if config.engine == .apple {
                Toggle("Microphone input", isOn: $config.audioInput)
            }
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                config.sharedFolders += urls.map { SharedFolder(path: $0.path) }
            }
        }
    }

    private var mountHint: String {
        switch (config.guestOS, config.engine) {
        case (.macOS, _): "Appears in Finder under My Shared Files."
        case (_, .apple): "sudo mount -t virtiofs share /mnt"
        case (_, .qemu): "sudo mount -t 9p -o trans=virtio share /mnt"
        }
    }

    @ViewBuilder
    private var rosettaRow: some View {
        switch HostInfo.rosettaAvailability {
        case .installed:
            Toggle(isOn: $config.rosetta) {
                Text("Rosetta for Linux")
                Text("Mount with: sudo mount -t virtiofs rosetta /mnt/rosetta")
            }
        case .notInstalled:
            LabeledContent("Rosetta for Linux") {
                Button(rosettaInstalling ? "Installing…" : "Install Rosetta") {
                    rosettaInstalling = true
                    Task {
                        try? await VZLinuxRosettaDirectoryShare.installRosetta()
                        rosettaInstalling = false
                        config.rosetta = HostInfo.rosettaAvailability == .installed
                    }
                }
                .disabled(rosettaInstalling)
            }
        default:
            EmptyView()
        }
    }
}

private struct AdvancedSection: View {
    let vm: VMInstance
    @Binding var config: VMConfiguration
    @State private var extraArgs = ""

    var body: some View {
        Section("Advanced") {
            Toggle(isOn: $config.suspendOnQuit) {
                Text("Suspend when Orbit quits")
                Text("Saves memory to disk and resumes instantly next time.")
            }
            .disabled(config.engine == .qemu)
            Toggle(isOn: $config.requireAuthentication) {
                Text("Require authentication to start")
                Text("Asks for Touch ID or your Mac's password before this machine starts.")
            }
            Toggle(isOn: $config.startWithOrbit) {
                Text("Start when Orbit opens")
                Text("For machines you always want running.")
            }
            if config.guestOS != .windows {
                TextField("Terminal account", text: Binding(get: { config.sshUser ?? "" }, set: { config.sshUser = $0.isEmpty ? nil : $0 }),
                          prompt: Text(NSUserName()))
                Text("The account \"Open in Terminal\" signs in with over ssh. The guest needs an ssh server running.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("ssh key file", text: Binding(get: { config.sshKeyPath ?? "" }, set: { config.sshKeyPath = $0.isEmpty ? nil : $0 }),
                          prompt: Text("~/.ssh/id_ed25519 (optional)"))
            }
            Picker(selection: $config.automaticSnapshots) {
                ForEach(AutomaticSnapshots.allCases) { Text($0.displayName).tag($0) }
            } label: {
                Text("Automatic snapshots")
                Text("Taken as the machine starts. The newest \(AutomaticSnapshots.keep) are kept; each is an instant APFS clone.")
            }
            BackupControls(vm: vm, config: $config)
            ScheduleControls(config: $config)
            Toggle("Boot from installer first", isOn: $config.bootFromInstaller)
                .disabled(config.installerMedia == nil)
            if config.engine == .qemu {
                Toggle(isOn: $config.qemu.tpm) {
                    Text("TPM 2.0")
                    Text(HostInfo.swtpm == nil ? "Needs swtpm (brew install swtpm). Windows installs without one." : "Emulated with swtpm. Don't turn it off after Windows is installed.")
                }
                // without swtpm it can only be turned off, never on
                .disabled(HostInfo.swtpm == nil && !config.qemu.tpm)
                if config.guestOS == .linux {
                    Toggle(isOn: Binding(get: { config.usesMacPointer }, set: { config.qemu.macPointer = $0 })) {
                        Text("Use the Mac's pointer")
                        Text("For Hodor, which then draws none of its own. Other systems would show two. Applies at the next start.")
                    }
                }
                if !config.architecture.isNative {
                    Picker("Translation cache", selection: $config.qemu.tcgCacheMiB) {
                        ForEach([256, 512, 1024, 2048], id: \.self) { Text("\($0) MB").tag($0) }
                    }
                }
                TextField("Extra QEMU arguments", text: $extraArgs, axis: .vertical)
                    .font(.body.monospaced())
                    .onAppear { extraArgs = config.qemu.extraArguments.joined(separator: " ") }
                    .onSubmit { config.qemu.extraArguments = extraArgs.split(separator: " ").map(String.init) }
                    .onChange(of: extraArgs) { config.qemu.extraArguments = extraArgs.split(separator: " ").map(String.init) }
            }
        }
    }
}

/// Where backups go, how often, and the ones Orbit has made.
private struct BackupControls: View {
    let vm: VMInstance
    @Binding var config: VMConfiguration
    @Environment(VMLibrary.self) private var library
    @State private var backups: [VMLibrary.Backup] = []
    @State private var restoring: VMLibrary.Backup?

    private var folderName: String {
        config.backupFolder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Not chosen"
    }

    var body: some View {
        Picker(selection: $config.backupSchedule) {
            ForEach(AutomaticSnapshots.allCases) { Text($0.displayName).tag($0) }
        } label: {
            Text("Automatic backups")
            Text("A full copy in your backup folder after the machine shuts down. The newest \(VMLibrary.scheduledBackupsKept) are kept.")
        }
        .disabled(config.backupFolder == nil)
        LabeledContent("Backup folder") {
            HStack {
                Text(folderName).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                Button("Choose…") {
                    guard let folder = VMActions.chooseFolder(message: "Choose where backups of “\(config.name)” are kept. Another drive protects you from a disk failure.",
                                                             prompt: "Use This Folder") else { return }
                    config.backupFolder = folder.path
                    if config.backupSchedule == .off { config.backupSchedule = .weekly }
                    refresh()
                }
            }
        }
        if config.backupFolder != nil {
            HStack {
                Text(config.lastBackupAt.map { "Last backup \($0.formatted(.relative(presentation: .named)))" } ?? "No backup yet")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Back Up Now") {
                    guard let path = config.backupFolder else { return }
                    Task {
                        do {
                            try await library.backUp(vm, to: URL(fileURLWithPath: path, isDirectory: true), pruning: true)
                        } catch {
                            vm.report(error)
                        }
                        refresh()
                    }
                }
                .disabled(vm.state.isActive || vm.installStatus != nil)
            }
            ForEach(backups) { backup in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(backup.marker.createdAt.formatted(date: .abbreviated, time: .shortened))
                        Text(backup.url.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("Restore…") { restoring = backup }
                    Button { NSWorkspace.shared.activateFileViewerSelecting([backup.url]) } label: { Image(systemName: "magnifyingglass") }
                        .help("Show in Finder")
                        .accessibilityLabel("Show backup in Finder")
                }
                .buttonStyle(.borderless)
            }
        }
        EmptyView()
            .onAppear(perform: refresh)
            .onChange(of: config.lastBackupAt) { refresh() }
            .confirmationDialog("Restore this backup?", isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })) {
                Button("Restore as a New Machine") {
                    guard let backup = restoring else { return }
                    Task {
                        do {
                            let restored = try await library.importPackage(at: backup.url)
                            AppRouter.shared.selection = restored.id
                        } catch {
                            vm.report(error)
                        }
                    }
                }
            } message: {
                Text("The backup comes back as its own machine, so nothing you have now is replaced. Delete the old one when you're sure.")
            }
    }

    private func refresh() { backups = library.backups(of: vm) }
}

/// Times of day when the machine starts, suspends, shuts down or takes a snapshot.
private struct ScheduleControls: View {
    @Binding var config: VMConfiguration

    var body: some View {
        LabeledContent {
            Button("Add", systemImage: "plus") { config.schedule.append(ScheduleEntry()) }
                .buttonStyle(.borderless)
        } label: {
            Text("Schedule")
            Text("While Orbit is open. A time that passes while the Mac is asleep is skipped. Machines that ask for Touch ID are never started this way.")
        }
        ForEach($config.schedule) { $entry in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Picker("Action", selection: $entry.action) {
                        ForEach(ScheduleEntry.Action.allCases) { Text($0.displayName).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Text("at")
                    DatePicker("Time", selection: timeBinding($entry), displayedComponents: .hourAndMinute)
                        .labelsHidden()
                    Spacer()
                    Button("Remove", systemImage: "minus.circle") { config.schedule.removeAll { $0.id == entry.id } }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
                HStack(spacing: 4) {
                    ForEach(1...7, id: \.self) { day in
                        Toggle(Calendar.current.veryShortWeekdaySymbols[day - 1], isOn: Binding(
                            get: { entry.weekdays.contains(day) },
                            set: { on in if on { entry.weekdays.insert(day) } else { entry.weekdays.remove(day) } }))
                            .toggleStyle(.button)
                            .controlSize(.small)
                    }
                    if entry.weekdays.isEmpty {
                        Text("Pick at least one day").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func timeBinding(_ entry: Binding<ScheduleEntry>) -> Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: entry.wrappedValue.hour, minute: entry.wrappedValue.minute, second: 0, of: .now) ?? .now },
            set: {
                entry.wrappedValue.hour = Calendar.current.component(.hour, from: $0)
                entry.wrappedValue.minute = Calendar.current.component(.minute, from: $0)
            })
    }
}

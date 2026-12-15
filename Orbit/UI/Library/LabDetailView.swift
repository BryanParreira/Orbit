import SwiftUI

/// One lab: its machines, their private network, and controls for the whole group.
struct LabDetailView: View {
    let labID: UUID
    @Environment(VMLibrary.self) private var library
    @Environment(\.openWindow) private var openWindow
    @State private var labs = LabStore.shared
    @State private var name = ""
    @State private var notes = ""
    @State private var isConfirmingDelete = false
    @State private var capture = PacketCapture.shared
    @State private var captureSeconds = 120
    @State private var viewing: PacketCapture.CaptureFile?
    @State private var captureFiles: [PacketCapture.CaptureFile] = []

    private var lab: Lab? { labs.lab(with: labID) }
    private var members: [VMInstance] { labs.members(of: labID, in: library) }
    private var candidates: [VMInstance] {
        library.vms.filter { $0.config.network.labID != labID && !$0.config.isTemplate }
    }

    var body: some View {
        if let lab {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header(lab)
                    Card(title: "Machines") {
                        Menu("Add Machine", systemImage: "plus") {
                            ForEach(candidates) { vm in
                                Button(vm.config.name) { labs.add(vm, to: labID) }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .disabled(candidates.isEmpty)
                    } content: {
                        if members.isEmpty {
                            Text("No machines yet. Add an attack machine (Kali or Parrot) and the targets you are authorized to test. They can reach each other and this Mac, and nothing else.")
                                .foregroundStyle(.secondary)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(members) { vm in
                                    LabMemberRow(vm: vm) { labs.remove(vm) }
                                    if vm.id != members.last?.id { Divider() }
                                }
                            }
                            .padding(.horizontal, 12)
                            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 12))
                        }
                    }
                    Card(title: "Network") {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Private to this lab: no internet, and other devices on your network can't reach it.", systemImage: "lock.shield")
                            Label("Machines get addresses from this Mac, which can reach them (for ssh, a browser or a proxy).", systemImage: "desktopcomputer")
                            Label("QEMU machines (Windows, FreeBSD, x86) can't join the shared network; in a lab they are cut off on their own.", systemImage: "info.circle")
                                .foregroundStyle(.secondary)
                        }
                        .font(.callout)
                        .labelStyle(AlignedIconLabelStyle())
                    }
                    captureCard(lab)
                    Card(title: "Notes") {
                        TextEditor(text: $notes)
                            .font(.body)
                            .frame(minHeight: 90)
                            .scrollContentBackground(.hidden)
                            .padding(8)
                            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
                            .onChange(of: notes) { _, value in labs.setNotes(labID, to: value) }
                    }
                }
                .padding(32)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onAppear { name = lab.name; notes = lab.notes; captureFiles = capture.captures(for: labID) }
            .sheet(item: $viewing) { CaptureViewerView(file: $0) }
            .confirmationDialog("Delete “\(lab.name)”?", isPresented: $isConfirmingDelete) {
                Button("Delete Lab", role: .destructive) {
                    labs.delete(labID, library: library)
                    AppRouter.shared.selection = AppRouter.galleryID
                }
            } message: {
                Text("The machines are kept, disconnected from any network until you choose one for them.")
            }
        } else {
            ContentUnavailableView("Lab Not Found", systemImage: "square.stack.3d.up.slash")
        }
    }

    private func captureCard(_ lab: Lab) -> some View {
        Card(title: "Traffic Capture") {
            HStack {
                Picker("Length", selection: $captureSeconds) {
                    Text("1 minute").tag(60)
                    Text("2 minutes").tag(120)
                    Text("10 minutes").tag(600)
                    Text("30 minutes").tag(1800)
                }
                .labelsHidden()
                .fixedSize()
                if capture.isCapturing {
                    Button("Stop", systemImage: "stop.fill") { capture.stop() }
                } else {
                    Button("Record", systemImage: "record.circle") {
                        Task {
                            await capture.startHostCapture(lab: labID, seconds: captureSeconds, elevated: false)
                            captureFiles = capture.captures(for: labID)
                        }
                    }
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                Text("Records everything the lab's machines say to each other on its private network, as a pcap file you can read here or open in Wireshark.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if capture.isCapturing, let end = capture.captureEnds {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Recording until \(end.formatted(date: .omitted, time: .standard))")
                    }
                }
                if let error = capture.lastError {
                    HStack {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                        if capture.needsAdministrator {
                            Button("Record as Administrator…") {
                                Task {
                                    await capture.startHostCapture(lab: labID, seconds: captureSeconds, elevated: true)
                                    captureFiles = capture.captures(for: labID)
                                }
                            }
                        }
                    }
                    .font(.callout)
                }
                Toggle(isOn: Binding(get: { lab.capturesQEMUTraffic == true }, set: { labs.setCapturesQEMUTraffic(labID, to: $0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Also record QEMU machines when they start")
                        Text("QEMU machines are cut off on their own, so each one is recorded at its own network card.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if captureFiles.isEmpty {
                    Text("No captures yet.").foregroundStyle(.tertiary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(captureFiles) { file in
                            HStack {
                                Image(systemName: "waveform")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.url.lastPathComponent).font(.callout.weight(.medium)).lineLimit(1)
                                    Text("\(file.date.formatted(date: .abbreviated, time: .shortened)) · \(file.bytes.formatted(.byteCount(style: .file)))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("View") { viewing = file }
                                Button("Delete", systemImage: "trash") {
                                    capture.delete(file)
                                    captureFiles = capture.captures(for: labID)
                                }
                                .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.borderless)
                            .padding(.vertical, 6)
                            if file.id != captureFiles.last?.id { Divider() }
                        }
                    }
                    .padding(.horizontal, 12)
                    .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 12))
                }
            }
        }
    }

    private func header(_ lab: Lab) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                TextField("Lab name", text: $name)
                    .textFieldStyle(.plain)
                    .font(.largeTitle.weight(.semibold))
                    .onSubmit { labs.rename(labID, to: name) }
                let running = members.filter { $0.state.isActive }.count
                Text("\(members.count) machine\(members.count == 1 ? "" : "s") · \(running) running")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if members.contains(where: { $0.state == .stopped }) {
                Button("Start All", systemImage: "play.fill") {
                    Task { await labs.startAll(labID, library: library) }
                }
                .buttonStyle(.borderedProminent)
            }
            if members.contains(where: { $0.state.isActive }) {
                Button("Shut Down All", systemImage: "power") {
                    Task { await labs.stopAll(labID, library: library) }
                }
            }
            Menu {
                Button("Delete Lab…", systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }
}

private struct LabMemberRow: View {
    let vm: VMInstance
    let remove: () -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 12) {
            OSArtwork(config: vm.config, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(vm.config.name).font(.body.weight(.medium))
                Text([vm.config.network.labRole, vm.state.label, vm.guestIPAddress].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if vm.state == .stopped {
                Button("Start", systemImage: "play.fill") {
                    Task { await VMActions.startAndShow(vm, openWindow: openWindow) }
                }
                .labelStyle(.iconOnly)
            } else if vm.hasEmbeddedDisplay {
                Button("Show", systemImage: "display") { openWindow(id: SceneID.display, value: vm.id) }
                    .labelStyle(.iconOnly)
            }
            Button("Remove from Lab", systemImage: "minus.circle") { remove() }
                .labelStyle(.iconOnly)
                .help("Remove from the lab. The machine is left disconnected.")
                .disabled(vm.state.isActive)
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 8)
    }
}

/// Icons in one fixed-width column, so the text of every line starts at the same place
/// whatever the symbol's width.
private struct AlignedIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.frame(width: 20)
            configuration.title
        }
    }
}

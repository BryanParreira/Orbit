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
            .onAppear { name = lab.name; notes = lab.notes }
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
                Text([vm.state.label, vm.guestIPAddress].compactMap { $0 }.joined(separator: " · "))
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

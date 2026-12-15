import SwiftUI

struct SidebarView: View {
    @Environment(VMLibrary.self) private var library
    @Environment(AppRouter.self) private var router
    @Environment(\.openWindow) private var openWindow
    @State private var search = ""
    @State private var tagFilter: String?
    @AppStorage(PreferenceKey.librarySort) private var sort = LibrarySort.created
    @State private var labs = LabStore.shared
    @State private var isMakingLab = false

    private var allTags: [String] {
        Set(library.vms.flatMap(\.config.tags)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var filtered: [VMInstance] {
        var machines = library.vms
        if let tagFilter { machines = machines.filter { $0.config.tags.contains(tagFilter) } }
        if !search.isEmpty {
            machines = machines.filter {
                $0.config.name.localizedCaseInsensitiveContains(search)
                    || $0.config.guestOS.displayName.localizedCaseInsensitiveContains(search)
                    || $0.config.tags.contains { $0.localizedCaseInsensitiveContains(search) }
            }
        }
        return sort.apply(to: machines)
    }

    var body: some View {
        @Bindable var router = router
        let running = filtered.filter { $0.state.isActive && !$0.config.isTemplate }
        let idle = filtered.filter { !$0.state.isActive && !$0.config.isTemplate }
        let templates = filtered.filter { $0.config.isTemplate }
        List(selection: $router.selection) {
            if search.isEmpty && tagFilter == nil {
                Label {
                    HStack {
                        Text("All Machines")
                        Spacer()
                        Text("\(library.vms.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "square.grid.2x2")
                }
                .tag(AppRouter.galleryID)
                Label("Containers", systemImage: "shippingbox")
                    .tag(AppRouter.containersID)
            }
            if search.isEmpty && tagFilter == nil {
                Section {
                    ForEach(labs.labs) { lab in
                        Label {
                            HStack {
                                Text(lab.name).lineLimit(1)
                                Spacer()
                                let count = labs.members(of: lab.id, in: library).count
                                Text("\(count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "square.stack.3d.up")
                        }
                        .tag(lab.id)
                    }
                    // a row like the others, not a button squeezed into the header next to the
                    // section's own show/hide control: its icon lines up with the lab icons
                    Button {
                        isMakingLab = true
                    } label: {
                        Label("New Lab", systemImage: "plus")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("New Lab: machines on a private network of their own")
                } header: {
                    Text("Labs")
                }
            }
            if !running.isEmpty {
                Section("Running") {
                    ForEach(running) { vm in SidebarRow(vm: vm).tag(vm.id) }
                }
            }
            if !idle.isEmpty {
                Section(running.isEmpty ? "Virtual Machines" : "Stopped") {
                    ForEach(idle) { vm in SidebarRow(vm: vm).tag(vm.id) }
                }
            }
            if !templates.isEmpty {
                Section("Templates") {
                    ForEach(templates) { vm in SidebarRow(vm: vm).tag(vm.id) }
                }
            }
        }
        .listStyle(.sidebar)
        .sheet(isPresented: $isMakingLab) { NewLabSheet() }
        // ⌘⌫ / Delete opens the delete sheet for the selected machine
        .onDeleteCommand {
            if let id = router.selection, let vm = library.vm(with: id) {
                VMActions.confirmDelete(vm, library: library)
            }
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first, let vm = library.vm(with: id) {
                VMActionsMenu(vm: vm)
            }
        } primaryAction: { ids in
            // double-click / Return: boot and show
            if let id = ids.first, let vm = library.vm(with: id) {
                Task { await VMActions.startAndShow(vm, openWindow: openWindow) }
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Search")
        .animation(.snappy, value: running.map(\.id))
        .safeAreaInset(edge: .bottom) { HostFooter() }
        .toolbar {
            ToolbarItem {
                Menu {
                    Picker("Sort By", selection: $sort) {
                        ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
                    }
                    if !allTags.isEmpty {
                        Divider()
                        Picker("Tag", selection: $tagFilter) {
                            Text("All Machines").tag(String?.none)
                            ForEach(allTags, id: \.self) { Text($0).tag(String?.some($0)) }
                        }
                    }
                } label: {
                    Label("Sort and Filter", systemImage: tagFilter == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                }
                .help("Sort and filter the list")
            }
            ToolbarItem {
                Button {
                    router.isShowingWizard = true
                } label: {
                    Label("New Virtual Machine", systemImage: "plus")
                }
                .help("New Virtual Machine (⌘N)")
            }
        }
    }
}

struct SidebarRow: View {
    let vm: VMInstance

    var body: some View {
        HStack(spacing: 10) {
            OSArtwork(config: vm.config, size: 32)
                .overlay(alignment: .bottomTrailing) {
                    if vm.state.isActive {
                        StatusDot(state: vm.state)
                            .padding(2)
                            .background(.background, in: .circle)
                            .offset(x: 3, y: 3)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(vm.config.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Group {
                    if let status = vm.installStatus {
                        Text(status)
                    } else if vm.state.isActive {
                        Text(vm.state.label)
                    } else if vm.hasSavedState {
                        Text("Suspended")
                    } else {
                        Text(vm.config.specLine)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

/// Host capacity at a glance: how much of the Mac running guests use.
private struct HostFooter: View {
    @Environment(VMLibrary.self) private var library

    var body: some View {
        let running = library.vms.filter { $0.state.isActive }
        let usedMemory = running.reduce(0) { $0 + $1.config.memoryMiB }
        let fraction = min(1, Double(usedMemory) / Double(max(1, HostInfo.memoryMiB)))
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(HostInfo.chipName).font(.caption.weight(.semibold))
                Spacer()
                Text(running.isEmpty ? "Idle" : "\(running.count) running")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Capsule()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 3)
                .overlay(alignment: .leading) {
                    GeometryReader { geo in
                        Capsule().fill(Color.primary.opacity(0.55)).frame(width: max(3, geo.size.width * fraction))
                    }
                }
                .animation(.snappy, value: fraction)
            Text("\(usedMemory.formattedMemory) of \(HostInfo.memoryMiB.formattedMemory) memory in use")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case created, lastUsed, name

    var id: String { rawValue }

    var title: String {
        switch self {
        case .created: "Date Created"
        case .lastUsed: "Last Used"
        case .name: "Name"
        }
    }

    @MainActor
    func apply(to machines: [VMInstance]) -> [VMInstance] {
        switch self {
        case .created: machines.sorted { $0.config.createdAt < $1.config.createdAt }
        case .lastUsed: machines.sorted { ($0.config.lastRunAt ?? $0.config.createdAt) > ($1.config.lastRunAt ?? $1.config.createdAt) }
        case .name: machines.sorted { $0.config.name.localizedStandardCompare($1.config.name) == .orderedAscending }
        }
    }
}

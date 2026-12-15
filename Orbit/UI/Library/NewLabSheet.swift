import SwiftUI

/// Make a lab: pick a layout from the cards, then give each role a machine.
struct NewLabSheet: View {
    @Environment(VMLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var labs = LabStore.shared
    @State private var name = ""
    @State private var template: LabTemplate?
    @State private var choices: [String: UUID] = [:]
    @State private var clones: [String: Bool] = [:]
    @State private var isCreating = false
    @State private var error: String?

    private let columns = [GridItem(.adaptive(minimum: 190), spacing: 12)]

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("New Lab").font(.title.weight(.semibold))
                        Text("Machines in a lab share a private network of their own.")
                            .foregroundStyle(.secondary)
                    }
                    section("Layout") {
                        LazyVGrid(columns: columns, spacing: 12) {
                            LayoutCard(title: "Blank", summary: "Start empty and add machines yourself.",
                                       symbol: "square.dashed", roles: [], isSelected: template == nil) { select(nil) }
                            ForEach(LabTemplate.all) { option in
                                LayoutCard(title: option.name, summary: option.summary, symbol: option.symbol,
                                           roles: option.roles.map(\.name), isSelected: template == option) { select(option) }
                            }
                        }
                    }
                    if let template {
                        section("Machines") {
                            VStack(spacing: 10) {
                                ForEach(template.roles, id: \.name) { role in roleRow(role) }
                            }
                            Label("A clone is an instant copy that joins the lab, so the original stays as it is. Each machine has one network card, so a layout is one flat network.",
                                  systemImage: "info.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    section("Name") {
                        TextField("Name", text: $name, prompt: Text(template?.name ?? "Lab"))
                            .textFieldStyle(.roundedBorder)
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red)
                    }
                }
                .padding(24)
            }
            Divider()
            HStack {
                if let template {
                    let filled = template.roles.filter { choices[$0.name] != nil }.count
                    Text("\(filled) of \(template.roles.count) roles filled").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isCreating ? "Creating…" : "Create Lab") { create() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(isCreating)
            }
            .padding(16)
        }
        .frame(width: 680, height: 620)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
    }

    private func select(_ option: LabTemplate?) {
        withAnimation(.snappy) {
            template = option
            choices = [:]
        }
    }

    private func roleRow(_ role: LabTemplate.Role) -> some View {
        let chosen = choices[role.name].flatMap { id in library.vms.first { $0.id == id } }
        return HStack(spacing: 12) {
            Group {
                if let chosen {
                    OSArtwork(config: chosen.config, size: 34)
                } else {
                    Image(systemName: "plus.dashed").font(.title3).foregroundStyle(.tertiary)
                }
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(role.name).font(.body.weight(.semibold))
                Text(chosen == nil ? role.suggestion : role.purpose)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if chosen != nil {
                Picker("Join as", selection: Binding(get: { clones[role.name] ?? true }, set: { clones[role.name] = $0 })) {
                    Text("Clone").tag(true)
                    Text("Use").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 100)
                .help("Clone: a copy joins the lab. Use: the machine itself joins.")
            }
            Menu {
                Button("Choose Later") { choices[role.name] = nil }
                Divider()
                ForEach(library.vms) { vm in
                    Button(vm.config.name) { choices[role.name] = vm.id }
                }
            } label: {
                Text(chosen?.config.name ?? "Choose Machine…").lineLimit(1).frame(width: 150, alignment: .leading)
            }
            .menuStyle(.button)
            .fixedSize()
        }
        .padding(12)
        .surface()
    }

    private func create() {
        isCreating = true
        error = nil
        Task {
            defer { isCreating = false }
            do {
                if let template {
                    var sources: [String: LabTemplate.Source] = [:]
                    for role in template.roles {
                        guard let id = choices[role.name], let vm = library.vms.first(where: { $0.id == id }) else { continue }
                        sources[role.name] = (clones[role.name] ?? true) ? .clone(of: vm) : .existing(vm)
                    }
                    let lab = try await labs.create(from: template, named: name, sources: sources, library: library)
                    AppRouter.shared.selection = lab.id
                } else {
                    AppRouter.shared.selection = labs.create(named: name.isEmpty ? "Lab" : name).id
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// One layout in the grid: icon, name, what it is for, and the roles it holds.
private struct LayoutCard: View {
    let title: String
    let summary: String
    let symbol: String
    let roles: [String]
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: symbol).font(.title2).frame(width: 30, height: 30)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                    }
                }
                Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(3, reservesSpace: true)
                if !roles.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(roles.prefix(3), id: \.self) { role in
                            Text(role).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.quaternary, in: .capsule).lineLimit(1)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .surface(hovering: hovering)
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

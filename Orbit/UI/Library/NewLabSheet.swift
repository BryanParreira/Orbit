import SwiftUI

/// Make a lab: blank, or from a template with a machine chosen for each role.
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

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Lab").font(.title2.weight(.semibold))
            TextField("Name", text: $name, prompt: Text(template?.name ?? "Lab"))
            Picker("Layout", selection: $template) {
                Text("Blank").tag(LabTemplate?.none)
                ForEach(LabTemplate.all) { template in
                    Label(template.name, systemImage: template.symbol).tag(Optional(template))
                }
            }
            if let template {
                Text(template.summary).font(.callout).foregroundStyle(.secondary)
                VStack(spacing: 0) {
                    ForEach(template.roles, id: \.name) { role in
                        roleRow(role)
                        if role != template.roles.last { Divider() }
                    }
                }
                .padding(.horizontal, 12)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 12))
                Text("A cloned machine is an instant copy that joins the lab; the original stays as it is. Machines in a lab have one network card each, so a layout is one flat network.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isCreating ? "Creating…" : "Create Lab") { create() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(isCreating)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func roleRow(_ role: LabTemplate.Role) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(role.name).font(.body.weight(.medium))
                Text(role.suggestion).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Picker("Machine", selection: Binding(get: { choices[role.name] }, set: { choices[role.name] = $0 })) {
                Text("Choose Later").tag(UUID?.none)
                ForEach(library.vms) { vm in Text(vm.config.name).tag(Optional(vm.id)) }
            }
            .labelsHidden()
            .frame(width: 190)
            Toggle("Clone", isOn: Binding(get: { clones[role.name] ?? true }, set: { clones[role.name] = $0 }))
                .toggleStyle(.checkbox)
                .disabled(choices[role.name] == nil)
        }
        .padding(.vertical, 8)
    }

    private func create() {
        isCreating = true
        error = nil
        Task {
            defer { isCreating = false }
            do {
                var sources: [String: LabTemplate.Source] = [:]
                if let template {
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

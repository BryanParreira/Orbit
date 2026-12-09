import SwiftUI

/// Linux containers through Apple's `container` tool, next to the machines.
struct ContainersView: View {
    @State private var service = ContainerService.shared
    @State private var image = "alpine:latest"
    @State private var name = ""
    @State private var hostPort = ""
    @State private var containerPort = ""
    @State private var removeWhenStopped = true
    @State private var isRunning = false
    @State private var runError: String?

    var body: some View {
        Group {
            if !service.isInstalled {
                ContentUnavailableView {
                    Label("Containers", systemImage: "shippingbox")
                } description: {
                    Text("Run Linux containers, each in its own lightweight virtual machine, with Apple's open-source container tool. Install it from GitHub, then come back here.")
                } actions: {
                    Link("Get the Container Tool", destination: URL(string: "https://github.com/apple/container/releases")!)
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        HStack {
                            Text("Containers").font(.largeTitle.weight(.semibold))
                            Spacer()
                            Button("Refresh", systemImage: "arrow.clockwise") { Task { await service.refresh() } }
                                .disabled(service.isRefreshing)
                        }
                        if let error = service.lastError {
                            HStack {
                                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                                if service.needsSystemStart {
                                    Button("Start Container Service") { Task { await service.startSystem() } }
                                }
                            }
                        }
                        runCard
                        listCard
                    }
                    .padding(32)
                    .frame(maxWidth: 820, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .task { await service.refresh() }
            }
        }
    }

    private var runCard: some View {
        Card(title: "Run a Container") {
            Form {
                TextField("Image", text: $image, prompt: Text("alpine:latest"))
                TextField("Name", text: $name, prompt: Text("Optional"))
                HStack {
                    TextField("Mac port", text: $hostPort, prompt: Text("Optional"))
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    TextField("Container port", text: $containerPort, prompt: Text("Optional"))
                }
                Toggle("Remove when it stops", isOn: $removeWhenStopped)
                Text("Published ports listen on this Mac only (127.0.0.1). Images come from the registry you name, usually Docker Hub; pull only images you trust.")
                    .font(.caption).foregroundStyle(.secondary)
                if let runError {
                    Text(runError).font(.caption).foregroundStyle(.red)
                }
                Button(isRunning ? "Starting…" : "Run", systemImage: "play.fill") { run() }
                    .buttonStyle(.borderedProminent)
                    .disabled(isRunning || !ContainerService.isValidImage(image))
            }
            .formStyle(.columns)
        }
    }

    private var listCard: some View {
        Card(title: "Containers") {
            if service.containers.isEmpty {
                Text(service.isRefreshing ? "Loading…" : "No containers yet.").foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(service.containers) { container in
                        ContainerRow(container: container, service: service)
                        if container.id != service.containers.last?.id { Divider() }
                    }
                }
                .padding(.horizontal, 12)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 12))
            }
        }
    }

    private func run() {
        runError = nil
        var publish: [(host: Int, container: Int)] = []
        if !hostPort.isEmpty || !containerPort.isEmpty {
            guard let host = Int(hostPort), let inner = Int(containerPort),
                  PackageValidator.validPorts.contains(host), PackageValidator.validPorts.contains(inner) else {
                runError = "Ports are numbers from 1 to 65535."
                return
            }
            publish = [(host, inner)]
        }
        isRunning = true
        Task {
            do {
                try await service.run(image: image.trimmingCharacters(in: .whitespaces),
                                      name: name.trimmingCharacters(in: .whitespaces), publish: publish,
                                      removeWhenStopped: removeWhenStopped)
                name = ""
            } catch {
                runError = error.localizedDescription
            }
            isRunning = false
        }
    }
}

private struct ContainerRow: View {
    let container: ContainerService.Container
    let service: ContainerService

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "shippingbox.fill").foregroundStyle(container.isRunning ? .green : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(container.id).font(.body.weight(.medium))
                Text([container.image, container.status, container.address].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if container.isRunning {
                Button("Open Shell", systemImage: "terminal") {
                    do { try service.openShell(container) } catch { LibraryDropHandler.presentError(error) }
                }
                Button("Stop", systemImage: "stop.fill") { Task { await service.stop(container) } }
            } else {
                Button("Start", systemImage: "play.fill") { Task { await service.start(container) } }
            }
            Button("Delete", systemImage: "trash", role: .destructive) { Task { await service.delete(container) } }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.vertical, 8)
    }
}

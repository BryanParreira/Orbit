import SwiftUI
import Virtualization

struct PreferencesView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralPreferences() }
            Tab("Storage", systemImage: "internaldrive") { StoragePreferences() }
            Tab("Engines", systemImage: "cpu") { EnginePreferences() }
            Tab("Privacy", systemImage: "hand.raised") { PrivacyPreferences() }
            Tab("Updates", systemImage: "arrow.down.circle") { UpdatePreferences() }
            Tab("About", systemImage: "info.circle") { AboutPreferences() }
        }
        .frame(width: 600, height: 480)
    }
}

private struct GeneralPreferences: View {
    @Environment(VMLibrary.self) private var library
    @AppStorage(PreferenceKey.showMenuBarExtra) private var showMenuBarExtra = true
    @AppStorage(PreferenceKey.captureSystemKeys) private var captureSystemKeys = true
    @AppStorage(PreferenceKey.notifications) private var notifications = true
    @State private var isPicking = false

    var body: some View {
        Form {
            Section("Library") {
                LabeledContent("Location") {
                    HStack {
                        Text(library.rootURL.path(percentEncoded: false))
                            .lineLimit(1).truncationMode(.head)
                            .foregroundStyle(.secondary)
                        Button("Change…") { isPicking = true }
                        Button("Show") { NSWorkspace.shared.open(library.rootURL) }
                    }
                }
                if let free = HostInfo.freeSpaceBytes(at: library.rootURL) {
                    LabeledContent("Free space", value: free.formattedBytes)
                }
                LabeledContent("Instant snapshots") {
                    Text(HostInfo.supportsCloning(at: library.rootURL) ? "Yes (APFS)" : "No: volume is not APFS, snapshots will copy")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(HotkeyAction.allCases) { action in
                    LabeledContent(action.title) { HotkeyRecorder(action: action) }
                }
            } header: {
                Text("Global Shortcuts")
            } footer: {
                Text("Work from any app. A shortcut needs ⌘, ⌃ or ⌥. Press Escape to cancel recording.")
            }
            Section("Behavior") {
                Toggle("Show Orbit in the menu bar", isOn: $showMenuBarExtra)
                Toggle("Send system shortcuts (⌘Tab, ⌘Space) to guests", isOn: $captureSystemKeys)
                Toggle("Notify me when downloads and installs finish", isOn: $notifications)
                if let tool = Bundle.main.url(forResource: "orbit", withExtension: nil) {
                    LabeledContent {
                        Button("Copy Install Command") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("sudo ln -sf \(SSHAccess.shellQuote(tool.path)) /usr/local/bin/orbit", forType: .string)
                        }
                    } label: {
                        Text("Command-line tool")
                        Text("Paste the copied command into Terminal to get the orbit command (orbit ls, orbit ssh …). Orbit itself never asks for your password.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            do {
                try library.moveLibrary(to: url)
            } catch {
                LibraryDropHandler.presentError(error)
            }
        }
    }
}

/// Everything Orbit keeps on this Mac, in plain view, with sizes, and anything it left behind.
private struct StoragePreferences: View {
    @Environment(VMLibrary.self) private var library
    @State private var machinesBytes: Int64?
    @State private var installerBytes: Int64?
    @State private var leftovers: [VMLibrary.Leftover]?
    @State private var confirmClean = false

    private var leftoverBytes: Int64 { leftovers?.reduce(0) { $0 + $1.bytes } ?? 0 }

    var body: some View {
        Form {
            Section {
                LabeledContent("Virtual machines") {
                    Text(machinesBytes.map { "\($0.formattedBytes) · \(library.vms.count) machine\(library.vms.count == 1 ? "" : "s")" } ?? "Calculating…")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Downloaded installers") {
                    Text(installerBytes?.formattedBytes ?? "Calculating…").foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.open(library.rootURL) }
                }
            } header: {
                Text("On this Mac")
            } footer: {
                Text("Disks only use space for what guests have written. Installers are kept so the next machine starts faster.")
            }

            let elsewhere = library.vms.filter { library.isOutsideLibrary($0) }
            if !elsewhere.isEmpty || !library.unreachableMachines.isEmpty {
                Section {
                    ForEach(elsewhere) { vm in
                        LabeledContent {
                            Button("Show") { library.revealInFinder(vm) }
                        } label: {
                            Text(vm.config.name)
                            Text((vm.bundle.url.path as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    ForEach(library.unreachableMachines, id: \.self) { url in
                        LabeledContent {
                            Button("Forget") { library.forgetUnreachable(url) }
                                .help("Stop listing it. Its files aren't touched, and you can import the package again later.")
                        } label: {
                            Text(url.deletingPathExtension().lastPathComponent)
                            Text("Not connected · \((url.path as NSString).abbreviatingWithTildeInPath)")
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                } header: {
                    Text("Kept elsewhere")
                } footer: {
                    Text("Machines you chose to keep in another folder or drive. Choose Move… from a machine's menu to change where it's kept.")
                }
            }

            Section {
                if let leftovers {
                    if leftovers.isEmpty {
                        Label("Nothing to clean up.", systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(leftovers) { item in
                            LabeledContent {
                                Text(item.bytes.formattedBytes).monospacedDigit().foregroundStyle(.secondary)
                            } label: {
                                Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Text(item.reason)
                            }
                        }
                        HStack {
                            Text("\(leftovers.count) item\(leftovers.count == 1 ? "" : "s") · \(leftoverBytes.formattedBytes)")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Clean Up…") { confirmClean = true }
                        }
                    }
                } else {
                    HStack { ProgressView().controlSize(.small); Text("Looking for leftovers…").foregroundStyle(.secondary) }
                }
            } header: {
                Text("Clean up")
            } footer: {
                Text("Only Orbit's own leftovers are listed: unused downloads, unfinished imports and temporary files from machines that didn't stop cleanly. Working machines are never touched.")
            }

            Section("What Orbit stores") {
                StorageRow(symbol: "folder", title: "Library", detail: library.rootURL.path(percentEncoded: false))
                StorageRow(symbol: "externaldrive", title: "Elsewhere", detail: "Only the folders you choose for a machine, which then holds everything that machine uses")
                StorageRow(symbol: "gearshape", title: "Settings", detail: "~/Library/Preferences/com.orbitvm.Orbit.plist")
                StorageRow(symbol: "clock.arrow.circlepath", title: "Update cache", detail: "~/Library/Caches/com.orbitvm.Orbit")
                StorageRow(symbol: "hourglass", title: "While running", detail: "Temporary files in your private temp folder, removed when machines stop")
                Text("Orbit never partitions or formats your Mac's disks, installs no background services or system extensions, and never asks for an administrator password. Each virtual disk is an ordinary file inside its machine's package. Deleting a machine removes all of it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await refresh() }
        .confirmationDialog("Remove \(leftovers?.count ?? 0) leftover item\((leftovers?.count ?? 0) == 1 ? "" : "s")?", isPresented: $confirmClean) {
            Button("Remove \(leftoverBytes.formattedBytes)", role: .destructive) {
                library.remove(leftovers ?? [])
                Task { await refresh() }
            }
        } message: {
            Text("They're deleted permanently. Downloads come back automatically if a new machine needs them.")
        }
    }

    private func refresh() async {
        leftovers = nil
        installerBytes = await VMLibrary.allocatedSize(of: library.installersURL)
        let total = await VMLibrary.allocatedSize(of: library.rootURL)
        machinesBytes = max(0, total - (installerBytes ?? 0))
        leftovers = await library.leftovers()
    }
}

private struct StorageRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        LabeledContent {
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        } label: {
            Label(title, systemImage: symbol)
        }
    }
}

private struct EnginePreferences: View {
    @AppStorage(PreferenceKey.qemuDirectory) private var qemuDirectory = ""

    var body: some View {
        Form {
            Section("Apple Virtualization") {
                LabeledContent("Chip", value: HostInfo.chipName)
                LabeledContent("Cores", value: "\(HostInfo.totalCPUs) (\(HostInfo.performanceCores) performance)")
                LabeledContent("Memory", value: HostInfo.memoryMiB.formattedMemory)
                LabeledContent("Nested virtualization", value: HostInfo.supportsNestedVirtualization ? "Supported" : "Requires M3 or newer")
                LabeledContent("Rosetta for Linux", value: rosettaLabel)
            }
            Section("QEMU") {
                QEMUInstallPrompt()
                if let binary = HostInfo.qemuBinary(for: .arm64) ?? HostInfo.qemuBinary(for: .x86_64) {
                    LabeledContent("Found at", value: binary.deletingLastPathComponent().path)
                }
                TextField("Custom bin directory", text: $qemuDirectory, prompt: Text("/opt/homebrew/bin"))
            }
        }
        .formStyle(.grouped)
    }

    private var rosettaLabel: String {
        switch HostInfo.rosettaAvailability {
        case .installed: "Installed"
        case .notInstalled: "Not installed"
        default: "Not supported"
        }
    }
}

/// What Orbit itself shares, in plain words, and the switches that reduce it.
private struct PrivacyPreferences: View {
    @Environment(VMLibrary.self) private var library
    @AppStorage(PreferenceKey.spotlightIndexing) private var spotlight = true
    @AppStorage(PreferenceKey.trustsOrbitLinks) private var trustsLinks = false

    var body: some View {
        Form {
            Section {
                Label("No account, analytics, crash reporting or tracking. Nothing about your machines leaves this Mac.", systemImage: "checkmark.shield")
                Label("Orbit connects only to download systems you choose (from each project's own server) and to check GitHub for its own updates, which you can turn off under Updates.", systemImage: "network")
                Label("Machine names are kept out of the system log; logs use a short id instead.", systemImage: "doc.text.magnifyingglass")
            } header: {
                Text("What Orbit shares")
            }
            Section("This Mac") {
                Toggle(isOn: $spotlight) {
                    Text("Show machines in Spotlight and Shortcuts suggestions")
                    Text("Off removes their names from the system-wide search index.")
                }
                .onChange(of: spotlight) { SpotlightIndexer.reindex(library) }
                Toggle(isOn: $trustsLinks) {
                    Text("Start machines from links without asking")
                    Text("orbit:// links and the orbit command. Any web page can open a link, so Orbit asks first unless this is on.")
                }
            }
            Section {
                Text("A virtual machine hides your Mac from the guest, not you from the internet. Websites and networks the guest talks to still see this Mac's public IP address unless the guest uses Tor or a VPN, and what you do inside the guest can identify you. For anonymity, route the guest through Tor or a VPN you trust (Parrot's AnonSurf, Tor Browser, or a VPN client inside the guest), turn on a new MAC address on every start, keep clipboard and shared folders off, and use a disposable session.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Limits")
            }
        }
        .formStyle(.grouped)
    }
}

private struct UpdatePreferences: View {
    @State private var updater = AppUpdater.shared

    var body: some View {
        Form {
            Section {
                LabeledContent("Version") {
                    Text("\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Last checked") {
                    Text(updater.lastCheck.map { $0.formatted(.relative(presentation: .named)) } ?? "Never")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    CheckForUpdatesButton()
                }
            }
            Section {
                Toggle(isOn: $updater.receivesBetaUpdates) {
                    Text("Get beta versions")
                    Text("Try new features early. Betas may have rough edges; your machines are never touched.")
                }
                Toggle("Check for updates automatically", isOn: $updater.automaticallyChecks)
                Toggle(isOn: $updater.automaticallyDownloads) {
                    Text("Download and install automatically")
                    Text("Updates install the next time Orbit quits. Running machines are suspended first.")
                }
                .disabled(!updater.automaticallyChecks)
            }
            .disabled(!updater.isConfigured)
            if !updater.isConfigured {
                Text("Updates are off in this development build.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AboutPreferences: View {
    @State private var legal: LegalDocument?
    @State private var isShowingNotes = false

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 84, height: 84)
            Text("Orbit").font(.title.weight(.bold))
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .foregroundStyle(.secondary)
            Text("Virtualization engine adapted from UTM by osy and contributors, licensed under the Apache License 2.0.")
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 380)
            Link("github.com/utmapp/UTM", destination: URL(string: "https://github.com/utmapp/UTM")!)
                .font(.callout)
            HStack(spacing: 14) {
                ForEach(LegalDocument.allCases) { document in
                    Button(document.title) { legal = document }
                }
                Button("Release Notes") { isShowingNotes = true }
                Link("Security", destination: HelpLinks.security)
            }
            .buttonStyle(.link)
            .font(.callout)
            .padding(.top, 6)
        }
        .sheet(item: $legal) { LegalSheet(selection: $0) }
        .sheet(isPresented: $isShowingNotes) { ReleaseNotesView() }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

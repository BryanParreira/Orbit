import Foundation
import Observation

/// Everything the New VM wizard collects.
struct VMDraft {
    enum Installer: Equatable {
        /// Fetch the newest image for the template (distro mirror or Apple).
        case download
        case local(URL)
        /// A Windows image from Microsoft's download page.
        case microsoft(MicrosoftDownload)
        case none
    }

    var template: OSTemplate
    var name: String
    var cpuCount: Int
    var memoryMiB: Int
    var diskGiB: Int
    var installer: Installer
    var engine: VMEngineKind
    var architecture: GuestArchitecture
    var guestOS: GuestOS
    var rosetta: Bool
    var sharedFolder: URL?
    var startWhenReady = true
    /// Off unless the user turns it on: a guest with it can read anything copied on this Mac.
    var clipboardSharing = false
    /// Boot an existing disk image instead of creating a blank one.
    var existingDisk: URL?
    var existingDiskFormat: DiskFormat?
    /// Answers for a hands-off Linux install, when the template's installer supports it.
    var unattended: UnattendedSetup?
    /// Private key that matches `unattended.publicKey`, so "Open in Terminal" can use it.
    var sshKeyPath: String?
    /// Folder to keep the machine in, when not the library (another drive, for example).
    var location: URL?

    init(template: OSTemplate, name: String) {
        self.template = template
        self.name = name
        cpuCount = HostInfo.recommendedCPUs
        memoryMiB = HostInfo.recommendedMemoryMiB(for: template.guestOS)
        diskGiB = template.defaultDiskGiB
        engine = template.engine
        architecture = template.architecture
        guestOS = template.guestOS
        rosetta = template.recommendsRosetta && HostInfo.rosettaAvailability != .notSupported
        switch template.source {
        case .macOSRestoreImage, .resolver, .appliance: installer = .download
        case .manual, .microsoft, .custom: installer = .none
        }
    }
}

/// Turns a draft into a ready-to-boot VM, reporting progress on the new `VMInstance`
/// so the library shows it immediately instead of blocking in a modal.
@MainActor
enum VMCreator {
    static func create(_ draft: VMDraft, in library: VMLibrary) async throws -> VMInstance {
        var config = VMConfiguration(name: library.uniqueName(draft.name), engine: draft.engine, guestOS: draft.guestOS,
                                     architecture: draft.architecture, cpuCount: draft.cpuCount, memoryMiB: draft.memoryMiB)
        config.templateID = draft.template.id
        config.rosetta = draft.rosetta && draft.guestOS == .linux && draft.engine == .apple
        config.clipboardSharing = draft.clipboardSharing && draft.guestOS == .linux && draft.engine == .apple
        if let folder = draft.sharedFolder {
            config.sharedFolders = [SharedFolder(path: folder.path)]
        }
        if draft.template.isSecurityFocused {
            // privacy-minded defaults: a new network identity each start, no microphone, nothing
            // from the Mac's clipboard, and a tag so these machines are easy to find
            config.network.randomizeMACOnStart = true
            config.audioInput = false
            config.clipboardSharing = false
            config.tags = ["security"]
        }
        if let setup = draft.unattended, setup.isValid, UnattendedSetup.kind(forTemplate: draft.template.id) != nil {
            config.sshUser = setup.username
            config.sshKeyPath = setup.publicKey == nil ? nil : draft.sshKeyPath
        }
        if draft.guestOS == .windows {
            // a TPM 2.0 when swtpm happens to be installed; otherwise setup is told not to require one
            config.qemu.tpm = HostInfo.swtpm != nil
        }
        if draft.guestOS == .macOS {
            config.display = DisplayConfiguration(widthPixels: 2880, heightPixels: 1800, pixelsPerInch: 224, dynamicResolution: true)
        } else {
            config.display = DisplayConfiguration(widthPixels: 1920, heightPixels: 1200, pixelsPerInch: 144, dynamicResolution: true)
        }

        if let location = draft.location {
            try library.validateLocation(location)
        }
        let bundle = try library.makeBundle(named: config.name, in: draft.location)
        do {
            if draft.template.source.isAppliance {
                // the machine arrives ready-made: its disks come with it in `finish`
            } else if draft.existingDisk == nil {
                let diskID = UUID()
                let diskName = try await DiskImageService.create(in: bundle.url, id: diskID, sizeGiB: draft.diskGiB, engine: draft.engine)
                config.disks = [DiskConfiguration(id: diskID, path: diskName, sizeGiB: draft.diskGiB, interface: diskInterface(for: draft))]
            }
            if draft.engine == .apple && draft.guestOS != .macOS && !draft.template.source.isAppliance {
                try PlatformProvisioner.provisionGeneric(bundle: bundle)
            }
            if case .local(let url) = draft.installer, draft.guestOS != .macOS {
                config.disks.append(DiskConfiguration(path: url.path, sizeGiB: 0, isReadOnly: true, interface: .usb, isRemovable: true))
                // remembered, so that it stays when the installer is removed or the machine renamed
                if FileInspector.volumeLabel(of: url) == "HODOR" { config.qemu.macPointer = true }
            }
            config.bootFromInstaller = draft.installer != .none
        } catch {
            try? FileManager.default.removeItem(at: bundle.url)
            throw error
        }

        let vm = try library.register(bundle: bundle, config: config)
        vm.installStatus = draft.existingDisk == nil ? "Preparing…" : "Importing disk…"
        Task { await finish(vm, draft: draft, library: library) }
        return vm
    }

    /// Windows on ARM ships NVMe drivers but none for virtio-blk.
    private static func diskInterface(for draft: VMDraft) -> DiskInterface {
        draft.guestOS == .windows ? .nvme : .virtio
    }

    /// Download + install phase, runs after the VM is visible in the library.
    private static func finish(_ vm: VMInstance, draft: VMDraft, library: VMLibrary) async {
        var failed = false
        do {
            if let source = draft.existingDisk, let format = draft.existingDiskFormat {
                vm.installStatus = format.isNative(to: draft.engine) ? "Importing disk…" : "Converting \(format.displayName) disk…"
                let id = UUID()
                let size = await FileInspector.virtualSizeGiB(of: source, format: format)
                let name = try await DiskImporter.importDisk(source, format: format, into: vm.bundle.url, id: id, engine: draft.engine)
                vm.config.disks.insert(DiskConfiguration(id: id, path: name, sizeGiB: size, interface: diskInterface(for: draft)), at: 0)
                vm.saveNow()
                vm.refreshFileState()
            }
            if draft.guestOS == .macOS {
                let ipsw: URL
                switch draft.installer {
                case .local(let url): ipsw = url
                default:
                    vm.installStatus = "Finding the latest macOS…"
                    let latest = try await PlatformProvisioner.latestRestoreImage()
                    vm.installStatus = "Downloading macOS \(latest.version)"
                    ipsw = try await download(latest.url, into: library, for: vm)
                }
                vm.installStatus = "Preparing hardware…"
                let minimum = try await PlatformProvisioner.provisionMac(bundle: vm.bundle, ipsw: ipsw)
                vm.config.cpuCount = max(vm.config.cpuCount, minimum.cpus)
                vm.config.memoryMiB = max(vm.config.memoryMiB, minimum.memoryMiB)
                vm.saveNow()
                // a cancelled install reports no error, so ask whether it actually finished
                let installed = await vm.installMacOS(from: ipsw)
                if installed, ipsw.deletingLastPathComponent().standardizedFileURL.path == vm.bundle.url.standardizedFileURL.path {
                    // downloaded into the machine itself (it lives outside the library): no longer needed
                    try? FileManager.default.removeItem(at: ipsw)
                    try? FileManager.default.removeItem(at: VMLibrary.verificationMarker(for: ipsw))
                }
                if installed, draft.startWhenReady {
                    await vm.start()
                }
            } else if draft.installer == .download, case .appliance(let resolver) = draft.template.source {
                try await installAppliance(resolver, for: vm, draft: draft, library: library)
                return
            } else {
                if draft.installer == .download, case .resolver(let resolver) = draft.template.source {
                    vm.installStatus = "Finding the latest \(draft.template.name)…"
                    let resolved = try await resolver.resolve()
                    vm.installStatus = "Downloading \(draft.template.name) \(resolved.version)"
                    let iso = try await download(resolved.url, into: library, for: vm)
                    if let checksum = resolved.checksumURL {
                        vm.installStatus = "Verifying \(draft.template.name) \(resolved.version)…"
                        vm.installProgress = nil
                        try await ChecksumVerifier.verify(iso, against: checksum) { fraction in
                            Task { @MainActor in vm.installProgress = fraction }
                        }
                        vm.installProgress = nil
                    }
                    vm.attachInstaller(iso)
                    vm.saveNow()
                }
                if case .microsoft(let windows) = draft.installer {
                    vm.installStatus = "Downloading Windows 11"
                    let iso = try await download(windows.url, into: library, for: vm)
                    vm.installStatus = "Verifying Windows 11…"
                    vm.installProgress = nil
                    try await verifyMicrosoftImage(iso, against: windows.hashes, for: vm)
                    vm.attachInstaller(iso)
                    vm.saveNow()
                }
                if var setup = draft.unattended, setup.isValid, let kind = UnattendedSetup.kind(forTemplate: draft.template.id),
                   vm.config.installerMedia != nil {
                    setup.hostname = vm.config.name
                    vm.installStatus = "Preparing automatic setup…"
                    let disc = try await UnattendedSetup.buildDisc(files: setup.files(for: kind, instanceID: vm.config.id), kind: kind, in: vm.bundle.url)
                    vm.attachSetupDisc(disc)
                    vm.saveNow()
                }
                if draft.guestOS == .windows, draft.architecture == .arm64, draft.engine == .qemu, vm.config.installerMedia != nil {
                    try await addWindowsDrivers(to: vm, library: library)
                }
                vm.installStatus = nil
                vm.installProgress = nil
                if draft.startWhenReady && (vm.config.installerMedia != nil || draft.existingDisk != nil) {
                    await vm.start()
                }
            }
        } catch {
            failed = true
            Log.library.error("Setting up \(vm.logID, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            vm.report(error)
            if ErrorMessages.message(for: error) != nil {
                Notifier.post(title: "Couldn’t set up “\(vm.config.name)”", body: ErrorMessages.message(for: error) ?? "", identifier: "setup-\(vm.id)")
            }
        }
        if !failed, vm.lastError == nil {
            Notifier.post(title: "“\(vm.config.name)” is ready", body: draft.guestOS == .macOS ? "macOS is installed. Open Orbit to start it." : "The installer is ready. Open Orbit to continue.", identifier: "setup-\(vm.id)")
        }
        vm.installStatus = nil
        vm.installProgress = nil
        vm.activeDownload = nil
    }

    /// Download a ready-made machine (a UTM package in a zip), verify it, import it in place of
    /// the placeholder that showed the progress, and give it the draft's name and settings.
    private static func installAppliance(_ resolver: ISOResolver, for placeholder: VMInstance, draft: VMDraft, library: VMLibrary) async throws {
        let name = draft.template.name
        placeholder.installStatus = "Finding the latest \(name)…"
        let resolved = try await resolver.resolve()
        placeholder.installStatus = "Downloading \(name) \(resolved.version)"
        let archive = try await download(resolved.url, into: library, for: placeholder)
        guard let checksum = resolved.checksumURL else { throw ChecksumVerifier.Failure.unavailable(archive.lastPathComponent) }
        placeholder.installStatus = "Verifying \(name) \(resolved.version)…"
        placeholder.installProgress = nil
        try await ChecksumVerifier.verify(archive, against: checksum) { fraction in
            Task { @MainActor in placeholder.installProgress = fraction }
        }
        placeholder.installProgress = nil

        placeholder.installStatus = "Unpacking \(name)…"
        // beside the archive, on the same drive, so the import can clone instead of copying
        let work = archive.deletingLastPathComponent().appendingPathComponent(".orbit-unpack-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try await DiskImageService.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", archive.path, work.path])
        // a link in the archive could hand the machine a file elsewhere on this Mac
        let links = PackageValidator.symbolicLinks(in: work)
        guard links.isEmpty else {
            throw VMError.invalidConfiguration("The \(name) download contains links to other files (\(links.prefix(3).joined(separator: ", "))), so Orbit won't use it.")
        }
        guard let package = Self.findUTMPackage(in: work) else {
            throw VMError.invalidConfiguration("The \(name) download didn't contain a virtual machine Orbit recognizes.")
        }

        placeholder.installStatus = "Importing \(name)…"
        let wanted = placeholder.config.name
        let wasSelected = AppRouter.shared.selection == placeholder.id
        let vm = try await UTMImporter.importPackage(at: package, into: library)
        placeholder.installStatus = nil
        try? await library.delete(placeholder, permanently: true, removeInstaller: false)
        vm.config.name = library.uniqueName(wanted)
        vm.config.templateID = draft.template.id
        // UTM's QEMU machines don't say what they run; this one is Linux (virtio display, not ramfb)
        vm.config.guestOS = draft.guestOS
        vm.config.cpuCount = draft.cpuCount
        vm.config.memoryMiB = draft.memoryMiB
        vm.config.network.randomizeMACOnStart = draft.template.isSecurityFocused ? true : vm.config.network.randomizeMACOnStart
        vm.config.audioInput = false
        vm.config.clipboardSharing = false
        if draft.template.isSecurityFocused { vm.config.tags = ["security"] }
        if let folder = draft.sharedFolder { vm.config.sharedFolders = [SharedFolder(path: folder.path)] }
        vm.saveNow()
        if wasSelected { AppRouter.shared.selection = vm.id }
        Notifier.post(title: "“\(vm.config.name)” is ready", body: "\(name) \(resolved.version) is set up. Open Orbit to start it.", identifier: "setup-\(vm.id)")
        if draft.startWhenReady { await vm.start() }
    }

    /// The first `.utm` package in `folder` or one level below it.
    private static func findUTMPackage(in folder: URL) -> URL? {
        let fm = FileManager.default
        let top = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        if let package = top.first(where: { $0.pathExtension.lowercased() == "utm" }) { return package }
        for dir in top where (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true && dir.lastPathComponent != "__MACOSX" {
            let inner = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            if let package = inner.first(where: { $0.pathExtension.lowercased() == "utm" }) { return package }
        }
        return nil
    }

    /// The image must be one Microsoft lists on its page (when the page lists any; the link
    /// itself is Microsoft's own HTTPS server). Fails closed: a mismatch is deleted.
    private static func verifyMicrosoftImage(_ iso: URL, against hashes: Set<String>, for vm: VMInstance) async throws {
        guard !hashes.isEmpty else { return }
        let marker = VMLibrary.verificationMarker(for: iso)
        if let recorded = try? String(contentsOf: marker, encoding: .utf8), hashes.contains(recorded) { return }
        let actual = try await ChecksumVerifier.sha256(of: iso) { fraction in
            Task { @MainActor in vm.installProgress = fraction }
        }
        vm.installProgress = nil
        guard hashes.contains(actual) else {
            try? FileManager.default.removeItem(at: iso)
            throw ChecksumVerifier.Failure.mismatch(iso.lastPathComponent)
        }
        try? actual.write(to: marker, atomically: true, encoding: .utf8)
    }

    /// Windows on ARM has no drivers for QEMU's virtual network card and other devices; give
    /// setup a disc it installs them from by itself. Not fatal: Windows still installs without it.
    private static func addWindowsDrivers(to vm: VMInstance, library: VMLibrary) async throws {
        vm.installStatus = "Downloading Windows drivers"
        do {
            let disc = try await WindowsDrivers.prepareDisc(in: vm.bundle.url, cache: library.installersURL) { url in
                let file = try await download(url, into: library, for: vm)
                vm.installStatus = "Preparing Windows drivers…"
                vm.installProgress = nil
                return file
            }
            vm.attachDriversDisc(disc)
            vm.saveNow()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw error
        } catch {
            // still give setup the answer file: no TPM required, and it can finish offline
            if let disc = try? await WindowsDrivers.answerOnlyDisc(in: vm.bundle.url) {
                vm.attachDriversDisc(disc)
                vm.saveNow()
            }
            vm.lastError = "Windows will install, but without network until it has drivers: \(ErrorMessages.message(for: error) ?? error.localizedDescription) The user guide explains how to add them."
        }
    }

    private static func download(_ url: URL, into library: VMLibrary, for vm: VMInstance) async throws -> URL {
        // a machine the user put somewhere else keeps its installer with it, on the drive they chose
        let folder = library.isOutsideLibrary(vm) ? vm.bundle.url : library.installersURL
        let task = DownloadTask(source: url, destination: folder.appendingPathComponent(url.lastPathComponent))
        vm.activeDownload = task
        defer { vm.activeDownload = nil }
        return try await task.run()
    }
}

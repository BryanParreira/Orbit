import AppKit
import Observation
import Virtualization

/// One virtual machine in the library: its configuration, live state and engine.
@Observable
@MainActor
final class VMInstance: Identifiable {
    let bundle: VMBundle
    var config: VMConfiguration {
        didSet {
            guard config != oldValue else { return }
            scheduleSave()
            (backend as? AppleBackend)?.update(config: config)
            (backend as? QEMUBackend)?.update(config: config)
        }
    }

    private(set) var state: VMState = .stopped
    private(set) var startedAt: Date?
    /// Set when the user (not the guest) is stopping the machine.
    private var stoppedByUser = false
    private(set) var isDisposableRun = false
    private(set) var hasSavedState = false
    private(set) var snapshots: [VMSnapshot] = []
    private(set) var diskUsageBytes: Int64 = 0
    /// The guest's address on the network, once it has one.
    private(set) var guestIPAddress: String?
    /// What the machine costs the Mac right now (QEMU machines, which run as their own process).
    private(set) var hostCPUPercent: Double?
    private(set) var hostResidentBytes: Int64?
    /// The last few minutes of `hostCPUPercent` and `hostResidentBytes`, for the sparklines.
    private(set) var cpuHistory: [Double] = []
    private(set) var memoryHistory: [Double] = []
    static let historyLength = 60
    /// The virtualization service process found for an Apple-engine machine.
    @ObservationIgnored private var servicePID: pid_t?
    @ObservationIgnored private var lastCPUSample: (time: UInt64, at: Date)?
    var screenshot: NSImage?
    var installProgress: Double?
    var installStatus: String?
    var activeDownload: DownloadTask?
    /// Display overlays hide while this is set.
    private(set) var isCapturingScreenshot = false
    /// Shown as an alert by whichever window is frontmost.
    var lastError: String?

    @ObservationIgnored private(set) var backend: VMBackend?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var screenshotTimer: Timer?
    @ObservationIgnored private var healthTimer: Timer?
    @ObservationIgnored private var usageTimer: Timer?
    @ObservationIgnored private var portForwarder: PortForwarder?
    @ObservationIgnored private var isPreparingStart = false

    nonisolated let id: UUID

    var template: OSTemplate? { OSTemplate.template(id: config.templateID) }
    /// How the machine is named in the system log: a short id, never its name (which can say
    /// what the machine is for, and ends up in diagnostics and sysdiagnose archives).
    nonisolated var logID: String { "machine-\(id.uuidString.prefix(8).lowercased())" }
    var appleBackend: AppleBackend? { backend as? AppleBackend }
    var canSuspend: Bool { backend?.supportsSuspend ?? (config.engine == .apple) }
    var hasEmbeddedDisplay: Bool { config.engine == .apple }

    init(bundle: VMBundle, config: VMConfiguration) {
        self.bundle = bundle
        self.config = config
        self.id = config.id
        refreshFileState()
        if let image = NSImage(contentsOf: bundle.screenshotURL) {
            screenshot = image
        }
    }

    // MARK: - Lifecycle

    func start(options: StartOptions = []) async {
        await perform {
            // a second click while an automatic snapshot is taken must not start twice
            guard state == .stopped, !isPreparingStart else { return }
            isPreparingStart = true
            stoppedByUser = false
            defer { isPreparingStart = false }
            // machine names stay out of the system log: they can say what the machine is for
            Log.lifecycle.info("Starting \(self.logID, privacy: .public) (\(self.config.engine.rawValue, privacy: .public), \(self.config.guestOS.rawValue, privacy: .public))")
            if config.requireAuthentication {
                try await DeviceAuthentication.authenticate(reason: "Start the virtual machine “\(config.name)”")
            }
            try ResourceGuard.checkCanStart(self, library: VMLibrary.shared)
            try PackageValidator.checkFiles(of: bundle)
            if !options.contains(.disposable), await takeAutomaticSnapshotIfDue() {
                // another machine may have started while the snapshot was taken
                try ResourceGuard.checkCanStart(self, library: VMLibrary.shared)
            }
            // a new network identity for each cold start; a suspended guest keeps the card it has
            if config.network.randomizeMACOnStart == true, !hasSavedState {
                config.network.macAddress = NetworkConfiguration.randomMACAddress()
            }
            if config.network.mode == .lab, config.network.labID.flatMap({ LabStore.shared.lab(with: $0) }) == nil {
                throw VMError.invalidConfiguration("“\(config.name)” is set to a lab network, but it isn't in a lab any more. Choose another network in its settings, or add it to a lab.")
            }
            let backend = makeBackendIfNeeded()
            isDisposableRun = options.contains(.disposable)
            try await backend.start(options: options)
            config.lastRunAt = Date()
            startedAt = Date()
            refreshFileState()
            startScreenshotTimer()
            startHealthTimer()
            startUsageTimer()
        }
    }

    func requestStop() async {
        stoppedByUser = true
        await perform { try await backend?.requestStop() }
    }

    func forceStop() async {
        stoppedByUser = true
        await perform {
            await captureScreenshot()
            try await backend?.forceStop()
        }
    }

    func pause() async {
        await perform {
            await captureScreenshot()
            try await backend?.pause()
        }
    }

    func resume() async {
        await perform { try await backend?.resume() }
    }

    func restart() async {
        await perform { try await backend?.restart() }
    }

    /// Ctrl-Alt-Delete, which the Mac keyboard can't send (Windows sign-in, Task Manager).
    var canSendCtrlAltDelete: Bool { state == .running && backend is QEMUBackend }

    func sendCtrlAltDelete() async {
        await perform { try await (backend as? QEMUBackend)?.sendKeys(["ctrl", "alt", "delete"]) }
    }

    func suspend() async {
        stoppedByUser = true
        await perform {
            await captureScreenshot()
            try await backend?.suspend()
            refreshFileState()
        }
    }

    /// Quit path: suspend when possible, otherwise ask the guest to shut down and wait briefly.
    func stopForQuit() async {
        guard state.isActive else { return }
        if state == .installing {
            // an interrupted install can't be resumed; cancel it cleanly
            appleBackend?.cancelInstallation()
            for _ in 0..<50 where state.isActive {
                try? await Task.sleep(for: .milliseconds(100))
            }
            return
        }
        if config.suspendOnQuit && canSuspend && !isDisposableRun && (state == .running || state == .paused) {
            await suspend()
            if !state.isActive { return }
        }
        await requestStop()
        // Windows in particular can take a while to shut down cleanly
        for _ in 0..<150 where state.isActive {
            try? await Task.sleep(for: .milliseconds(200))
        }
        if state.isActive {
            await forceStop()
        }
    }

    /// Stop background work before the machine's files are removed.
    func prepareForDeletion() {
        saveTask?.cancel()
        screenshotTimer?.invalidate()
        healthTimer?.invalidate()
        usageTimer?.invalidate()
        activeDownload?.cancel()
    }

    func discardSavedState() {
        try? FileManager.default.removeItem(at: bundle.savedStateURL)
        refreshFileState()
    }

    // MARK: - macOS install

    func cancelInstallation() {
        activeDownload?.cancel()
        appleBackend?.cancelInstallation()
    }

    /// - Returns: true only when macOS finished installing (not on failure or cancellation).
    @discardableResult
    func installMacOS(from ipsw: URL) async -> Bool {
        do {
            try ResourceGuard.checkCanStart(self, library: VMLibrary.shared)
        } catch {
            report(error)
            return false
        }
        guard let backend = makeBackendIfNeeded() as? AppleBackend else { return false }
        installProgress = 0
        installStatus = "Installing macOS…"
        var installed = false
        await perform {
            try await backend.installMacOS(from: ipsw) { [weak self] fraction in
                self?.installProgress = fraction
            }
            config.bootFromInstaller = false
            installed = true
        }
        installProgress = nil
        installStatus = nil
        refreshFileState()
        return installed
    }

    // MARK: - Media

    /// A hands-off install ends with the guest powering itself off. Take out the installer and
    /// answer disc then, and start the new system. A machine the user stopped is left alone.
    private func finishUnattendedInstallIfDone() {
        guard config.setupDisc != nil, !stoppedByUser, let startedAt, Date().timeIntervalSince(startedAt) > 90 else { return }
        ejectInstaller()
        saveNow()
        Notifier.post(title: "“\(config.name)” is installed", body: "Starting it now.", identifier: "setup-done-\(id)")
        Task { @MainActor in await start() }
    }

    func ejectInstaller() {
        removeInstallers()
        config.bootFromInstaller = false
    }

    /// Use `url` as the installer. A Windows drivers disc stays attached alongside it.
    func attachInstaller(_ url: URL) {
        let extras = config.disks.filter { $0.isDriversDisc || $0.isSetupDisc }
        removeInstallers(keeping: url, keepDrivers: true)
        config.disks.removeAll { $0.isRemovable }
        config.disks.append(DiskConfiguration(path: url.path, sizeGiB: 0, isReadOnly: true, interface: .usb, isRemovable: true))
        config.disks.append(contentsOf: extras)
        config.bootFromInstaller = true
    }

    /// Attach the disc Windows setup installs its VirtIO drivers from.
    func attachDriversDisc(_ url: URL) {
        config.disks.removeAll { $0.isDriversDisc }
        config.disks.append(DiskConfiguration(path: url.path, sizeGiB: 0, isReadOnly: true, interface: .usb, isRemovable: true))
    }

    /// Attach the answer disc that lets a Linux installer run without questions.
    func attachSetupDisc(_ url: URL) {
        config.disks.removeAll { $0.isSetupDisc }
        config.disks.append(DiskConfiguration(path: url.path, sizeGiB: 0, isReadOnly: true, interface: .usb, isRemovable: true))
    }

    /// Detach installer media. Media Orbit put in the package (a downloaded installer, the
    /// drivers disc) has no other use, so its file goes too and the space comes back.
    private func removeInstallers(keeping kept: URL? = nil, keepDrivers: Bool = false) {
        let package = bundle.url.resolvingSymlinksInPath().standardizedFileURL.path
        for disk in config.disks where disk.isRemovable && disk.path != kept?.path && !(keepDrivers && (disk.isDriversDisc || disk.isSetupDisc)) {
            // only a file Orbit itself put directly in the package, never one elsewhere
            let url = URL(fileURLWithPath: disk.path).resolvingSymlinksInPath().standardizedFileURL
            guard url.deletingLastPathComponent().path == package else { continue }
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: VMLibrary.verificationMarker(for: url))
        }
        config.disks.removeAll { $0.isRemovable }
    }

    /// Validate and attach an installer image picked by the user.
    func attachInstallerChecked(_ url: URL) {
        switch FileInspector.inspect(url) {
        case .ipsw where config.guestOS == .macOS:
            lastError = "macOS VMs are installed when they are created. To reinstall, create a new macOS VM with this restore image."
        case .iso, .diskImage(.raw):
            attachInstaller(url)
        case .unsupported(let reason):
            lastError = reason
        default:
            lastError = "“\(url.lastPathComponent)” is not an installer image. Choose an .iso file."
        }
    }

    /// Add a disk image made elsewhere as an extra drive (converted if needed).
    func importDisk(_ url: URL) async {
        guard case .diskImage(let format) = FileInspector.inspect(url) else {
            if case .unsupported(let reason) = FileInspector.inspect(url) { lastError = reason } else {
                lastError = "“\(url.lastPathComponent)” is not a disk image."
            }
            return
        }
        guard !state.isActive else {
            lastError = "Shut down the machine before adding a disk."
            return
        }
        installStatus = format.isNative(to: config.engine) ? "Importing disk…" : "Converting \(format.displayName) disk…"
        defer { installStatus = nil }
        await perform {
            let id = UUID()
            let size = await FileInspector.virtualSizeGiB(of: url, format: format)
            let name = try await DiskImporter.importDisk(url, format: format, into: bundle.url, id: id, engine: config.engine)
            config.disks.append(DiskConfiguration(id: id, path: name, sizeGiB: size, interface: config.guestOS == .windows ? .nvme : .virtio))
            saveNow()
        }
        refreshFileState()
    }

    /// Remove a drive from the configuration and delete its file from the package.
    func removeDisk(_ disk: DiskConfiguration) {
        guard !state.isActive, !disk.isRemovable else { return }
        config.disks.removeAll { $0.id == disk.id }
        if !disk.isExternal {
            try? FileManager.default.trashItem(at: bundle.diskURL(for: disk), resultingItemURL: nil)
        }
        saveNow()
        refreshFileState()
    }

    // MARK: - Snapshots

    func takeSnapshot(named name: String) async {
        await perform {
            let wasRunning = state == .running || state == .paused
            if wasRunning {
                guard canSuspend else {
                    throw VMError.unsupported("Live snapshots for this engine. Shut down the VM first")
                }
                await captureScreenshot()
                try await backend?.suspend()
            }
            do {
                try await SnapshotStore.create(named: name, for: self)
            } catch {
                // the machine was suspended for the snapshot: bring it back before reporting
                if wasRunning { try? await backend?.start(options: []) }
                refreshFileState()
                throw error
            }
            if wasRunning {
                // resumes from the state that was just captured
                try await backend?.start(options: [])
                startedAt = Date()
            }
            refreshFileState()
        }
    }

    func restore(_ snapshot: VMSnapshot) async {
        guard installStatus == nil else {
            lastError = "Wait for “\(config.name)” to finish \(installStatus?.lowercased() ?? "setting up") before restoring a snapshot."
            return
        }
        await perform {
            if state.isActive {
                try await backend?.forceStop()
            }
            try await SnapshotStore.restore(snapshot, for: self)
            if let image = NSImage(contentsOf: bundle.screenshotURL) { screenshot = image }
            refreshFileState()
        }
    }

    /// The newest snapshot, for "Revert to Last Snapshot".
    var latestSnapshot: VMSnapshot? { snapshots.first }

    /// Parallels-style SmartGuard: a snapshot on the machine's schedule, taken as it starts.
    /// Only where it's an instant APFS clone; never holds up the start if it fails.
    /// - Returns: true when a snapshot was taken.
    private func takeAutomaticSnapshotIfDue() async -> Bool {
        guard config.automaticSnapshots != .off, HostInfo.supportsCloning(at: bundle.url) else { return false }
        do {
            guard try await SnapshotStore.takeAutomaticIfDue(for: self) else { return false }
            refreshFileState()
            return true
        } catch {
            lastError = "Couldn't take the automatic snapshot: \(ErrorMessages.message(for: error) ?? error.localizedDescription) The machine starts anyway."
            return false
        }
    }

    /// Change a snapshot's note or lock.
    func edit(_ snapshot: VMSnapshot, note: String? = nil, locked: Bool? = nil) {
        var changed = snapshot
        if let note { changed.note = note.isEmpty ? nil : note }
        if let locked { changed.isLocked = locked ? true : nil }
        do {
            try SnapshotStore.update(changed, for: self)
        } catch {
            report(error)
        }
        refreshFileState()
    }

    func delete(_ snapshot: VMSnapshot) {
        do {
            try SnapshotStore.delete(snapshot, for: self)
        } catch {
            report(error)
        }
        refreshFileState()
    }

    // MARK: - Screenshots

    func captureScreenshot() async {
        guard state == .running else { return }
        let full: NSImage
        if let qemu = backend as? QEMUBackend {
            // QEMU draws in its own window; ask it for the guest's screen instead
            guard let image = await qemu.screenshot() else { return }
            full = image
        } else {
            guard appleBackend?.displayView?.window != nil else { return }
            // hide Orbit's own overlays so only the guest's pixels are captured
            isCapturingScreenshot = true
            defer { isCapturingScreenshot = false }
            try? await Task.sleep(for: .milliseconds(80))
            guard let image = await appleBackend?.screenshot() else { return }
            full = image
        }
        // a frame grabbed before the guest redraws (just after resume) is solid black
        if screenshot != nil && full.isNearlyBlack { return }
        // a preview, not a capture: keep it small in memory and on disk
        let image = full.scaled(maxWidth: 1600)
        screenshot = image
        if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: bundle.screenshotURL, options: .atomic)
        }
    }

    /// Pauses the machine before the host disk fills up, which would hurt macOS and could corrupt
    /// the guest's disk.
    private func startHealthTimer() {
        healthTimer?.invalidate()
        healthTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state == .running else { return }
                // disks grow as the guest writes; keep the Storage figure current
                let disks = self.config.disks.filter { !$0.isRemovable && !$0.isExternal }.map(self.bundle.diskURL(for:))
                self.diskUsageBytes = disks.reduce(0) { $0 + DiskImageService.allocatedBytes(at: $1) }
                self.refreshGuestAddress()
                guard let free = ResourceGuard.lowDiskSpace(for: self) else { return }
                Log.lifecycle.warning("Pausing \(self.logID, privacy: .public): \(free) bytes free")
                Notifier.post(title: "“\(self.config.name)” was paused", body: "Only \(free.formattedBytes) is left on its disk. Free up space, then resume it.", identifier: "lowdisk-\(self.id)")
                await self.pause()
                self.lastError = "“\(self.config.name)” was paused because only \(free.formattedBytes) is left on its disk. Free up space, then resume it."
            }
        }
    }

    /// Apple-engine machines on shared networking: Mac ports relayed to the guest. (QEMU does
    /// its own forwarding.)
    private func startPortForwarding() {
        guard portForwarder == nil, config.engine == .apple, config.network.mode == .nat, !config.network.portForwards.isEmpty else { return }
        let forwarder = PortForwarder(forwards: config.network.portForwards, macAddress: config.network.macAddress)
        let problems = forwarder.start()
        portForwarder = forwarder
        if !problems.isEmpty {
            lastError = problems.joined(separator: "\n") + "\nAnother app may be using the port. Choose a different Mac port in Settings → Network."
        }
    }

    /// Looks up the guest's IP address: from the shared network's lease table (Apple engine), or
    /// QEMU's fixed user-mode address.
    func refreshGuestAddress() {
        guard state == .running else { guestIPAddress = nil; return }
        switch (config.engine, config.network.mode) {
        case (_, .none): guestIPAddress = nil
        case (.apple, .nat), (.apple, .hostOnly), (.apple, .lab): guestIPAddress = GuestNetwork.ipAddress(forMAC: config.network.macAddress)
        // a device of its own on the network: known once this Mac has talked to it
        case (_, .bridged): guestIPAddress = GuestNetwork.ipAddress(forMAC: config.network.macAddress)
        case (.qemu, _): guestIPAddress = GuestNetwork.qemuUserModeAddress
        }
    }

    /// Sampled every few seconds while a QEMU machine runs: CPU as a share of one core's time
    /// (100 = one full core), and resident memory.
    func sampleHostUsage() {
        let pid = (backend as? QEMUBackend)?.processID ?? servicePID
        guard state == .running, let pid, let usage = ProcessUsage.sample(pid: pid) else {
            hostCPUPercent = nil
            hostResidentBytes = nil
            lastCPUSample = nil
            return
        }
        let now = Date()
        if let last = lastCPUSample, now.timeIntervalSince(last.at) > 0.5 {
            let seconds = Double(usage.cpuNanoseconds &- last.time) / 1e9
            hostCPUPercent = max(0, seconds / now.timeIntervalSince(last.at) * 100)
        }
        lastCPUSample = (usage.cpuNanoseconds, now)
        hostResidentBytes = usage.residentBytes
        if let cpu = hostCPUPercent {
            cpuHistory.append(cpu)
            memoryHistory.append(Double(usage.residentBytes))
            if cpuHistory.count > Self.historyLength { cpuHistory.removeFirst(cpuHistory.count - Self.historyLength) }
            if memoryHistory.count > Self.historyLength { memoryHistory.removeFirst(memoryHistory.count - Self.historyLength) }
        }
    }

    /// Apple-engine machines run in a service process of their own; find it by when it started.
    /// Matching is by time, so it is repeated each sample until it succeeds.
    func resolveServiceProcess() {
        guard backend is AppleBackend, state == .running, let startedAt else { return }
        if let servicePID, ProcessUsage.sample(pid: servicePID) != nil { return }
        let running = VMLibrary.shared.vms.filter { $0.backend is AppleBackend && $0.state == .running }
            .compactMap { vm in vm.startedAt.map { (id: vm.config.id, startedAt: $0) } }
        servicePID = ProcessUsage.match(starts: running, to: ProcessUsage.virtualizationServices())[config.id]
    }

    /// A fresh guest asks for its address a few seconds after booting.
    private func pollGuestAddress() {
        Task { @MainActor [weak self] in
            for _ in 0..<20 {
                guard let self, self.state == .running || self.state == .starting else { return }
                self.refreshGuestAddress()
                if self.guestIPAddress != nil { return }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func startUsageTimer() {
        usageTimer?.invalidate()
        guard backend is QEMUBackend || backend is AppleBackend else { return }
        usageTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.resolveServiceProcess()
                self?.sampleHostUsage()
            }
        }
    }

    private func startScreenshotTimer() {
        screenshotTimer?.invalidate()
        guard hasEmbeddedDisplay || backend is QEMUBackend else { return }
        screenshotTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state == .running else { return }
                await self.captureScreenshot()
            }
        }
    }

    // MARK: - Persistence

    func saveNow() {
        saveTask?.cancel()
        do {
            try bundle.save(config)
        } catch {
            lastError = "Couldn't save settings: \(ErrorMessages.message(for: error) ?? error.localizedDescription)"
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func refreshFileState() {
        hasSavedState = FileManager.default.fileExists(atPath: bundle.savedStateURL.path)
        snapshots = SnapshotStore.list(for: bundle)
        let disks = config.disks.filter { !$0.isRemovable && !$0.isExternal }.map(bundle.diskURL(for:))
        diskUsageBytes = disks.reduce(0) { $0 + DiskImageService.allocatedBytes(at: $1) }
    }

    // MARK: - Private

    private func makeBackendIfNeeded() -> VMBackend {
        if let backend { return backend }
        let backend: VMBackend = switch config.engine {
        case .apple: AppleBackend(config: config, bundle: bundle)
        case .qemu: QEMUBackend(config: config, bundle: bundle)
        }
        backend.onStateChange = { [weak self] state, error in
            guard let self else { return }
            self.state = state
            Log.lifecycle.info("\(self.logID, privacy: .public) is now \(String(describing: state), privacy: .public)")
            if state == .running {
                self.startPortForwarding()
                self.pollGuestAddress()
            }
            if state == .stopped {
                self.finishUnattendedInstallIfDone()
                self.portForwarder?.stop()
                self.portForwarder = nil
                self.startedAt = nil
                self.guestIPAddress = nil
                self.hostCPUPercent = nil
                self.hostResidentBytes = nil
                self.cpuHistory = []
                self.memoryHistory = []
                self.servicePID = nil
                self.isDisposableRun = false
                self.screenshotTimer?.invalidate()
                self.healthTimer?.invalidate()
                self.usageTimer?.invalidate()
                self.refreshFileState()
                if !self.isDisposableRun {
                    Task { await VMLibrary.shared.backUpIfDue(self) }
                }
            }
            if let error {
                self.report(error)
            }
        }
        self.backend = backend
        return backend
    }

    private func perform(_ body: () async throws -> Void) async {
        do {
            try await body()
        } catch {
            report(error)
        }
    }

    /// Show an error to the user, unless it was a cancellation.
    func report(_ error: Error) {
        Log.lifecycle.error("\(self.logID, privacy: .public): \(String(describing: error), privacy: .public)")
        if let message = ErrorMessages.message(for: error) {
            lastError = message
        }
    }
}

extension VMInstance: Hashable {
    nonisolated static func == (lhs: VMInstance, rhs: VMInstance) -> Bool { lhs.id == rhs.id }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

private extension NSImage {
    func scaled(maxWidth: CGFloat) -> NSImage {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil), CGFloat(cg.width) > maxWidth else { return self }
        let height = (CGFloat(cg.height) * maxWidth / CGFloat(cg.width)).rounded()
        guard let ctx = CGContext(data: nil, width: Int(maxWidth), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return self }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: maxWidth, height: height))
        guard let small = ctx.makeImage() else { return self }
        return NSImage(cgImage: small, size: size)
    }

    /// True when a coarse sample of the image has no visible content.
    var isNearlyBlack: Bool {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return true }
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        return stride(from: 0, to: pixels.count, by: 4).allSatisfy { max(pixels[$0], pixels[$0 + 1], pixels[$0 + 2]) < 6 }
    }
}

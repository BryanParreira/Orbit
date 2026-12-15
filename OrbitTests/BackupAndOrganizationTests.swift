import Foundation
import Testing
@testable import Orbit

/// Backups, templates, snapshot notes and locks, and what an imported package may not set.
@Suite(.serialized)
@MainActor
final class BackupAndOrganizationTests {
    let library = VMLibrary.shared
    private var folders: [URL] = []

    deinit {
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-backup-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    /// A small stopped machine outside the library, forgotten again when the test ends.
    private func makeMachine(in folder: URL) throws -> VMInstance {
        let bundle = try library.makeBundle(named: "Backup-\(UUID().uuidString.prefix(6))", in: folder)
        try DiskImageService.createSparseRaw(at: bundle.url.appendingPathComponent("Disk-1.img"), bytes: 8 << 20)
        var config = VMConfiguration(name: "Backup \(UUID().uuidString.prefix(4))", engine: .apple, guestOS: .linux, cpuCount: 2, memoryMiB: 2048)
        config.disks = [DiskConfiguration(path: "Disk-1.img", sizeGiB: 1)]
        return try library.register(bundle: bundle, config: config)
    }

    @Test func backupIsListedRestoredAndPruned() async throws {
        let home = try makeFolder()
        let vault = try makeFolder()
        let vm = try makeMachine(in: home)
        defer { library.forgetUnreachable(vm.bundle.url) }

        var made: [URL] = []
        for _ in 0..<(VMLibrary.scheduledBackupsKept + 2) {
            made.append(try await library.backUp(vm, to: vault, pruning: true))
            try await Task.sleep(for: .milliseconds(20))
        }
        let kept = library.backups(of: vm, in: vault)
        #expect(kept.count == VMLibrary.scheduledBackupsKept, "the oldest scheduled backups go")
        #expect(kept.allSatisfy { $0.marker.machineID == vm.id })
        #expect(vm.config.lastBackupAt != nil)

        let restored = try await library.importPackage(at: kept[0].url)
        defer { library.forgetUnreachable(restored.bundle.url); try? FileManager.default.removeItem(at: restored.bundle.url) }
        #expect(restored.id != vm.id, "a restore never replaces the machine")
        #expect(FileManager.default.fileExists(atPath: restored.bundle.url.appendingPathComponent("Disk-1.img").path))
    }

    @Test func backupLeavesOtherPackagesAlone() async throws {
        let home = try makeFolder()
        let vault = try makeFolder()
        let vm = try makeMachine(in: home)
        let other = try makeMachine(in: home)
        defer { library.forgetUnreachable(vm.bundle.url); library.forgetUnreachable(other.bundle.url) }

        // a package that merely sits in the folder, with no Orbit marker
        let stranger = vault.appendingPathComponent("Not Mine.orbitvm")
        try FileManager.default.copyItem(at: other.bundle.url, to: stranger)
        for _ in 0..<(VMLibrary.scheduledBackupsKept + 1) {
            try await library.backUp(vm, to: vault, pruning: true)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(FileManager.default.fileExists(atPath: stranger.path))
        #expect(library.backups(of: other, in: vault).isEmpty)
    }

    @Test func runningMachineCannotBeBackedUp() async throws {
        let home = try makeFolder()
        let vm = try makeMachine(in: home)
        defer { library.forgetUnreachable(vm.bundle.url) }
        vm.installStatus = "Installing…"
        await #expect(throws: (any Error).self) { try await library.backUp(vm, to: home) }
        vm.installStatus = nil
    }

    @Test func lockedSnapshotSurvivesPruningAndDeletion() async throws {
        let home = try makeFolder()
        let vm = try makeMachine(in: home)
        defer { library.forgetUnreachable(vm.bundle.url) }
        vm.config.automaticSnapshots = .daily

        var now = Date()
        #expect(try await SnapshotStore.takeAutomaticIfDue(for: vm, now: now))
        vm.refreshFileState()
        let first = try #require(vm.snapshots.first)
        vm.edit(first, note: "before the upgrade", locked: true)
        let reloaded = try #require(SnapshotStore.list(for: vm.bundle).first { $0.id == first.id })
        #expect(reloaded.note == "before the upgrade")
        #expect(reloaded.locked)

        for _ in 0..<5 {
            now += 25 * 3600
            try await Task.sleep(for: .milliseconds(10))
            _ = try await SnapshotStore.takeAutomaticIfDue(for: vm, now: now)
        }
        let all = SnapshotStore.list(for: vm.bundle)
        #expect(all.contains { $0.id == first.id }, "locked snapshots are never pruned")
        #expect(all.filter { $0.isAutomatic == true && !$0.locked }.count == AutomaticSnapshots.keep)

        #expect(throws: (any Error).self) { try SnapshotStore.delete(reloaded, for: vm) }
        vm.edit(reloaded, locked: false)
        let unlocked = try #require(SnapshotStore.list(for: vm.bundle).first { $0.id == first.id })
        try SnapshotStore.delete(unlocked, for: vm)
    }

    @Test func snapshotCloneHoldsTheSnapshotsDisk() async throws {
        let home = try makeFolder()
        let vm = try makeMachine(in: home)
        defer { library.forgetUnreachable(vm.bundle.url) }
        let disk = vm.bundle.url.appendingPathComponent("Disk-1.img")
        let before = try Data(contentsOf: disk).prefix(16)
        let snapshot = try await SnapshotStore.create(named: "base", for: vm)
        // the machine moves on after the snapshot
        let handle = try FileHandle(forWritingTo: disk)
        try handle.write(contentsOf: Data(repeating: 0xAB, count: 16))
        try handle.close()

        let clone = try await library.cloneFromSnapshot(snapshot, of: vm)
        defer { library.forgetUnreachable(clone.bundle.url); try? FileManager.default.removeItem(at: clone.bundle.url) }
        #expect(clone.id != vm.id)
        #expect(clone.config.network.macAddress != vm.config.network.macAddress)
        #expect(try Data(contentsOf: clone.bundle.url.appendingPathComponent("Disk-1.img")).prefix(16) == before)
        #expect(try Data(contentsOf: disk).prefix(16) != before, "the original keeps its newer state")
        #expect(SnapshotStore.list(for: clone.bundle).isEmpty, "a clone starts with no snapshots")
    }

    @Test func machineExportsToOneFileAndComesBack() async throws {
        let home = try makeFolder()
        let vm = try makeMachine(in: home)
        defer { library.forgetUnreachable(vm.bundle.url) }
        _ = try await SnapshotStore.create(named: "private", for: vm)
        let archive = home.appendingPathComponent("\(vm.config.name).orbitvm.zip")
        try await library.exportArchive(vm, to: archive)
        #expect(FileInspector.inspect(archive) == .orbitArchive)

        let copy = try await library.importArchive(at: archive)
        defer { library.forgetUnreachable(copy.bundle.url); try? FileManager.default.removeItem(at: copy.bundle.url) }
        #expect(copy.id != vm.id, "importing next to the original gives the copy its own identity")
        #expect(copy.config.name != vm.config.name)
        #expect(SnapshotStore.list(for: copy.bundle).isEmpty, "snapshots stay behind")
        #expect(FileManager.default.fileExists(atPath: copy.bundle.diskURL(for: copy.config.disks[0]).path))
        // nothing left staged beside the library
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: library.rootURL.path))?.filter { VMLibrary.isOrbitTemporary($0) } ?? []
        #expect(leftovers.isEmpty)
    }

    @Test func archiveWithoutAMachineIsRefused() async throws {
        let home = try makeFolder()
        let empty = home.appendingPathComponent("stuff")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: empty.appendingPathComponent("a.txt"))
        let archive = home.appendingPathComponent("stuff.orbitvm.zip")
        let ditto = URL(fileURLWithPath: "/usr/bin/ditto")
        _ = try await DiskImageService.run(ditto, ["-c", "-k", "--keepParent", empty.path, archive.path])
        await #expect(throws: (any Error).self) { try await library.importArchive(at: archive) }
    }

    @Test func templateMakesAnIndependentMachine() async throws {
        let home = try makeFolder()
        let template = try makeMachine(in: home)
        defer { library.forgetUnreachable(template.bundle.url) }
        template.config.isTemplate = true
        template.config.tags = ["base"]

        let machine = try await library.createFromTemplate(template)
        defer { library.forgetUnreachable(machine.bundle.url); try? FileManager.default.removeItem(at: machine.bundle.url) }
        #expect(!machine.config.isTemplate)
        #expect(machine.config.tags == ["base"])
        #expect(machine.id != template.id)
        #expect(machine.config.network.macAddress != template.config.network.macAddress)
    }

    @Test func importedPackageCannotChooseBackupDestination() {
        var config = VMConfiguration(name: "Elsewhere", engine: .apple, guestOS: .linux, cpuCount: 2, memoryMiB: 2048)
        config.backupSchedule = .daily
        config.backupFolder = "/Users/someone/Documents"
        config.tags = (0..<50).map { "tag-\($0)" }
        PackageValidator.sanitize(&config, imported: true)
        #expect(config.backupSchedule == .off)
        #expect(config.backupFolder == nil)
        #expect(config.tags.count == 20)
    }

    @Test func olderConfigurationsStillLoad() throws {
        let json = #"{"name":"Old","engine":"apple","guestOS":"linux","cpuCount":2,"memoryMiB":2048}"#
        let config = try JSONDecoder.orbit.decode(VMConfiguration.self, from: Data(json.utf8))
        #expect(config.tags.isEmpty)
        #expect(!config.isTemplate)
        #expect(config.backupSchedule == .off)
        #expect(config.lastBackupAt == nil)
    }

    @Test func measuresThisProcess() throws {
        let usage = try #require(ProcessUsage.sample(pid: getpid()))
        #expect(usage.residentBytes > 1_000_000)
        #expect(usage.cpuNanoseconds > 0)
    }
}

import Foundation
import Testing
@testable import Orbit

struct DiskCompactorTests {
    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-compact-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func zeroBlocksBecomeHolesAndContentsStayIdentical() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let disk = folder.appendingPathComponent("Disk-1.img")
        // 96 MiB (APFS keeps files much smaller than this fully allocated): real data, 64 MiB of
        // written zeros (what a deleted file leaves), more data, a trailing hole
        var content = Data(repeating: 0x5A, count: 8 << 20)
        content += Data(repeating: 0, count: 64 << 20)
        content += Data((0..<(8 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try content.write(to: disk)
        let handle = try FileHandle(forWritingTo: disk)
        try handle.truncate(atOffset: 96 << 20)
        try handle.close()
        let before = DiskImageService.allocatedBytes(at: disk)

        let result = try await DiskCompactor.compact(disk)
        #expect(result.before == before)
        #expect(result.reclaimed >= 60 << 20, "the written zeros are given back (\(result.before) -> \(result.after))")
        let after = try Data(contentsOf: disk)
        #expect(after.count == 96 << 20, "the disk keeps its size")
        #expect(after.prefix(content.count) == content, "and its contents")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".compacting") }
        #expect(leftovers.isEmpty)
    }

    @Test func aDiskWithNothingToGiveBackIsLeftAlone() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let disk = folder.appendingPathComponent("Disk-1.img")
        let content = Data((0..<(64 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
        try content.write(to: disk)
        let result = try await DiskCompactor.compact(disk)
        #expect(result.reclaimed == 0)
        #expect(try Data(contentsOf: disk) == content)
    }

    @Test func sparseAppleImagesAreNotRewritten() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let disk = folder.appendingPathComponent("Disk-1.asif")
        try Data("x".utf8).write(to: disk)
        await #expect(throws: DiskCompactor.Failure.self) { _ = try await DiskCompactor.compact(disk) }
    }
}

import Darwin
import Foundation

/// Gives back disk space a machine's disk holds but no longer uses.
///
/// A guest that deletes files leaves their blocks allocated on this Mac, and a disk only grows.
/// Compacting rewrites the disk without its all-zero blocks (raw images) or its unused clusters
/// (qcow2, through qemu-img). Zero the guest's free space first for the best result (for
/// example `sudo dd if=/dev/zero of=/zero bs=1m; rm /zero`, or `fstrim -av` where it works).
enum DiskCompactor {
    struct Result: Equatable {
        var before: Int64
        var after: Int64
        var reclaimed: Int64 { max(0, before - after) }
    }

    enum Failure: LocalizedError {
        case notEnoughSpace(needed: Int64, free: Int64)
        case unsupported(String)

        var errorDescription: String? {
            switch self {
            case .notEnoughSpace(let needed, let free):
                "Compacting needs room for a second copy of the disk: \(needed.formattedBytes), but only \(free.formattedBytes) is free."
            case .unsupported(let reason): reason
            }
        }
    }

    static let blockSize = 4096
    private static let chunk = 1 << 20

    /// Compact one disk image in place. The machine must be stopped. The original is replaced
    /// only after the compacted copy is complete, so a failure leaves it as it was.
    static func compact(_ url: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> Result {
        let before = DiskImageService.allocatedBytes(at: url)
        if let free = HostInfo.freeSpaceBytes(at: url.deletingLastPathComponent()), free < before + ResourceGuard.minimumFreeToStart {
            throw Failure.notEnoughSpace(needed: before, free: free)
        }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).compacting")
        try? FileManager.default.removeItem(at: temporary)
        do {
            switch url.pathExtension.lowercased() {
            case "qcow2":
                guard let qemuImg = HostInfo.qemuImg() else { throw DiskImageError.qemuImgMissing }
                try await DiskImageService.run(qemuImg, ["convert", "-O", "qcow2", url.path, temporary.path])
            case "asif":
                throw Failure.unsupported("This disk is an Apple sparse image (ASIF), which macOS already keeps compact.")
            default:
                try await Task.detached(priority: .utility) {
                    try copySparse(from: url, to: temporary, progress: progress)
                }.value
            }
            let after = DiskImageService.allocatedBytes(at: temporary)
            // never swap in something larger: nothing was gained, so nothing changes
            guard after < before else {
                try? FileManager.default.removeItem(at: temporary)
                return Result(before: before, after: before)
            }
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            return Result(before: before, after: after)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    /// Copy `source` to `destination`, leaving a hole wherever the source has a hole or a
    /// whole block of zeros. Same length and same contents as the source.
    static func copySparse(from source: URL, to destination: URL, progress: (@Sendable (Double) -> Void)? = nil) throws {
        let input = open(source.path, O_RDONLY)
        guard input >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(input) }
        let output = open(destination.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard output >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(output) }

        var info = stat()
        guard fstat(input, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let length = Int64(info.st_size)
        guard ftruncate(output, off_t(length)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

        var buffer = [UInt8](repeating: 0, count: chunk)
        var position: Int64 = 0
        while position < length {
            // jump over holes
            let data = lseek(input, off_t(position), SEEK_DATA)
            if data < 0 {
                if errno == ENXIO { break }   // nothing but a hole to the end
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            position = Int64(data)
            var hole = lseek(input, off_t(position), SEEK_HOLE)
            if hole < 0 { hole = off_t(length) }
            while position < Int64(hole) {
                let want = min(chunk, Int(Int64(hole) - position))
                let got = buffer.withUnsafeMutableBytes { pread(input, $0.baseAddress, want, off_t(position)) }
                if got < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                if got == 0 { break }
                try writeNonZeroBlocks(buffer, count: got, at: position, to: output)
                position += Int64(got)
            }
            progress?(Double(position) / Double(max(1, length)))
        }
        guard fsync(output) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func writeNonZeroBlocks(_ buffer: [UInt8], count: Int, at offset: Int64, to fd: Int32) throws {
        try buffer.withUnsafeBytes { raw in
            var start = 0
            while start < count {
                let end = min(start + blockSize, count)
                if !isZero(raw, start..<end) {
                    var written = 0
                    while written < end - start {
                        let n = pwrite(fd, raw.baseAddress! + start + written, end - start - written, off_t(offset) + off_t(start + written))
                        if n < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                        written += n
                    }
                }
                start = end
            }
        }
    }

    private static func isZero(_ raw: UnsafeRawBufferPointer, _ range: Range<Int>) -> Bool {
        var i = range.lowerBound
        while i + 8 <= range.upperBound {
            if raw.loadUnaligned(fromByteOffset: i, as: UInt64.self) != 0 { return false }
            i += 8
        }
        while i < range.upperBound {
            if raw[i] != 0 { return false }
            i += 1
        }
        return true
    }
}

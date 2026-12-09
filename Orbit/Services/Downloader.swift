import Foundation
import Observation

/// A cancellable download with live progress and throughput for the UI.
///
/// Bytes are written straight into a hidden file beside `destination` as they arrive: nothing
/// passes through the system's temporary folder, so a 9 GB image needs no room on the Mac's own
/// disk when the machine lives on another drive, and finishing is an instant rename instead of
/// a long copy that looks like a stalled download. A dropped connection resumes from the bytes
/// already on disk.
@Observable
@MainActor
final class DownloadTask {
    let source: URL
    let destination: URL
    private(set) var receivedBytes: Int64 = 0
    private(set) var expectedBytes: Int64 = 0
    private(set) var bytesPerSecond: Double = 0
    private(set) var isFinished = false
    /// Times the connection dropped and the download picked up where it stopped.
    private(set) var retries = 0
    /// Waiting to retry after the connection dropped.
    private(set) var isReconnecting = false

    var fraction: Double {
        expectedBytes > 0 ? Double(receivedBytes) / Double(expectedBytes) : 0
    }

    var etaSeconds: Double? {
        guard bytesPerSecond > 0, expectedBytes > 0 else { return nil }
        return Double(expectedBytes - receivedBytes) / bytesPerSecond
    }

    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var isCancelled = false

    init(source: URL, destination: URL) {
        self.source = source
        self.destination = destination
    }

    /// Download unless a complete file already sits at `destination`.
    func run() async throws -> URL {
        // HTTPS only, from the first request (redirects are held to the same rule below)
        guard Self.isAllowedSource(source) else { throw URLError(.secureConnectionFailed) }
        if FileManager.default.fileExists(atPath: destination.path) {
            isFinished = true
            return destination
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString.prefix(8)).download")
        let file = try StagingFile(url: staging)
        // never leave a multi-gigabyte partial download behind
        var finished = false
        defer {
            file.close()
            if !finished { try? FileManager.default.removeItem(at: staging) }
        }

        let delegate = Delegate(file: file)
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForResource = 60 * 60 * 6
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: queue)
        self.session = session
        defer { session.finishTasksAndInvalidate() }

        var lastSample = (date: Date(), bytes: Int64(0))
        delegate.onProgress = { [weak self] received, expected in
            Task { @MainActor in
                guard let self else { return }
                self.receivedBytes = received
                self.expectedBytes = expected
                let now = Date()
                let elapsed = now.timeIntervalSince(lastSample.date)
                if elapsed >= 0.5 {
                    let instant = Double(max(0, received - lastSample.bytes)) / elapsed
                    self.bytesPerSecond = self.bytesPerSecond == 0 ? instant : self.bytesPerSecond * 0.7 + instant * 0.3
                    lastSample = (now, received)
                }
            }
        }
        if let total = await Self.segmentableSize(of: source) {
            do {
                try await downloadSegmented(total: total, file: file)
            } catch let error as URLError where error.code == .cancelled {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // a server that dislikes parallel requests still serves one stream
                Log.library.error("Parallel download failed, using one connection: \(error.localizedDescription, privacy: .public)")
                guard !isCancelled else { throw URLError(.cancelled) }
                try file.restart()
                receivedBytes = 0
                try await downloadResuming(session: session, delegate: delegate, file: file)
            }
        } else {
            try await downloadResuming(session: session, delegate: delegate, file: file)
        }
        file.close()
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: staging, to: destination)
        finished = true
        isFinished = true
        return destination
    }

    func cancel() {
        isCancelled = true
        cancelled.withLock { $0 = true }
        session?.invalidateAndCancel()
        segmentSessions.withLock { $0.forEach { $0.invalidateAndCancel() } }
    }

    // MARK: - Parallel segments

    /// One connection to a distant mirror rarely fills a fast line. Large files are fetched in
    /// several ranges at once, each written straight to its place in the staging file.
    nonisolated static let segmentCount = 8
    nonisolated(unsafe) static var minimumSegmentedSize: Int64 = 128 << 20

    @ObservationIgnored private let cancelled = Locked(false)
    @ObservationIgnored private let segmentSessions = Locked<[URLSession]>([])

    /// The file's size when the server answers byte-range requests and the file is big enough
    /// to be worth splitting.
    nonisolated static func segmentableSize(of url: URL) async -> Int64? {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.timeoutInterval = 20
        guard let (_, response) = try? await URLSession.shared.data(for: request, delegate: RedirectPolicy()),
              let http = response as? HTTPURLResponse, http.statusCode == 206,
              let range = http.value(forHTTPHeaderField: "Content-Range"),
              let total = range.split(separator: "/").last.flatMap({ Int64($0) }),
              total >= minimumSegmentedSize else { return nil }
        return total
    }

    /// Splits `0..<total` into `count` contiguous inclusive ranges.
    nonisolated static func segments(total: Int64, count: Int) -> [ClosedRange<Int64>] {
        let size = (total + Int64(count) - 1) / Int64(count)
        return stride(from: Int64(0), to: total, by: Int(size)).map { start in
            start...min(total - 1, start + size - 1)
        }
    }

    private func downloadSegmented(total: Int64, file: StagingFile) async throws {
        try file.preallocate(total)
        expectedBytes = total
        let counter = Locked<Int64>(0)
        sampleStart = (Date(), 0)
        let url = source
        let cancelledFlag = cancelled
        try await withThrowingTaskGroup(of: Void.self) { group in
            for range in Self.segments(total: total, count: Self.segmentCount) {
                group.addTask { [weak self] in
                    let segment = Segment(range: range, file: file) { added in
                        let received = counter.withLock { $0 += added; return $0 }
                        Task { @MainActor in self?.report(received) }
                    }
                    try await segment.run(url: url) { session in
                        self?.segmentSessions.withLock { $0.append(session) }
                    } isCancelled: { cancelledFlag.withLock { $0 } }
                }
            }
            try await group.waitForAll()
        }
        receivedBytes = total
    }

    @ObservationIgnored private var sampleStart = (date: Date(), bytes: Int64(0))

    private func report(_ received: Int64) {
        guard received > receivedBytes else { return }
        receivedBytes = received
        let now = Date()
        let elapsed = now.timeIntervalSince(sampleStart.date)
        if elapsed >= 0.5 {
            let instant = Double(max(0, received - sampleStart.bytes)) / elapsed
            bytesPerSecond = bytesPerSecond == 0 ? instant : bytesPerSecond * 0.7 + instant * 0.3
            sampleStart = (now, received)
        }
    }

    nonisolated static let maximumRetries = 5

    /// Mirrors drop long downloads now and then, and Wi-Fi blips. Ask for the rest of the file
    /// (or start over when the server can't resume) instead of failing a 9 GB download at 90%.
    private func downloadResuming(session: URLSession, delegate: Delegate, file: StagingFile) async throws {
        while true {
            // a cancelled session can't make new tasks (creating one raises an exception)
            guard !isCancelled else { throw URLError(.cancelled) }
            var request = URLRequest(url: source)
            let offset = file.size
            if offset > 0 {
                request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
            }
            do {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    delegate.onFinish = { result in continuation.resume(with: result) }
                    session.dataTask(with: request).resume()
                }
                return
            } catch let error as URLError where Self.isTransient(error) && retries < Self.maximumRetries {
                retries += 1
                bytesPerSecond = 0
                // 4, 8, 16, 30, 30 seconds: long enough for Wi-Fi to come back
                isReconnecting = true
                defer { isReconnecting = false }
                try await Task.sleep(for: .seconds(min(30, 2 << retries)))
            }
        }
    }

    nonisolated static func isTransient(_ error: URLError) -> Bool {
        switch error.code {
        case .networkConnectionLost, .timedOut, .notConnectedToInternet, .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost:
            true
        default:
            false
        }
    }

    /// The partial file on the destination's drive. Used only from the session's serial queue
    /// (and by `run` before and after it).
    private final class StagingFile: @unchecked Sendable {
        let url: URL
        private var handle: FileHandle?
        private(set) var size: Int64 = 0

        init(url: URL) throws {
            self.url = url
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
            }
            handle = try FileHandle(forWritingTo: url)
        }

        func write(_ data: Data) throws {
            try handle?.write(contentsOf: data)
            size += Int64(data.count)
        }

        /// The server sent the whole file again: drop what's there.
        func restart() throws {
            try handle?.truncate(atOffset: 0)
            size = 0
        }

        func close() {
            try? handle?.close()
            handle = nil
        }

        /// Reserve the whole file so segments can write anywhere in it.
        func preallocate(_ bytes: Int64) throws {
            try handle?.truncate(atOffset: UInt64(bytes))
        }

        /// Safe from several threads at once: each call names its own offset.
        func write(_ data: Data, at offset: Int64) throws {
            guard let fd = handle?.fileDescriptor else { throw URLError(.cancelled) }
            try data.withUnsafeBytes { buffer in
                var done = 0
                while done < buffer.count {
                    let n = pwrite(fd, buffer.baseAddress! + done, buffer.count - done, off_t(offset) + off_t(done))
                    if n < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    done += n
                }
            }
        }
    }

    /// HTTPS, or plain HTTP to this Mac itself (a local mirror; the tests use one).
    nonisolated static func isAllowedSource(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": true
        case "http": ["127.0.0.1", "localhost", "::1"].contains(url.host(percentEncoded: false)?.lowercased() ?? "")
        default: false
        }
    }

    /// Redirects stay on HTTPS: a mirror can't bounce a download to plain HTTP.
    final class RedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url?.scheme == "https" ? request : nil)
        }
    }

    /// One byte range of the file, fetched on its own connection and retried where it stopped.
    private final class Segment: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let end: Int64
        private var position: Int64
        private let file: StagingFile
        private let onBytes: (Int64) -> Void
        private var failure: Error?
        private var finish: ((Result<Void, Error>) -> Void)?

        init(range: ClosedRange<Int64>, file: StagingFile, onBytes: @escaping (Int64) -> Void) {
            position = range.lowerBound
            end = range.upperBound
            self.file = file
            self.onBytes = onBytes
        }

        func run(url: URL, register: (URLSession) -> Void, isCancelled: @escaping () -> Bool) async throws {
            var attempts = 0
            while position <= end {
                if isCancelled() { throw URLError(.cancelled) }
                var request = URLRequest(url: url)
                request.setValue("bytes=\(position)-\(end)", forHTTPHeaderField: "Range")
                let configuration = URLSessionConfiguration.default
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                configuration.timeoutIntervalForResource = 60 * 60 * 6
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 1
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
                register(session)
                failure = nil
                do {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        finish = { continuation.resume(with: $0) }
                        session.dataTask(with: request).resume()
                    }
                    session.finishTasksAndInvalidate()
                } catch let error as URLError where DownloadTask.isTransient(error) && attempts < DownloadTask.maximumRetries {
                    session.invalidateAndCancel()
                    attempts += 1
                    try await Task.sleep(for: .seconds(min(30, 2 << attempts)))
                } catch {
                    session.invalidateAndCancel()
                    throw error
                }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url?.scheme == "https" ? request : nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard (response as? HTTPURLResponse)?.statusCode == 206 else {
                failure = URLError(.badServerResponse)
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let count = Int64(min(Int64(data.count), end - position + 1))
            guard count > 0 else { return }
            do {
                try file.write(data.prefix(Int(count)), at: position)
            } catch {
                failure = error
                dataTask.cancel()
                return
            }
            position += count
            onBytes(count)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let failure {
                finish?(.failure(failure))
            } else if let error {
                finish?(.failure(error))
            } else if position <= end {
                finish?(.failure(URLError(.networkConnectionLost)))
            } else {
                finish?(.success(()))
            }
            finish = nil
        }
    }

    private final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        var onProgress: ((Int64, Int64) -> Void)?
        var onFinish: ((Result<Void, Error>) -> Void)?
        private let file: StagingFile
        private var expected: Int64 = 0
        private var writeError: Error?
        private var lastReport = Date.distantPast

        init(file: StagingFile) {
            self.file = file
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url?.scheme == "https" ? request : nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            writeError = nil
            guard let http = response as? HTTPURLResponse else { completionHandler(.allow); return }
            switch http.statusCode {
            case 206:
                // the rest of the file, after what's on disk
                expected = file.size + max(0, response.expectedContentLength)
            case 200..<300:
                // the whole file: from the start, even if a resume was asked for
                do { try file.restart() } catch { writeError = error; completionHandler(.cancel); return }
                expected = max(0, response.expectedContentLength)
            default:
                writeError = URLError(http.statusCode == 404 ? .fileDoesNotExist : .badServerResponse)
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            do {
                try file.write(data)
            } catch {
                writeError = error
                dataTask.cancel()
                return
            }
            let now = Date()
            if now.timeIntervalSince(lastReport) >= 0.1 {
                lastReport = now
                onProgress?(file.size, max(expected, file.size))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            onProgress?(file.size, max(expected, file.size))
            if let writeError {
                onFinish?(.failure(writeError))
            } else if let error {
                onFinish?(.failure(error))
            } else if expected > 0 && file.size < expected {
                // the server closed early without an error: treat it as a dropped connection
                onFinish?(.failure(URLError(.networkConnectionLost)))
            } else {
                onFinish?(.success(()))
            }
            onFinish = nil
        }
    }
}

/// A value shared between threads.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

extension Int64 {
    var formattedBytes: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}

extension Double {
    var formattedDuration: String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = self > 3600 ? [.hour, .minute] : [.minute, .second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: self) ?? ""
    }
}

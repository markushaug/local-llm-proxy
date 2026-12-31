import Foundation

// MARK: - High-Throughput, Resumable, Parallel Range Downloader for CoreML ANE Weights
//
// Avoids `URLSession.AsyncBytes` byte-by-byte iteration on `@MainActor` (which throttles throughput
// to ~0.3 MB/s and triggers 60-second request timeouts on residential links). Uses native `CFNetwork`
// `URLSessionDataDelegate` chunk callbacks on a background queue, automatic gzip decompression for
// JSON/tokenizer assets (16.3 MB -> 3.8 MB over the wire), and 6-way parallel HTTP `Range` segments
// with on-disk `.part.NN` resume and 4x exponential-backoff retries for the 224 MB FP16 weight file.

enum NeuralDownloadError: LocalizedError {
    case invalidURL(String)
    case badStatus(Int, String)
    case sizeMismatch(expected: Int64, actual: Int64)

    var errorDescription: String? {
        switch self {
        case let .invalidURL(u):
            return "Invalid model URL: \(u)"
        case let .badStatus(code, file):
            return "HTTP \(code) while downloading \(file)"
        case let .sizeMismatch(expected, actual):
            return "Downloaded weight size mismatch (expected \(expected) bytes, got \(actual) bytes)"
        }
    }
}

actor NeuralProgressTracker {
    private var completedBaseBytes: Int64
    private var inFlightChunkBytes: [String: Int64] = [:]
    private let startTime = CFAbsoluteTimeGetCurrent()
    private let initialBytes: Int64
    private var lastReportTime: CFAbsoluteTime = 0

    init(alreadyOnDisk: Int64) {
        self.completedBaseBytes = alreadyOnDisk
        self.initialBytes = alreadyOnDisk
    }

    func updateChunk(key: String, bytes: Int64, force: Bool = false) -> (total: Int64, mbPerSec: Double, shouldEmit: Bool) {
        inFlightChunkBytes[key] = bytes
        let total = completedBaseBytes + inFlightChunkBytes.values.reduce(0, +)
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = max(0.05, now - startTime)
        let freshBytes = max(0, total - initialBytes)
        let speed = (Double(freshBytes) / (1024.0 * 1024.0)) / elapsed
        if force || (now - lastReportTime) >= 0.14 {
            lastReportTime = now
            return (total, speed, true)
        }
        return (total, speed, false)
    }

    func commitChunk(key: String, finalBytes: Int64) {
        inFlightChunkBytes.removeValue(forKey: key)
        completedBaseBytes += finalBytes
    }
}

private final class StreamToFileDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let partURL: URL
    private let requestedOffset: Int64
    private let onBytesWritten: @Sendable (Int64) -> Void
    private var fileHandle: FileHandle?
    private var currentSize: Int64
    private var httpStatus: Int = 0
    private var continuation: CheckedContinuation<Int64, Error>?
    private var finished = false

    init(
        partURL: URL,
        requestedOffset: Int64,
        onBytesWritten: @escaping @Sendable (Int64) -> Void,
        continuation: CheckedContinuation<Int64, Error>
    ) {
        self.partURL = partURL
        self.requestedOffset = requestedOffset
        self.currentSize = requestedOffset
        self.onBytesWritten = onBytesWritten
        self.continuation = continuation
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            finish(.failure(NeuralDownloadError.badStatus(-1, partURL.lastPathComponent)))
            completionHandler(.cancel)
            return
        }
        httpStatus = http.statusCode

        // 416 means the byte range is already completely satisfied on disk
        if httpStatus == 416 {
            finish(.success(currentSize))
            completionHandler(.cancel)
            return
        }

        guard httpStatus == 200 || httpStatus == 206 else {
            finish(.failure(NeuralDownloadError.badStatus(httpStatus, partURL.lastPathComponent)))
            completionHandler(.cancel)
            return
        }

        do {
            let fm = FileManager.default
            if !fm.fileExists(atPath: partURL.path) {
                fm.createFile(atPath: partURL.path, contents: nil)
            }
            let fh = try FileHandle(forWritingTo: partURL)
            if httpStatus == 206 && requestedOffset > 0 {
                try fh.seekToEnd()
                currentSize = Int64(try fh.offset())
            } else {
                // Server ignored Range or fresh 200 download: truncate and write from 0
                try fh.truncate(atOffset: 0)
                currentSize = 0
            }
            fileHandle = fh
            onBytesWritten(currentSize)
            completionHandler(.allow)
        } catch {
            finish(.failure(error))
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !finished, let fh = fileHandle else { return }
        do {
            try fh.write(contentsOf: data)
            currentSize += Int64(data.count)
            onBytesWritten(currentSize)
        } catch {
            finish(.failure(error))
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? fileHandle?.close()
        fileHandle = nil
        if let error {
            finish(.failure(error))
        } else {
            finish(.success(currentSize))
        }
    }

    private func finish(_ result: Result<Int64, Error>) {
        guard !finished else { return }
        finished = true
        try? fileHandle?.close()
        fileHandle = nil
        let cont = continuation
        continuation = nil
        switch result {
        case let .success(sz):
            cont?.resume(returning: sz)
        case let .failure(err):
            cont?.resume(throwing: err)
        }
    }
}

enum NeuralModelDownloader {
    static let expectedTotalBytes: Double = 251_200_000
    private static let segmentSize: Int64 = 16 * 1024 * 1024 // 16 MB per Range segment
    private static let maxParallelSegments = 6
    private static let maxRetries = 4

    static func makeSession() -> (URLSession, OperationQueue) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 300       // 5 min idle stall timeout (never 60s!)
        cfg.timeoutIntervalForResource = 14_400   // 4 hour total resource ceiling
        cfg.waitsForConnectivity = true
        cfg.httpMaximumConnectionsPerHost = 8
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData

        let queue = OperationQueue()
        queue.name = "com.haugmarkus.local-llm-proxy.neural-download"
        queue.maxConcurrentOperationCount = 1 // Serializes FileHandle callbacks cleanly without locking
        queue.qualityOfService = .userInitiated
        let session = URLSession(configuration: cfg, delegate: nil, delegateQueue: queue)
        return (session, queue)
    }

    /// Streams a single URL to `partURL` off the main thread with automatic retries.
    /// When `range` is nil, `URLSession` negotiates transparent `gzip` compression (shrinking `tokenizer.json` 16.3 MB -> 3.8 MB).
    static func streamWithRetry(
        urlProvider: @escaping @Sendable (Int) async throws -> URL,
        partURL: URL,
        range: (start: Int64, end: Int64)?,
        authToken: String?,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> Int64 {
        let fm = FileManager.default
        var lastError: Error?

        for attempt in 1...maxRetries {
            try Task.checkCancellation()
            let existing: Int64 = {
                guard let attrs = try? fm.attributesOfItem(atPath: partURL.path),
                      let sz = attrs[.size] as? Int64 else { return 0 }
                return max(0, sz)
            }()

            if let range {
                let expectedLen = range.end - range.start + 1
                if existing >= expectedLen {
                    onProgress(expectedLen)
                    return expectedLen
                }
            }

            do {
                let targetURL = try await urlProvider(attempt)
                let (session, _) = makeSession()
                defer { session.finishTasksAndInvalidate() }

                let written: Int64 = try await withCheckedThrowingContinuation { cont in
                    var req = URLRequest(url: targetURL)
                    req.timeoutInterval = 300
                    req.setValue("local-llm-proxy/0.3", forHTTPHeaderField: "User-Agent")
                    if let authToken, !authToken.isEmpty, targetURL.host?.contains("huggingface.co") == true {
                        req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
                    }

                    var resumeOffset: Int64 = 0
                    if let range {
                        resumeOffset = existing
                        let reqStart = range.start + existing
                        req.setValue("bytes=\(reqStart)-\(range.end)", forHTTPHeaderField: "Range")
                        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                    } else if existing > 262_144 {
                        resumeOffset = existing
                        req.setValue("bytes=\(existing)-", forHTTPHeaderField: "Range")
                        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                    }

                    let delegate = StreamToFileDelegate(
                        partURL: partURL,
                        requestedOffset: resumeOffset,
                        onBytesWritten: onProgress,
                        continuation: cont
                    )
                    let task = session.dataTask(with: req)
                    task.delegate = delegate
                    task.resume()
                }
                return written
            } catch {
                lastError = error
                if attempt < maxRetries {
                    let backoffNs = UInt64(700_000_000 * attempt)
                    try? await Task.sleep(nanoseconds: backoffNs)
                }
            }
        }
        throw lastError ?? NeuralDownloadError.badStatus(-1, partURL.lastPathComponent)
    }

    /// Resolves the Hugging Face `302` redirect once via a 1-byte Range probe (`bytes=0-0`) to discover
    /// exact file byte length and the direct CDN URL (`Accept-Ranges: bytes`).
    private static func probeRemoteFile(url: URL, authToken: String?) async throws -> (cdnURL: URL, totalBytes: Int64) {
        let (session, _) = makeSession()
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.timeoutInterval = 45
        req.setValue("local-llm-proxy/0.3", forHTTPHeaderField: "User-Agent")
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let authToken, !authToken.isEmpty {
            req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }

        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (http.statusCode == 206 || http.statusCode == 200) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NeuralDownloadError.badStatus(code, url.lastPathComponent)
        }

        let finalURL = http.url ?? url
        if let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let slashIdx = cr.lastIndex(of: "/"),
           let total = Int64(cr[cr.index(after: slashIdx)...].trimmingCharacters(in: .whitespaces)),
           total > 0 {
            return (finalURL, total)
        }
        if http.expectedContentLength > 1 {
            return (finalURL, http.expectedContentLength)
        }
        throw NeuralDownloadError.badStatus(http.statusCode, url.lastPathComponent)
    }

    /// Salvages any legacy single-stream `weight.bin.part` from earlier versions into `.part.00`, `.part.01`, …
    /// so partial progress already on the user's disk is never wasted.
    private static func migrateLegacyPartIfPresent(dest: URL, totalBytes: Int64) {
        let fm = FileManager.default
        let legacyPart = dest.appendingPathExtension("part")
        let firstSeg = URL(fileURLWithPath: dest.path + ".part.00")
        guard fm.fileExists(atPath: legacyPart.path), !fm.fileExists(atPath: firstSeg.path) else { return }
        guard let legacyData = try? Data(contentsOf: legacyPart, options: .mappedIfSafe), !legacyData.isEmpty else {
            try? fm.removeItem(at: legacyPart)
            return
        }

        var offset = 0
        var segIdx = 0
        while offset < legacyData.count && Int64(segIdx) * segmentSize < totalBytes {
            let segStart = Int64(segIdx) * segmentSize
            let segLen = Int(min(segmentSize, totalBytes - segStart))
            let copyLen = min(segLen, legacyData.count - offset)
            if copyLen > 0 {
                let segURL = URL(fileURLWithPath: String(format: "%@.part.%02d", dest.path, segIdx))
                try? legacyData.subdata(in: offset..<(offset + copyLen)).write(to: segURL, options: .atomic)
            }
            offset += copyLen
            segIdx += 1
        }
        try? fm.removeItem(at: legacyPart)
    }

    /// Downloads a large binary (`weight.bin`) using 6 parallel 16 MB HTTP `Range` workers with per-segment resume.
    static func downloadSegmented(
        sourceURL: URL,
        dest: URL,
        label: String,
        authToken: String?,
        tracker: NeuralProgressTracker,
        onStatus: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)

        let probed = try await probeRemoteFile(url: sourceURL, authToken: authToken)
        let totalBytes = probed.totalBytes
        actor SignedURLBox {
            var url: URL
            init(_ u: URL) { self.url = u }
            func get() -> URL { url }
            func refresh(from source: URL, token: String?) async throws -> URL {
                let fresh = try await NeuralModelDownloader.probeRemoteFile(url: source, authToken: token)
                self.url = fresh.cdnURL
                return fresh.cdnURL
            }
        }
        let urlBox = SignedURLBox(probed.cdnURL)

        migrateLegacyPartIfPresent(dest: dest, totalBytes: totalBytes)

        var segments: [(index: Int, start: Int64, end: Int64, partURL: URL)] = []
        var pos: Int64 = 0
        var idx = 0
        while pos < totalBytes {
            let end = min(totalBytes - 1, pos + segmentSize - 1)
            let partURL = URL(fileURLWithPath: String(format: "%@.part.%02d", dest.path, idx))
            segments.append((idx, pos, end, partURL))
            pos = end + 1
            idx += 1
        }

        // Bounded 6-worker concurrent task group
        try await withThrowingTaskGroup(of: Void.self) { group in
            var nextToLaunch = 0

            func launch(_ seg: (index: Int, start: Int64, end: Int64, partURL: URL)) {
                group.addTask {
                    let key = "seg-\(seg.index)"
                    let finalLen = try await streamWithRetry(
                        urlProvider: { attempt in
                            if attempt > 1 {
                                return try await urlBox.refresh(from: sourceURL, token: authToken)
                            }
                            return await urlBox.get()
                        },
                        partURL: seg.partURL,
                        range: (seg.start, seg.end),
                        authToken: nil,
                        onProgress: { segBytes in
                            Task {
                                let snap = await tracker.updateChunk(key: key, bytes: segBytes)
                                if snap.shouldEmit {
                                    let mb = Double(snap.total) / (1024.0 * 1024.0)
                                    let frac = min(0.92, Double(snap.total) / expectedTotalBytes)
                                    let status = snap.mbPerSec >= 0.05
                                        ? String(format: "Downloading %@… %.0f / 240 MB (%.1f MB/s)", label, mb, snap.mbPerSec)
                                        : String(format: "Downloading %@… %.0f / 240 MB", label, mb)
                                    onStatus(frac, status)
                                }
                            }
                        }
                    )
                    await tracker.commitChunk(key: key, finalBytes: finalLen)
                }
            }

            while nextToLaunch < min(maxParallelSegments, segments.count) {
                launch(segments[nextToLaunch])
                nextToLaunch += 1
            }

            while try await group.next() != nil {
                if nextToLaunch < segments.count {
                    launch(segments[nextToLaunch])
                    nextToLaunch += 1
                }
            }
        }

        // Stitch verified segments into `dest.tmp` and atomically rename to `dest`
        let stitchedTmp = URL(fileURLWithPath: dest.path + ".stitching")
        try? fm.removeItem(at: stitchedTmp)
        fm.createFile(atPath: stitchedTmp.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: stitchedTmp)
        var writtenTotal: Int64 = 0

        for seg in segments {
            let expectedSegLen = seg.end - seg.start + 1
            let readHandle = try FileHandle(forReadingFrom: seg.partURL)
            defer { try? readHandle.close() }
            var segRead: Int64 = 0
            while true {
                let chunk = try readHandle.read(upToCount: 4 * 1024 * 1024) ?? Data()
                if chunk.isEmpty { break }
                try outHandle.write(contentsOf: chunk)
                segRead += Int64(chunk.count)
            }
            if segRead != expectedSegLen {
                try? outHandle.close()
                try? fm.removeItem(at: stitchedTmp)
                throw NeuralDownloadError.sizeMismatch(expected: expectedSegLen, actual: segRead)
            }
            writtenTotal += segRead
        }
        try outHandle.close()

        guard writtenTotal == totalBytes else {
            try? fm.removeItem(at: stitchedTmp)
            throw NeuralDownloadError.sizeMismatch(expected: totalBytes, actual: writtenTotal)
        }

        try? fm.removeItem(at: dest)
        try fm.moveItem(at: stitchedTmp, to: dest)
        for seg in segments {
            try? fm.removeItem(at: seg.partURL)
        }
    }
}

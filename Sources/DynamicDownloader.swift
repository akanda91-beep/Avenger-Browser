import Foundation

enum AvDynamicError: LocalizedError {
    case httpStatus(Int)
    case invalidMedia(String)
    case rangeNotSupported
    case integrityMismatch(String)

    var errorDescription: String? {
        switch self {
        case .httpStatus(410): return "HTTP 410 (Link expired). Tap Refresh."
        case .httpStatus(403): return "HTTP 403 (Blocked). Tap Refresh or Resume."
        case .httpStatus(let c): return "Server returned HTTP \(c)"
        case .invalidMedia(let m): return m
        case .rangeNotSupported: return "Server did not honor byte-range requests."
        case .integrityMismatch(let m): return m
        }
    }
}

struct AvDynamicSegment: Codable {
    let id: Int
    let start: Int64
    var written: Int64
    var end: Int64 // inclusive

    var length: Int64 { max(0, end - start + 1) }
    var remaining: Int64 { max(0, length - written) }
    var nextOffset: Int64 { start + written }
    var isComplete: Bool { start + written > end }
}

struct AvDynamicLedger: Codable {
    var url: String
    let totalSize: Int64
    let eTag: String?
    let lastModified: String?
    var segments: [AvDynamicSegment]
}

final class AvDynamicDownloader: NSObject, URLSessionDataDelegate {
    private struct ProbeInfo {
        let totalSize: Int64
        let eTag: String?
        let lastModified: String?
    }

    static func workspaceDir(in partDir: URL, id: UUID) -> URL {
        partDir.appendingPathComponent("dyn_\(id.uuidString)", isDirectory: true)
    }

    static func hasLedger(in partDir: URL, id: UUID) -> Bool {
        let url = workspaceDir(in: partDir, id: id).appendingPathComponent("ledger.json")
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func removeWorkspace(in partDir: URL, id: UUID) {
        try? FileManager.default.removeItem(at: workspaceDir(in: partDir, id: id))
    }

    private let baseRequest: URLRequest
    private let destinationURL: URL
    private let workDir: URL
    private let ledgerURL: URL
    private let maxConnections: Int
    private let minSplitBytes: Int64 = 512 * 1024
    private let minFileSizeForSplit: Int64 = 1_048_576
    private let validateMedia: Bool
    private let onProgress: (Int64, Int64, Double, Int) -> Void
    private let onMerging: () -> Void

    private let lock = NSLock()
    private let timerQueue = DispatchQueue(label: "avenger.dyn.stalltimer")
    private var ledger: AvDynamicLedger?
    private var nextSegID = 0
    private var activeTasks: [Int: URLSessionDataTask] = [:]
    private var taskToSegID: [Int: Int] = [:]
    private var expectedStartByTask: [Int: Int64] = [:]
    private var validatedHeaderTasks: Set<Int> = []
    private var fileHandles: [Int: FileHandle] = [:]
    private var retriesBySeg: [Int: Int] = [:]
    private var lastByteTimeBySeg: [Int: Date] = [:]
    private var didFinish = false
    private var lastReportTime = Date()
    private var lastReportBytes: Int64 = 0
    private var smoothedSpeed: Double = 0
    private var didEmitFirstData = false
    private var lastPersistTime = Date()
    private var session: URLSession?
    private var stallTimer: DispatchSourceTimer?
    private var continuation: CheckedContinuation<Bool, Error>?

    init(
        request: URLRequest,
        destinationURL: URL,
        partDir: URL,
        id: UUID,
        maxConnections: Int = 6,
        validateMedia: Bool,
        onProgress: @escaping (Int64, Int64, Double, Int) -> Void,
        onMerging: @escaping () -> Void
    ) {
        self.baseRequest = request
        self.destinationURL = destinationURL
        self.workDir = Self.workspaceDir(in: partDir, id: id)
        self.ledgerURL = workDir.appendingPathComponent("ledger.json")
        self.maxConnections = max(2, min(8, maxConnections))
        self.validateMedia = validateMedia
        self.onProgress = onProgress
        self.onMerging = onMerging
        super.init()
    }

    /// Returns `true` when completed via dynamic segmentation, or `false` if the server lacks range support / file is small.
    func download() async throws -> Bool {
        try Task.checkCancellation()
        let existingLedger = loadLedger()
        let probeResult = try await probe(hasExistingLedger: existingLedger != nil)
        guard let probe = probeResult else { return false }

        try Task.checkCancellation()
        let preparedLedger = try prepareWorkspace(existing: existingLedger, probe: probe)
        if preparedLedger.segments.allSatisfy(\.isComplete) {
            onMerging()
            try mergeSegments(preparedLedger)
            try? FileManager.default.removeItem(at: workDir)
            return true
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpMaximumConnectionsPerHost = maxConnections
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 3600
        cfg.waitsForConnectivity = false

        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.qualityOfService = .utility
        let urlSession = URLSession(configuration: cfg, delegate: self, delegateQueue: delegateQueue)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                let initialWritten = preparedLedger.segments.reduce(0) { $0 + $1.written }
                let initialTotal = preparedLedger.totalSize

                lock.lock()
                // onCancel may run before the continuation is installed.
                guard !didFinish, !Task.isCancelled else {
                    lock.unlock()
                    urlSession.invalidateAndCancel()
                    cont.resume(throwing: CancellationError())
                    return
                }
                self.ledger = preparedLedger
                self.nextSegID = (preparedLedger.segments.map(\.id).max() ?? -1) + 1
                self.lastReportBytes = initialWritten
                self.lastReportTime = Date()
                self.smoothedSpeed = 0
                self.didEmitFirstData = false
                self.session = urlSession
                self.continuation = cont
                persistLedgerLocked()
                let sched = scheduleLocked()
                let initialActive = activeTasks.count
                lock.unlock()

                startStallTimer()
                if !sched.allDone {
                    onProgress(initialWritten, initialTotal, 0, initialActive)
                }
                for t in sched.toResume { t.resume() }
                if sched.allDone { finishAndMerge() }
            }
        } onCancel: {
            self.abort(throwing: CancellationError(), preserveWorkspace: true)
        }
    }

    // MARK: - Probe & Workspace Preparation

    private func probe(hasExistingLedger: Bool) async throws -> ProbeInfo? {
        var req = baseRequest
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")

        // Inspect headers only, even if the server ignores Range.
        let probeSession = URLSession(configuration: .ephemeral)
        defer { probeSession.invalidateAndCancel() }
        let resp: URLResponse
        do {
            let (bytes, response) = try await probeSession.bytes(for: req)
            bytes.task.cancel()
            resp = response
        } catch {
            try Task.checkCancellation()
            if hasExistingLedger { throw error }
            return nil
        }
        try Task.checkCancellation()

        guard let http = resp as? HTTPURLResponse else { return nil }
        if [401, 403, 410, 429, 503].contains(http.statusCode) {
            if hasExistingLedger { throw AvDynamicError.httpStatus(http.statusCode) }
            return nil
        }
        if validateMedia && Self.isBadMime(http.value(forHTTPHeaderField: "Content-Type")) {
            if hasExistingLedger { throw AvDynamicError.invalidMedia("Server returned HTML instead of video.") }
            return nil
        }
        guard http.statusCode == 206,
              let cr = Self.parseContentRange(http.value(forHTTPHeaderField: "Content-Range")),
              cr.start == 0,
              cr.total >= minFileSizeForSplit else {
            return nil
        }

        return ProbeInfo(
            totalSize: cr.total,
            eTag: http.value(forHTTPHeaderField: "ETag"),
            lastModified: http.value(forHTTPHeaderField: "Last-Modified")
        )
    }

    private func prepareWorkspace(existing: AvDynamicLedger?, probe: ProbeInfo) throws -> AvDynamicLedger {
        let fm = FileManager.default
        if let old = existing,
           old.totalSize == probe.totalSize,
           Self.validatorsMatch(old: old, newETag: probe.eTag, newLM: probe.lastModified) {
            var reconciled = old
            reconciled.url = ""
            for i in reconciled.segments.indices {
                let seg = reconciled.segments[i]
                let f = segFileURL(seg.id)
                let diskSize = (try? fm.attributesOfItem(atPath: f.path)[.size] as? Int64) ?? 0
                reconciled.segments[i].written = min(max(0, diskSize), seg.length)
            }
            return reconciled
        }

        try? fm.removeItem(at: workDir)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        return AvDynamicLedger(
            url: "",
            totalSize: probe.totalSize,
            eTag: probe.eTag,
            lastModified: probe.lastModified,
            segments: [AvDynamicSegment(id: 0, start: 0, written: 0, end: probe.totalSize - 1)]
        )
    }

    private func loadLedger() -> AvDynamicLedger? {
        guard let data = try? Data(contentsOf: ledgerURL) else { return nil }
        return try? JSONDecoder().decode(AvDynamicLedger.self, from: data)
    }

    private func segFileURL(_ id: Int) -> URL {
        workDir.appendingPathComponent("seg_\(id).part")
    }

    // MARK: - Dynamic Scheduling & Half-Splitting

    private func scheduleLocked() -> (toResume: [URLSessionDataTask], allDone: Bool) {
        guard !didFinish, var cur = ledger else { return ([], false) }
        if cur.segments.allSatisfy(\.isComplete) { return ([], true) }

        var toResume: [URLSessionDataTask] = []
        while activeTasks.count < maxConnections {
            if let idleIdx = cur.segments.indices
                .filter({ !cur.segments[$0].isComplete && activeTasks[cur.segments[$0].id] == nil })
                .max(by: { cur.segments[$0].remaining < cur.segments[$1].remaining }) {
                if let t = makeTaskLocked(seg: cur.segments[idleIdx], ledger: cur) {
                    toResume.append(t)
                    continue
                }
                break
            }

            guard let splitIdx = cur.segments.indices
                .filter({ !cur.segments[$0].isComplete && cur.segments[$0].remaining >= minSplitBytes * 2 })
                .max(by: { cur.segments[$0].remaining < cur.segments[$1].remaining }) else {
                break
            }

            let target = cur.segments[splitIdx]
            let half = target.remaining / 2
            let splitPoint = target.nextOffset + (target.remaining - half)
            let originalEnd = target.end
            cur.segments[splitIdx].end = splitPoint - 1

            let newID = nextSegID
            nextSegID += 1
            let newSeg = AvDynamicSegment(id: newID, start: splitPoint, written: 0, end: originalEnd)
            cur.segments.append(newSeg)
            ledger = cur
            persistLedgerLocked()

            if let t = makeTaskLocked(seg: newSeg, ledger: cur) {
                toResume.append(t)
            } else {
                break
            }
        }
        return (toResume, false)
    }

    private func makeTaskLocked(seg: AvDynamicSegment, ledger: AvDynamicLedger) -> URLSessionDataTask? {
        guard let session = session, !seg.isComplete else { return nil }
        var req = baseRequest
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        req.setValue("bytes=\(seg.nextOffset)-\(seg.end)", forHTTPHeaderField: "Range")
        if let eTag = ledger.eTag, !eTag.hasPrefix("W/") {
            req.setValue(eTag, forHTTPHeaderField: "If-Range")
        } else if let lm = ledger.lastModified {
            req.setValue(lm, forHTTPHeaderField: "If-Range")
        }

        let task = session.dataTask(with: req)
        activeTasks[seg.id] = task
        taskToSegID[task.taskIdentifier] = seg.id
        expectedStartByTask[task.taskIdentifier] = seg.nextOffset
        lastByteTimeBySeg[seg.id] = Date()
        return task
    }

    // MARK: - Stall Detection Timer

    private func startStallTimer() {
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + 3.0, repeating: 3.0)
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            let now = Date()
            var stalled: [URLSessionDataTask] = []
            self.lock.lock()
            if !self.didFinish {
                for (segID, task) in self.activeTasks {
                    if let last = self.lastByteTimeBySeg[segID], now.timeIntervalSince(last) > 12.0 {
                        self.lastByteTimeBySeg[segID] = now
                        stalled.append(task)
                    }
                }
            }
            self.lock.unlock()
            for t in stalled { t.cancel() }
        }
        lock.lock()
        if didFinish {
            lock.unlock()
            return
        }
        self.stallTimer = timer
        lock.unlock()
        timer.resume()
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        guard !didFinish,
              let segID = taskToSegID[dataTask.taskIdentifier],
              let expectedStart = expectedStartByTask[dataTask.taskIdentifier],
              let cur = ledger,
              let idx = cur.segments.firstIndex(where: { $0.id == segID }),
              !cur.segments[idx].isComplete else {
            lock.unlock()
            completionHandler(.cancel)
            return
        }

        guard let http = response as? HTTPURLResponse else {
            lock.unlock()
            completionHandler(.cancel)
            abort(throwing: AvDynamicError.rangeNotSupported, preserveWorkspace: true)
            return
        }
        if validateMedia && Self.isBadMime(http.value(forHTTPHeaderField: "Content-Type") ?? response.mimeType) {
            lock.unlock()
            completionHandler(.cancel)
            abort(throwing: AvDynamicError.invalidMedia("Server returned HTML instead of video."), preserveWorkspace: false)
            return
        }
        guard http.statusCode == 206 else {
            let code = http.statusCode
            lock.unlock()
            completionHandler(.cancel)
            if code == 200 {
                abort(throwing: AvDynamicError.rangeNotSupported, preserveWorkspace: false)
            } else {
                abort(throwing: AvDynamicError.httpStatus(code), preserveWorkspace: true)
            }
            return
        }
        guard let cr = Self.parseContentRange(http.value(forHTTPHeaderField: "Content-Range")),
              cr.start == expectedStart,
              cr.total == cur.totalSize else {
            lock.unlock()
            completionHandler(.cancel)
            abort(throwing: AvDynamicError.integrityMismatch("Server byte range mismatch."), preserveWorkspace: false)
            return
        }

        let seg = cur.segments[idx]
        let fileURL = segFileURL(segID)
        do {
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            }
            let fh = try FileHandle(forWritingTo: fileURL)
            try fh.truncate(atOffset: UInt64(seg.written))
            try fh.seek(toOffset: UInt64(seg.written))
            try? fileHandles[segID]?.close()
            fileHandles[segID] = fh
            lastByteTimeBySeg[segID] = Date()
            lock.unlock()
            completionHandler(.allow)
        } catch {
            lock.unlock()
            completionHandler(.cancel)
            abort(throwing: error, preserveWorkspace: true)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var cancelTask: URLSessionDataTask?
        var toResume: [URLSessionDataTask] = []
        var allDone = false
        var emitProgress: (Int64, Int64, Double, Int)?

        lock.lock()
        guard !didFinish,
              let segID = taskToSegID[dataTask.taskIdentifier],
              var cur = ledger,
              let idx = cur.segments.firstIndex(where: { $0.id == segID }),
              let fh = fileHandles[segID] else {
            lock.unlock()
            return
        }

        let seg = cur.segments[idx]
        if seg.isComplete {
            taskToSegID.removeValue(forKey: dataTask.taskIdentifier)
            expectedStartByTask.removeValue(forKey: dataTask.taskIdentifier)
            validatedHeaderTasks.remove(dataTask.taskIdentifier)
            activeTasks.removeValue(forKey: segID)
            try? fh.close()
            fileHandles.removeValue(forKey: segID)
            let sched = scheduleLocked()
            toResume = sched.toResume
            allDone = sched.allDone
            lock.unlock()
            dataTask.cancel()
            for t in toResume { t.resume() }
            if allDone { finishAndMerge() }
            return
        }

        if validateMedia && seg.start == 0 && seg.written == 0 && !validatedHeaderTasks.contains(dataTask.taskIdentifier) {
            validatedHeaderTasks.insert(dataTask.taskIdentifier)
            if Self.looksLikeHTML(data) {
                lock.unlock()
                dataTask.cancel()
                abort(throwing: AvDynamicError.invalidMedia("Server blocked download with HTML page."), preserveWorkspace: false)
                return
            }
        }

        let allowed = seg.remaining
        let chunk = Int64(data.count) > allowed ? data.prefix(Int(allowed)) : data
        if !chunk.isEmpty {
            do {
                try fh.write(contentsOf: chunk)
            } catch {
                lock.unlock()
                dataTask.cancel()
                abort(throwing: error, preserveWorkspace: true)
                return
            }
            cur.segments[idx].written += Int64(chunk.count)
            ledger = cur
            lastByteTimeBySeg[segID] = Date()
            retriesBySeg[segID] = 0
        }

        let now = Date()
        if cur.segments[idx].isComplete {
            try? fh.close()
            fileHandles.removeValue(forKey: segID)
            activeTasks.removeValue(forKey: segID)
            taskToSegID.removeValue(forKey: dataTask.taskIdentifier)
            expectedStartByTask.removeValue(forKey: dataTask.taskIdentifier)
            validatedHeaderTasks.remove(dataTask.taskIdentifier)
            cancelTask = dataTask
            persistLedgerLocked()
            let sched = scheduleLocked()
            toResume = sched.toResume
            allDone = sched.allDone
        } else if now.timeIntervalSince(lastPersistTime) >= 2.0 {
            persistLedgerLocked()
        }

        let dt = now.timeIntervalSince(lastReportTime)
        let shouldEmitFirst = !didEmitFirstData && !chunk.isEmpty
        if shouldEmitFirst || dt >= 0.4 || allDone {
            let writtenTotal = cur.segments.reduce(0) { $0 + $1.written }
            let deltaBytes = max(0, writtenTotal - lastReportBytes)
            if deltaBytes > 0 {
                let instantSpeed = Double(deltaBytes) / max(0.15, dt)
                smoothedSpeed = smoothedSpeed > 0
                    ? (smoothedSpeed * 0.65 + instantSpeed * 0.35)
                    : instantSpeed
                didEmitFirstData = true
            }
            lastReportBytes = writtenTotal
            lastReportTime = now
            emitProgress = (writtenTotal, cur.totalSize, smoothedSpeed, activeTasks.count)
        }
        lock.unlock()

        cancelTask?.cancel()
        if let p = emitProgress { onProgress(p.0, p.1, p.2, p.3) }
        for t in toResume { t.resume() }
        if allDone { finishAndMerge() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard !didFinish,
              let segID = taskToSegID.removeValue(forKey: task.taskIdentifier) else {
            lock.unlock()
            return
        }
        expectedStartByTask.removeValue(forKey: task.taskIdentifier)
        validatedHeaderTasks.remove(task.taskIdentifier)
        activeTasks.removeValue(forKey: segID)
        if let fh = fileHandles.removeValue(forKey: segID) { try? fh.close() }

        guard let cur = ledger,
              let idx = cur.segments.firstIndex(where: { $0.id == segID }) else {
            lock.unlock()
            return
        }

        if cur.segments[idx].isComplete {
            persistLedgerLocked()
            let sched = scheduleLocked()
            lock.unlock()
            for t in sched.toResume { t.resume() }
            if sched.allDone { finishAndMerge() }
            return
        }

        let retries = (retriesBySeg[segID] ?? 0) + 1
        retriesBySeg[segID] = retries
        persistLedgerLocked()

        if retries > 4 {
            lock.unlock()
            abort(throwing: error ?? AvDynamicError.integrityMismatch("Connection closed early."), preserveWorkspace: true)
            return
        }
        lock.unlock()

        let delay = (error != nil) ? 1.0 : 0.25
        timerQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            guard !self.didFinish,
                  let live = self.ledger,
                  let liveIdx = live.segments.firstIndex(where: { $0.id == segID }),
                  !live.segments[liveIdx].isComplete,
                  self.activeTasks[segID] == nil else {
                self.lock.unlock()
                return
            }
            let retryTask = self.makeTaskLocked(seg: live.segments[liveIdx], ledger: live)
            self.lock.unlock()
            retryTask?.resume()
        }
    }

    // MARK: - Merge & Cleanup

    private func finishAndMerge() {
        lock.lock()
        guard !didFinish, let finalLedger = ledger else {
            lock.unlock()
            return
        }
        didFinish = true
        let cont = self.continuation
        self.continuation = nil
        let timer = self.stallTimer
        self.stallTimer = nil
        let handles = Array(self.fileHandles.values)
        self.fileHandles.removeAll()
        let urlSession = self.session
        self.session = nil
        lock.unlock()

        timer?.cancel()
        for fh in handles { try? fh.close() }
        urlSession?.finishTasksAndInvalidate()

        onMerging()
        DispatchQueue.global(qos: .utility).async { [self] in
            do {
                try self.mergeSegments(finalLedger)
                try? FileManager.default.removeItem(at: self.workDir)
                cont?.resume(returning: true)
            } catch {
                cont?.resume(throwing: error)
            }
        }
    }

    private func mergeSegments(_ ledger: AvDynamicLedger) throws {
        let sorted = ledger.segments.sorted { $0.start < $1.start }
        var expectedCursor: Int64 = 0
        for seg in sorted {
            guard seg.start == expectedCursor, seg.written == seg.length else {
                throw AvDynamicError.integrityMismatch("Incomplete segment detected.")
            }
            expectedCursor += seg.length
        }
        guard expectedCursor == ledger.totalSize else {
            throw AvDynamicError.integrityMismatch("Final file size mismatch.")
        }

        let tmpMerged = workDir.appendingPathComponent("merged.tmp")
        try? FileManager.default.removeItem(at: tmpMerged)
        FileManager.default.createFile(atPath: tmpMerged.path, contents: nil)
        let writer = try FileHandle(forWritingTo: tmpMerged)
        defer { try? writer.close() }

        var totalWritten: Int64 = 0
        for seg in sorted {
            let reader = try FileHandle(forReadingFrom: segFileURL(seg.id))
            defer { try? reader.close() }
            var remaining = seg.length
            while remaining > 0 {
                let chunkSize = Int(min(remaining, 1_048_576))
                let data = try autoreleasepool { try reader.read(upToCount: chunkSize) }
                guard let bytes = data, !bytes.isEmpty else {
                    throw AvDynamicError.integrityMismatch("Segment file ended early.")
                }
                try writer.write(contentsOf: bytes)
                remaining -= Int64(bytes.count)
                totalWritten += Int64(bytes.count)
            }
        }
        try writer.close()
        guard totalWritten == ledger.totalSize else {
            throw AvDynamicError.integrityMismatch("Merged size mismatch.")
        }
        try FileManager.default.moveItem(at: tmpMerged, to: destinationURL)
    }

    private func abort(throwing error: Error, preserveWorkspace: Bool) {
        lock.lock()
        guard !didFinish else {
            lock.unlock()
            return
        }
        didFinish = true
        if preserveWorkspace { persistLedgerLocked() }
        let cont = self.continuation
        self.continuation = nil
        let timer = self.stallTimer
        self.stallTimer = nil
        let tasks = Array(self.activeTasks.values)
        self.activeTasks.removeAll()
        self.taskToSegID.removeAll()
        self.expectedStartByTask.removeAll()
        self.validatedHeaderTasks.removeAll()
        let handles = Array(self.fileHandles.values)
        self.fileHandles.removeAll()
        let urlSession = self.session
        self.session = nil
        lock.unlock()

        timer?.cancel()
        for t in tasks { t.cancel() }
        for fh in handles { try? fh.close() }
        urlSession?.invalidateAndCancel()
        if !preserveWorkspace { try? FileManager.default.removeItem(at: workDir) }
        cont?.resume(throwing: error)
    }

    private func persistLedgerLocked() {
        guard let ledger = ledger, let data = try? JSONEncoder().encode(ledger) else { return }
        try? data.write(to: ledgerURL, options: .atomic)
        lastPersistTime = Date()
    }

    // MARK: - Helpers

    private static func parseContentRange(_ header: String?) -> (start: Int64, end: Int64, total: Int64)? {
        guard let h = header?.trimmingCharacters(in: .whitespaces),
              h.lowercased().hasPrefix("bytes ") else { return nil }
        let slash = h.dropFirst(6).split(separator: "/")
        guard slash.count == 2 else { return nil }
        let totalStr = slash[1].trimmingCharacters(in: .whitespaces)
        guard let total = Int64(totalStr), total > 0 else { return nil }
        let dash = slash[0].split(separator: "-")
        guard dash.count == 2 else { return nil }
        let startStr = dash[0].trimmingCharacters(in: .whitespaces)
        let endStr = dash[1].trimmingCharacters(in: .whitespaces)
        guard let start = Int64(startStr), let end = Int64(endStr), start >= 0, end >= start else { return nil }
        return (start, end, total)
    }

    private static func validatorsMatch(old: AvDynamicLedger, newETag: String?, newLM: String?) -> Bool {
        if let o = old.eTag, let n = newETag, !o.hasPrefix("W/"), !n.hasPrefix("W/") { return o == n }
        if let o = old.lastModified, let n = newLM { return o == n }
        return true
    }

    private static func isBadMime(_ mime: String?) -> Bool {
        guard let l = mime?.lowercased(), !l.isEmpty else { return false }
        return l.contains("text/html") || l.contains("xhtml") || l.contains("json") || l.contains("javascript") || l.contains("text/css")
    }

    private static func looksLikeHTML(_ data: Data) -> Bool {
        guard let s = String(bytes: data.prefix(128), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        return s.hasPrefix("<!doctype") || s.hasPrefix("<html") || s.hasPrefix("<?xml") || s.hasPrefix("{") || s.contains("<title>")
    }
}

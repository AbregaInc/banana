import Foundation
import os
import os.signpost
#if canImport(Darwin)
import Darwin
#endif

public struct DiagnosticTraceContext: Codable, Equatable, Hashable, Sendable {
    public let traceID: String
    public let spanID: String
    public let parentSpanID: String?
    public let traceFlags: String

    public init() {
        traceID = Self.randomHex(length: 32)
        spanID = Self.randomHex(length: 16)
        parentSpanID = nil
        traceFlags = "01"
    }

    private init(traceID: String, spanID: String, parentSpanID: String?, traceFlags: String) {
        self.traceID = traceID
        self.spanID = spanID
        self.parentSpanID = parentSpanID
        self.traceFlags = traceFlags
    }

    public var traceparent: String {
        "00-\(traceID)-\(spanID)-\(traceFlags)"
    }

    public init?(traceparent: String) {
        let fields = traceparent.lowercased().split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 4,
              fields[0] == "00",
              Self.isValidHex(String(fields[1]), length: 32, rejectingAllZero: true),
              Self.isValidHex(String(fields[2]), length: 16, rejectingAllZero: true),
              Self.isValidHex(String(fields[3]), length: 2, rejectingAllZero: false)
        else { return nil }
        traceID = String(fields[1])
        spanID = String(fields[2])
        parentSpanID = nil
        traceFlags = String(fields[3])
    }

    public func child() -> DiagnosticTraceContext {
        DiagnosticTraceContext(
            traceID: traceID,
            spanID: Self.randomHex(length: 16),
            parentSpanID: spanID,
            traceFlags: traceFlags)
    }

    private static func randomHex(length: Int) -> String {
        var result = ""
        result.reserveCapacity(length)
        while result.count < length {
            result += UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        }
        return String(result.prefix(length))
    }

    private static func isValidHex(
        _ value: String,
        length: Int,
        rejectingAllZero: Bool
    ) -> Bool {
        guard value.count == length,
              value.unicodeScalars.allSatisfy({
                  ($0.value >= 48 && $0.value <= 57) || ($0.value >= 97 && $0.value <= 102)
              })
        else { return false }
        return !rejectingAllZero || value.contains { $0 != "0" }
    }
}

public struct DiagnosticSpan: Codable, Equatable, Hashable, Sendable {
    public let operation: String
    public let context: DiagnosticTraceContext
    public let startedAt: Date

    public init(operation: String, context: DiagnosticTraceContext, startedAt: Date) {
        self.operation = operation
        self.context = context
        self.startedAt = startedAt
    }
}

public enum DiagnosticSpanStatus: String, Codable, Sendable {
    case succeeded
    case failed
    case cancelled
}

public enum DiagnosticEventKind: String, Codable, Sendable {
    case processLaunched
    case spanStarted
    case checkpoint
    case spanEnded
    case recoveredIncomplete
    case event
}

public struct DiagnosticEvent: Codable, Equatable, Sendable {
    public static let schemaVersion = 1

    public let schemaVersion: Int
    public let eventID: UUID
    public let processSessionID: UUID
    public let wallTime: Date
    public let monotonicNanoseconds: UInt64
    public let platform: String
    public let operation: String
    public let kind: DiagnosticEventKind
    public let context: DiagnosticTraceContext?
    public let status: DiagnosticSpanStatus?
    public let name: String?
    public let attributes: [String: String]

    public init(
        schemaVersion: Int = Self.schemaVersion,
        eventID: UUID = UUID(),
        processSessionID: UUID,
        wallTime: Date,
        monotonicNanoseconds: UInt64,
        platform: String,
        operation: String,
        kind: DiagnosticEventKind,
        context: DiagnosticTraceContext? = nil,
        status: DiagnosticSpanStatus? = nil,
        name: String? = nil,
        attributes: [String: String] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.eventID = eventID
        self.processSessionID = processSessionID
        self.wallTime = wallTime
        self.monotonicNanoseconds = monotonicNanoseconds
        self.platform = platform
        self.operation = operation
        self.kind = kind
        self.context = context
        self.status = status
        self.name = name
        self.attributes = attributes
    }
}

public struct DiagnosticRecoveredOperation: Equatable, Sendable {
    public let span: DiagnosticSpan
    public let previousProcessSessionID: UUID
    public let lastCheckpointAt: Date
    public let lastCheckpoint: String?
    public let attributes: [String: String]
}

public final class DiagnosticJournal: @unchecked Sendable {
    public static let shared = DiagnosticJournal()

    private struct ActiveSpanRecord: Codable, Sendable {
        var span: DiagnosticSpan
        var processSessionID: UUID
        var lastCheckpointAt: Date
        var lastCheckpoint: String?
        var attributes: [String: String]
    }

    private static let logger = Logger(
        subsystem: "com.boris.banana",
        category: "diagnostics")
    private static let signpostLog = OSLog(
        subsystem: "com.boris.banana",
        category: "diagnostics")

    public let directory: URL
    public let journalURL: URL
    public let processSessionID: UUID

    private let activeURL: URL
    private let peersDirectory: URL
    private let maxBytes: Int
    private let now: @Sendable () -> Date
    private let uptime: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(
        label: "banana.diagnostics.journal.io",
        qos: .utility)
    private let encoder: JSONEncoder
    private var active: [String: ActiveSpanRecord] = [:]
    private var activeDirty = false
    private var activeWritePending = false
    private var signpostIDs: [String: OSSignpostID] = [:]
    private var processStarted = false
    private var journalHandle: FileHandle?
    private var currentBytes = 0
    private var activeWriteCount = 0

    public convenience init() {
        self.init(directory: Self.defaultDirectory())
    }

    public init(
        directory: URL,
        maxBytes: Int = 512 * 1024,
        processSessionID: UUID = UUID(),
        now: @escaping @Sendable () -> Date = Date.init,
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.directory = directory
        journalURL = directory.appending(path: "events.ndjson")
        activeURL = directory.appending(path: "active-spans.json")
        peersDirectory = directory.appending(path: "Peers", directoryHint: .isDirectory)
        self.maxBytes = max(1_024, maxBytes)
        self.processSessionID = processSessionID
        self.now = now
        self.uptime = uptime

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder

        prepareDirectory(directory)
        prepareDirectory(peersDirectory)
        if !FileManager.default.fileExists(atPath: journalURL.path(percentEncoded: false)) {
            FileManager.default.createFile(atPath: journalURL.path(percentEncoded: false), contents: nil)
        }
        active = loadActiveRecords()
    }

    deinit {
        if let handle = journalHandle {
            try? handle.close()
        }
    }

    public func flush() {
        ioQueue.sync {
            flushActiveRecordsOnIOQueue()
        }
    }

    @discardableResult
    public func startProcessSession(
        attributes: [String: String] = [:]
    ) -> [DiagnosticRecoveredOperation] {
        let launchedAt = now()
        let monotonic = currentMonotonicNanoseconds()

        lock.lock()
        guard !processStarted else {
            lock.unlock()
            return []
        }
        processStarted = true
        let staleRecords = active.filter {
            $0.value.processSessionID != processSessionID
        }
        for spanID in staleRecords.keys {
            active[spanID] = nil
        }
        let scheduleActiveWrite = markActiveDirtyLocked()
        lock.unlock()

        var recovered: [DiagnosticRecoveredOperation] = []
        var pendingEvents: [DiagnosticEvent] = []
        for (_, record) in staleRecords {
            recovered.append(DiagnosticRecoveredOperation(
                span: record.span,
                previousProcessSessionID: record.processSessionID,
                lastCheckpointAt: record.lastCheckpointAt,
                lastCheckpoint: record.lastCheckpoint,
                attributes: record.attributes))
            var incidentAttributes = record.attributes
            incidentAttributes["previous_process_session_id"] =
                record.processSessionID.uuidString.lowercased()
            incidentAttributes["last_checkpoint_at"] =
                Self.iso8601(record.lastCheckpointAt)
            incidentAttributes["age_seconds"] =
                String(Int(max(0, launchedAt.timeIntervalSince(record.lastCheckpointAt))))
            if let checkpoint = record.lastCheckpoint {
                incidentAttributes["last_checkpoint"] = checkpoint
            }
            pendingEvents.append(makeEvent(
                operation: record.span.operation,
                kind: .recoveredIncomplete,
                context: record.span.context,
                status: .failed,
                name: "previous_process_ended_without_terminal_event",
                attributes: resourceEnriched(incidentAttributes),
                at: launchedAt,
                monotonicNanoseconds: monotonic))
        }
        pendingEvents.append(makeEvent(
            operation: "process",
            kind: .processLaunched,
            name: "launch",
            attributes: resourceEnriched(attributes),
            at: launchedAt,
            monotonicNanoseconds: monotonic))

        for event in pendingEvents {
            logEvent(event)
        }
        let eventsToPersist = pendingEvents
        ioQueue.async {
            for event in eventsToPersist {
                self.appendEventOnIOQueue(event)
            }
            if scheduleActiveWrite {
                self.flushActiveRecordsOnIOQueue()
            }
        }
        return recovered.sorted { $0.lastCheckpointAt < $1.lastCheckpointAt }
    }

    @discardableResult
    public func startSpan(
        _ operation: String,
        parent: DiagnosticTraceContext? = nil,
        attributes: [String: String] = [:]
    ) -> DiagnosticSpan {
        let at = now()
        let monotonic = currentMonotonicNanoseconds()
        let context = parent?.child() ?? DiagnosticTraceContext()
        let span = DiagnosticSpan(operation: operation, context: context, startedAt: at)
        let cleanAttributes = Self.sanitized(attributes)
        let signpostID = OSSignpostID(log: Self.signpostLog)

        lock.lock()
        active[context.spanID] = ActiveSpanRecord(
            span: span,
            processSessionID: processSessionID,
            lastCheckpointAt: at,
            lastCheckpoint: "started",
            attributes: cleanAttributes)
        signpostIDs[context.spanID] = signpostID
        let scheduleActiveWrite = markActiveDirtyLocked()
        lock.unlock()

        let event = makeEvent(
            operation: operation,
            kind: .spanStarted,
            context: context,
            name: "started",
            attributes: resourceEnriched(cleanAttributes),
            at: at,
            monotonicNanoseconds: monotonic)
        logEvent(event)
        enqueuePersist(event: event, flushActive: scheduleActiveWrite)

        os_signpost(
            .begin,
            log: Self.signpostLog,
            name: "DiagnosticOperation",
            signpostID: signpostID,
            "operation=%{public}@ trace=%{public}@",
            operation as NSString,
            context.traceID as NSString)
        return span
    }

    public func checkpoint(
        _ span: DiagnosticSpan,
        _ name: String,
        attributes: [String: String] = [:]
    ) {
        let at = now()
        let monotonic = currentMonotonicNanoseconds()
        let cleanAttributes = Self.sanitized(attributes)
        let limitedName = Self.limited(name, to: 160)

        lock.lock()
        guard var record = active[span.context.spanID] else {
            lock.unlock()
            return
        }
        record.lastCheckpointAt = at
        record.lastCheckpoint = limitedName
        record.attributes.merge(cleanAttributes) { _, new in new }
        active[span.context.spanID] = record
        let signpostID = signpostIDs[span.context.spanID]
        let scheduleActiveWrite = markActiveDirtyLocked()
        lock.unlock()

        let event = makeEvent(
            operation: span.operation,
            kind: .checkpoint,
            context: span.context,
            name: name,
            attributes: resourceEnriched(cleanAttributes),
            at: at,
            monotonicNanoseconds: monotonic)
        logEvent(event)
        enqueuePersist(event: event, flushActive: scheduleActiveWrite)

        if let signpostID {
            os_signpost(
                .event,
                log: Self.signpostLog,
                name: "DiagnosticCheckpoint",
                signpostID: signpostID,
                "operation=%{public}@ checkpoint=%{public}@",
                span.operation as NSString,
                name as NSString)
        }
    }

    public func finish(
        _ span: DiagnosticSpan,
        status: DiagnosticSpanStatus,
        reason: String,
        attributes: [String: String] = [:]
    ) {
        let at = now()
        let monotonic = currentMonotonicNanoseconds()
        var finalAttributes = Self.sanitized(attributes)
        finalAttributes["duration_ms"] =
            String(Int(max(0, at.timeIntervalSince(span.startedAt)) * 1_000))

        lock.lock()
        let existed = active.removeValue(forKey: span.context.spanID) != nil
        let scheduleActiveWrite = existed ? markActiveDirtyLocked() : false
        let signpostID = signpostIDs.removeValue(forKey: span.context.spanID)
        lock.unlock()

        if existed {
            let event = makeEvent(
                operation: span.operation,
                kind: .spanEnded,
                context: span.context,
                status: status,
                name: reason,
                attributes: finalAttributes,
                at: at,
                monotonicNanoseconds: monotonic)
            logEvent(event)
            enqueuePersist(event: event, flushActive: scheduleActiveWrite)
        }

        if let signpostID {
            os_signpost(
                .end,
                log: Self.signpostLog,
                name: "DiagnosticOperation",
                signpostID: signpostID,
                "operation=%{public}@ status=%{public}@ reason=%{public}@",
                span.operation as NSString,
                status.rawValue as NSString,
                reason as NSString)
        }
    }

    public func record(
        operation: String,
        parent: DiagnosticTraceContext? = nil,
        name: String,
        attributes: [String: String] = [:]
    ) {
        let at = now()
        let monotonic = currentMonotonicNanoseconds()
        let event = makeEvent(
            operation: operation,
            kind: .event,
            context: parent,
            name: name,
            attributes: Self.sanitized(attributes),
            at: at,
            monotonicNanoseconds: monotonic)
        logEvent(event)
        enqueuePersist(event: event, flushActive: false)
    }

    public func readEvents() -> [DiagnosticEvent] {
        let data: Data = ioQueue.sync {
            flushActiveRecordsOnIOQueue()
            return (try? Data(contentsOf: journalURL)) ?? Data()
        }
        let decoder = Self.makeDecoder()
        return data.split(separator: 0x0A).compactMap {
            try? decoder.decode(DiagnosticEvent.self, from: Data($0))
        }
    }

    public func readExportText(additionalFiles: [URL] = []) -> String {
        let (local, peers): (String, [(String, String)]) = ioQueue.sync {
            flushActiveRecordsOnIOQueue()
            let local = (try? String(contentsOf: journalURL, encoding: .utf8)) ?? ""
            let peers = ((try? FileManager.default.contentsOfDirectory(
                at: peersDirectory,
                includingPropertiesForKeys: nil)) ?? [])
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
                .compactMap { url -> (String, String)? in
                    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                    return (url.lastPathComponent, text)
                }
            return (local, peers)
        }

        var sections = ["# Banana diagnostics — local\n\(local)"]
        sections += peers.map { "# Peer diagnostics — \($0.0)\n\($0.1)" }
        sections += additionalFiles.compactMap { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return "# Additional log — \(url.lastPathComponent)\n\(text)"
        }
        return sections.joined(separator: "\n")
    }

    public func exportSnapshot(additionalFiles: [URL] = []) -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "banana-diagnostics-\(UUID().uuidString.lowercased()).txt")
        guard let data = readExportText(additionalFiles: additionalFiles).data(using: .utf8),
              (try? data.write(to: url, options: .atomic)) != nil
        else { return nil }
        return url
    }

    public func ingestPeerSnapshot(fileURL: URL, source: String) throws {
        var data = try Data(contentsOf: fileURL)
        if data.count > maxBytes {
            data = Data(data.suffix(maxBytes))
            if let newline = data.firstIndex(of: 0x0A) {
                data = Data(data[data.index(after: newline)...])
            }
        }
        let safeSource = source.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let destination = peersDirectory.appending(
            path: "\(String(safeSource))-\(Int(now().timeIntervalSince1970))-\(UUID().uuidString.lowercased()).ndjson")

        try ioQueue.sync {
            flushActiveRecordsOnIOQueue()
            try data.write(to: destination, options: .atomic)
            let peerFiles = ((try? FileManager.default.contentsOfDirectory(
                at: peersDirectory,
                includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .sorted {
                    let left = (try? $0.resourceValues(forKeys: [.contentModificationDateKey])
                        .contentModificationDate) ?? .distantPast
                    let right = (try? $1.resourceValues(forKeys: [.contentModificationDateKey])
                        .contentModificationDate) ?? .distantPast
                    return left > right
                }
            for stale in peerFiles.dropFirst(10) {
                try? FileManager.default.removeItem(at: stale)
            }
        }
    }

    public func clearEvents() {
        ioQueue.sync {
            flushActiveRecordsOnIOQueue()
            closeJournalHandleOnIOQueue()
            try? Data().write(to: journalURL, options: .atomic)
            currentBytes = 0
            for peer in (try? FileManager.default.contentsOfDirectory(
                at: peersDirectory,
                includingPropertiesForKeys: nil)) ?? [] {
                try? FileManager.default.removeItem(at: peer)
            }
        }
    }

    public static func resourceAttributes() -> [String: String] {
        var attributes: [String: String] = [
            "thermal_state": thermalStateName(ProcessInfo.processInfo.thermalState),
            "low_power_mode": ProcessInfo.processInfo.isLowPowerModeEnabled ? "true" : "false",
        ]
        if let bytes = residentMemoryBytes() {
            attributes["memory_bytes"] = String(bytes)
        }
        return attributes
    }

    internal func debugActiveWriteCount() -> Int {
        ioQueue.sync { activeWriteCount }
    }

    internal func enqueueIOBarrierForTesting(_ work: @escaping @Sendable () -> Void) {
        ioQueue.async(execute: work)
    }

    private func currentMonotonicNanoseconds() -> UInt64 {
        UInt64(max(0, uptime()) * 1_000_000_000)
    }

    private func markActiveDirtyLocked() -> Bool {
        activeDirty = true
        guard !activeWritePending else { return false }
        activeWritePending = true
        return true
    }

    private func makeEvent(
        operation: String,
        kind: DiagnosticEventKind,
        context: DiagnosticTraceContext? = nil,
        status: DiagnosticSpanStatus? = nil,
        name: String? = nil,
        attributes: [String: String],
        at: Date,
        monotonicNanoseconds: UInt64
    ) -> DiagnosticEvent {
        DiagnosticEvent(
            processSessionID: processSessionID,
            wallTime: at,
            monotonicNanoseconds: monotonicNanoseconds,
            platform: Self.platformName,
            operation: Self.limited(operation, to: 120),
            kind: kind,
            context: context,
            status: status,
            name: name.map { Self.limited($0, to: 160) },
            attributes: Self.sanitized(attributes))
    }

    private func logEvent(_ event: DiagnosticEvent) {
        Self.logger.notice(
            "\(event.operation, privacy: .public) \(event.kind.rawValue, privacy: .public) \(event.name ?? "", privacy: .public) trace=\(event.context?.traceID ?? "-", privacy: .public)")
    }

    private func enqueuePersist(event: DiagnosticEvent, flushActive: Bool) {
        ioQueue.async {
            self.appendEventOnIOQueue(event)
            if flushActive {
                self.flushActiveRecordsOnIOQueue()
            }
        }
    }

    private func appendEventOnIOQueue(_ event: DiagnosticEvent) {
        guard var line = try? encoder.encode(event) else { return }
        line.append(0x0A)
        appendDataOnIOQueue(line)
    }

    private func ensureJournalHandleOnIOQueue() -> FileHandle? {
        if let journalHandle {
            return journalHandle
        }
        if !FileManager.default.fileExists(atPath: journalURL.path(percentEncoded: false)) {
            FileManager.default.createFile(atPath: journalURL.path(percentEncoded: false), contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: journalURL) else {
            return nil
        }
        guard let endOffset = try? handle.seekToEnd() else {
            try? handle.close()
            return nil
        }
        currentBytes = Int(endOffset)
        journalHandle = handle
        return handle
    }

    private func closeJournalHandleOnIOQueue() {
        if let handle = journalHandle {
            try? handle.close()
            journalHandle = nil
        }
    }

    private func appendDataOnIOQueue(_ data: Data) {
        for _ in 0..<2 {
            guard let handle = ensureJournalHandleOnIOQueue() else { return }
            do {
                try handle.write(contentsOf: data)
                currentBytes += data.count
                if currentBytes > maxBytes { rotateJournalOnIOQueue() }
                return
            } catch {
                let restored = (try? handle.truncate(atOffset: UInt64(currentBytes))) != nil
                closeJournalHandleOnIOQueue()
                if !restored { return }
            }
        }
    }

    private func rotateJournalOnIOQueue() {
        closeJournalHandleOnIOQueue()
        guard let contents = try? Data(contentsOf: journalURL) else { return }
        let tail = contents.suffix(maxBytes / 2)
        let start = tail.firstIndex(of: 0x0A).map { tail.index(after: $0) } ?? tail.startIndex
        let compacted = Data(tail[start...])
        guard (try? compacted.write(to: journalURL, options: .atomic)) != nil else { return }
        currentBytes = compacted.count
        _ = ensureJournalHandleOnIOQueue()
    }

    private func loadActiveRecords() -> [String: ActiveSpanRecord] {
        let decoder = Self.makeDecoder()
        guard let data = try? Data(contentsOf: activeURL),
              let records = try? decoder.decode([String: ActiveSpanRecord].self, from: data)
        else { return [:] }
        return records
    }

    private func flushActiveRecordsOnIOQueue() {
        lock.lock()
        activeWritePending = false
        guard activeDirty else {
            lock.unlock()
            return
        }
        activeDirty = false
        let snapshot = active
        lock.unlock()

        do {
            let data = try encoder.encode(snapshot)
            try data.write(to: activeURL, options: .atomic)
            activeWriteCount += 1
        } catch {
            lock.lock()
            activeDirty = true
            lock.unlock()
        }
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func resourceEnriched(_ attributes: [String: String]) -> [String: String] {
        var result = Self.resourceAttributes()
        result.merge(Self.sanitized(attributes)) { _, new in new }
        return result
    }

    private func prepareDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = url
        try? mutableURL.setResourceValues(resourceValues)
        #if os(iOS) || os(watchOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path(percentEncoded: false))
        #endif
    }

    private static func defaultDirectory() -> URL {
        let root = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let app = Bundle.main.bundleIdentifier ?? "Banana"
        return root.appending(path: app, directoryHint: .isDirectory)
            .appending(path: "Diagnostics", directoryHint: .isDirectory)
    }

    private static func sanitized(_ attributes: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in attributes.sorted(by: { $0.key < $1.key }).prefix(40) {
            result[limited(key, to: 80)] = limited(value, to: 512)
        }
        return result
    }

    private static func limited(_ value: String, to count: Int) -> String {
        value.count <= count ? value : String(value.prefix(count))
    }

    private static func iso8601(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private static var platformName: String {
        #if os(watchOS)
        "watchOS"
        #elseif os(iOS)
        "iOS"
        #elseif os(macOS)
        "macOS"
        #else
        "unknown"
        #endif
    }

    private static func thermalStateName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    private static func residentMemoryBytes() -> UInt64? {
        #if canImport(Darwin)
        var info = mach_task_basic_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(
                    mach_task_self_,
                    task_flavor_t(MACH_TASK_BASIC_INFO),
                    $0,
                    &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(info.resident_size) : nil
        #else
        return nil
        #endif
    }
}

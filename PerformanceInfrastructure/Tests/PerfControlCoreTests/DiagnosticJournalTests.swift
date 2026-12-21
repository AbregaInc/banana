import Foundation
import Testing
@testable import PerformanceContracts

@Test func traceparentRoundTripsAndChildrenRetainTraceIdentity() throws {
    let root = DiagnosticTraceContext()
    let decoded = try #require(DiagnosticTraceContext(traceparent: root.traceparent))
    #expect(decoded.traceID == root.traceID)
    #expect(decoded.spanID == root.spanID)

    let child = decoded.child()
    #expect(child.traceID == root.traceID)
    #expect(child.parentSpanID == root.spanID)
    #expect(child.spanID != root.spanID)
}

@Test func malformedTraceparentsAreRejected() {
    #expect(DiagnosticTraceContext(traceparent: "not-a-trace") == nil)
    #expect(DiagnosticTraceContext(
        traceparent: "00-00000000000000000000000000000000-0000000000000000-01") == nil)
    #expect(DiagnosticTraceContext(
        traceparent: "00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-bbbbbbbbbbbbbbbb-01-extra") == nil)
}

@Test func unfinishedSpanIsRecoveredByTheNextProcess() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let firstProcess = UUID()
    let secondProcess = UUID()
    let startedAt = Date(timeIntervalSince1970: 1_000)

    let first = DiagnosticJournal(
        directory: directory,
        processSessionID: firstProcess,
        now: { startedAt },
        uptime: { 10 })
    _ = first.startProcessSession()
    let span = first.startSpan("workout.capture", attributes: ["session_id": "test"])
    first.checkpoint(span, "samples_persisted", attributes: ["sample_count": "42"])
    first.flush()

    let relaunched = DiagnosticJournal(
        directory: directory,
        processSessionID: secondProcess,
        now: { startedAt.addingTimeInterval(60) },
        uptime: { 1 })
    let recovered = relaunched.startProcessSession()

    #expect(recovered.count == 1)
    #expect(recovered.first?.span.operation == "workout.capture")
    #expect(recovered.first?.previousProcessSessionID == firstProcess)
    #expect(recovered.first?.lastCheckpoint == "samples_persisted")
    #expect(recovered.first?.attributes["sample_count"] == "42")
    #expect(relaunched.readEvents().contains {
        $0.kind == .recoveredIncomplete
            && $0.context?.traceID == span.context.traceID
            && $0.name == "previous_process_ended_without_terminal_event"
    })
}

@Test func flushRetriesAnActiveSnapshotAfterStorageRecovers() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = DiagnosticJournal(directory: directory)
    let blocked = directory.appending(path: "active-spans.json")
    try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
    let span = journal.startSpan("recovery")
    journal.checkpoint(span, "latest")
    journal.flush()
    try FileManager.default.removeItem(at: blocked)
    journal.flush()
    let next = DiagnosticJournal(directory: directory)
    let recovered = next.startProcessSession()
    #expect(recovered.map(\.lastCheckpoint) == ["latest"])
    next.flush()
}

@Test func completedSpanDoesNotBecomeAnIncident() {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let clock = Date(timeIntervalSince1970: 2_000)

    let first = DiagnosticJournal(
        directory: directory,
        processSessionID: UUID(),
        now: { clock },
        uptime: { 10 })
    _ = first.startProcessSession()
    let span = first.startSpan("voiceNote.capture")
    first.finish(span, status: .succeeded, reason: "validated_audio")
    first.flush()

    let second = DiagnosticJournal(
        directory: directory,
        processSessionID: UUID(),
        now: { clock.addingTimeInterval(30) },
        uptime: { 1 })
    #expect(second.startProcessSession().isEmpty)
}

@Test func journalRotationStaysBoundedAndKeepsValidEvents() {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = DiagnosticJournal(
        directory: directory,
        maxBytes: 2_048,
        processSessionID: UUID(),
        now: { Date(timeIntervalSince1970: 3_000) },
        uptime: { 1 })
    _ = journal.startProcessSession()

    for index in 0..<100 {
        journal.record(
            operation: "rotation.test",
            name: "event-\(index)",
            attributes: ["payload": String(repeating: "x", count: 100)])
    }
    journal.flush()

    let size = (try? FileManager.default.attributesOfItem(
        atPath: journal.journalURL.path(percentEncoded: false))[.size] as? Int) ?? .max
    #expect(size <= 2_048)
    #expect(!journal.readEvents().isEmpty)
}

@Test func tracingCallsNeverBlockOnIOQueue() {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = DiagnosticJournal(
        directory: directory,
        processSessionID: UUID(),
        now: { Date(timeIntervalSince1970: 4_000) },
        uptime: { 5 })
    _ = journal.startProcessSession()
    journal.flush()

    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    journal.enqueueIOBarrierForTesting {
        entered.signal()
        _ = release.wait(timeout: .now() + 5)
    }
    defer { release.signal() }
    #expect(entered.wait(timeout: .now() + 2) == .success)

    let clock = ContinuousClock()
    let elapsed = clock.measure {
        let span = journal.startSpan("workout.capture", attributes: ["mode": "running"])
        journal.checkpoint(span, "start_session_init")
        journal.checkpoint(span, "start_activity_requested")
        journal.checkpoint(span, "start_collection_requested")
        journal.checkpoint(span, "start_sensors_requested")
        journal.record(operation: "workout.capture", parent: span.context, name: "sensor_ready")
        journal.finish(span, status: .succeeded, reason: "completed")
    }
    release.signal()

    #expect(elapsed < .milliseconds(500))
    let events = journal.readEvents()
    #expect(events.contains { $0.kind == .spanStarted && $0.operation == "workout.capture" })
    #expect(events.filter { $0.kind == .checkpoint }.count == 4)
    #expect(events.contains { $0.kind == .event && $0.name == "sensor_ready" })
    #expect(events.contains { $0.kind == .spanEnded && $0.status == .succeeded })
}

@Test func activeSpanBurstCoalescesDiskRewrites() {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let firstProcess = UUID()
    let startedAt = Date(timeIntervalSince1970: 5_000)
    let journal = DiagnosticJournal(
        directory: directory,
        processSessionID: firstProcess,
        now: { startedAt },
        uptime: { 10 })
    _ = journal.startProcessSession()
    journal.flush()
    let writesBefore = journal.debugActiveWriteCount()

    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    journal.enqueueIOBarrierForTesting {
        entered.signal()
        _ = release.wait(timeout: .now() + 5)
    }
    defer { release.signal() }
    #expect(entered.wait(timeout: .now() + 2) == .success)

    let span = journal.startSpan("workout.capture", attributes: ["session_id": "burst"])
    for step in 0..<10 {
        journal.checkpoint(span, "step-\(step)", attributes: ["step": String(step)])
    }
    release.signal()
    journal.flush()

    #expect(journal.debugActiveWriteCount() - writesBefore == 1)

    let relaunched = DiagnosticJournal(
        directory: directory,
        processSessionID: UUID(),
        now: { startedAt.addingTimeInterval(30) },
        uptime: { 1 })
    let recovered = relaunched.startProcessSession()
    #expect(recovered.count == 1)
    #expect(recovered.first?.lastCheckpoint == "step-9")
    #expect(recovered.first?.attributes["step"] == "9")
}

@Test func readExportIngestAndClearDrainQueuedWrites() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = DiagnosticJournal(
        directory: directory,
        processSessionID: UUID(),
        now: { Date(timeIntervalSince1970: 6_000) },
        uptime: { 1 })
    _ = journal.startProcessSession()

    let span = journal.startSpan("voiceNote.capture")
    journal.checkpoint(span, "audio_session_ready")
    journal.finish(span, status: .succeeded, reason: "saved")

    let events = journal.readEvents()
    #expect(events.contains { $0.kind == .spanStarted })
    #expect(events.contains { $0.kind == .checkpoint && $0.name == "audio_session_ready" })
    #expect(events.contains { $0.kind == .spanEnded && $0.name == "saved" })

    journal.record(operation: "export.check", name: "queued_before_export")
    let exportText = journal.readExportText()
    #expect(exportText.contains("queued_before_export"))

    let snapshotURL = try #require(journal.exportSnapshot())
    defer { try? FileManager.default.removeItem(at: snapshotURL) }
    let snapshotText = try String(contentsOf: snapshotURL, encoding: .utf8)
    #expect(snapshotText.contains("queued_before_export"))

    let peerSource = directory.appending(path: "peer-input.ndjson")
    try Data("{\"peer\":\"watch\"}\n".utf8).write(to: peerSource)
    try journal.ingestPeerSnapshot(fileURL: peerSource, source: "watch")
    #expect(journal.readExportText().contains("{\"peer\":\"watch\"}"))

    journal.clearEvents()
    #expect(journal.readEvents().isEmpty)

    journal.record(operation: "post.clear", name: "reopened_handle")
    let postClearEvents = journal.readEvents()
    #expect(postClearEvents.count == 1)
    #expect(postClearEvents.first?.name == "reopened_handle")
}

@Test func concurrentWritesAndRotationBenchmarkReducesCallerLatency() async throws {
    let maxBytes = 512 * 1024
    let payload = String(repeating: "a", count: 500)
    let backgroundWriters = 4
    let eventsPerWriter = 300
    let startupBursts = 20

    let syncDirectory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: syncDirectory) }
    let legacyWriter = SynchronousLegacyJournalWriter(directory: syncDirectory, maxBytes: maxBytes)

    let asyncDirectory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: asyncDirectory) }
    let journal = DiagnosticJournal(
        directory: asyncDirectory,
        maxBytes: maxBytes,
        processSessionID: UUID(),
        now: { Date(timeIntervalSince1970: 7_000) },
        uptime: { 1 })
    _ = journal.startProcessSession()
    journal.flush()

    let clock = ContinuousClock()

    let syncCallerDuration = await withTaskGroup(of: Duration?.self) { group in
        for writerIndex in 0..<backgroundWriters {
            group.addTask {
                for eventIndex in 0..<eventsPerWriter {
                    legacyWriter.record(
                        operation: "bg.sync.\(writerIndex)",
                        name: "event-\(eventIndex)",
                        payload: payload)
                }
                return nil
            }
        }
        group.addTask {
            clock.measure {
                for burst in 0..<startupBursts {
                    let id = legacyWriter.startSpan("workout.capture.\(burst)")
                    legacyWriter.checkpoint(id, "start_session_init")
                    legacyWriter.checkpoint(id, "start_activity_requested")
                    legacyWriter.checkpoint(id, "start_collection_requested")
                    legacyWriter.checkpoint(id, "start_sensors_requested")
                    legacyWriter.finish(id, reason: "completed")
                }
            }
        }
        var measured = Duration.zero
        for await value in group {
            if let value { measured = value }
        }
        return measured
    }

    let asyncCallerDuration = await withTaskGroup(of: Duration?.self) { group in
        for writerIndex in 0..<backgroundWriters {
            group.addTask {
                for eventIndex in 0..<eventsPerWriter {
                    journal.record(
                        operation: "bg.async.\(writerIndex)",
                        name: "event-\(eventIndex)",
                        attributes: ["payload": payload])
                }
                return nil
            }
        }
        group.addTask {
            clock.measure {
                for burst in 0..<startupBursts {
                    let span = journal.startSpan("workout.capture.\(burst)")
                    journal.checkpoint(span, "start_session_init")
                    journal.checkpoint(span, "start_activity_requested")
                    journal.checkpoint(span, "start_collection_requested")
                    journal.checkpoint(span, "start_sensors_requested")
                    journal.finish(span, status: .succeeded, reason: "completed")
                }
            }
        }
        var measured = Duration.zero
        for await value in group {
            if let value { measured = value }
        }
        return measured
    }

    journal.flush()
    let size = (try? FileManager.default.attributesOfItem(
        atPath: journal.journalURL.path(percentEncoded: false))[.size] as? Int) ?? .max
    #expect(size <= maxBytes)
    #expect(!journal.readEvents().isEmpty)
    #expect(asyncCallerDuration < syncCallerDuration)
}

private final class SynchronousLegacyJournalWriter: @unchecked Sendable {
    private let journalURL: URL
    private let activeURL: URL
    private let maxBytes: Int
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private var active: [String: String] = [:]

    init(directory: URL, maxBytes: Int) {
        self.journalURL = directory.appending(path: "events.ndjson")
        self.activeURL = directory.appending(path: "active-spans.json")
        self.maxBytes = maxBytes
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: journalURL.path(percentEncoded: false), contents: nil)
    }

    func startSpan(_ operation: String) -> String {
        let id = UUID().uuidString
        lock.lock()
        active[id] = operation
        saveActiveLocked()
        appendLocked(["op": operation, "kind": "spanStarted", "id": id])
        lock.unlock()
        return id
    }

    func checkpoint(_ id: String, _ name: String) {
        lock.lock()
        active[id] = name
        saveActiveLocked()
        appendLocked(["op": "workout.capture", "kind": "checkpoint", "name": name, "id": id])
        lock.unlock()
    }

    func finish(_ id: String, reason: String) {
        lock.lock()
        active.removeValue(forKey: id)
        saveActiveLocked()
        appendLocked(["op": "workout.capture", "kind": "spanEnded", "name": reason, "id": id])
        lock.unlock()
    }

    func record(operation: String, name: String, payload: String) {
        lock.lock()
        appendLocked(["op": operation, "kind": "event", "name": name, "payload": payload])
        lock.unlock()
    }

    private func saveActiveLocked() {
        guard let data = try? encoder.encode(active) else { return }
        try? data.write(to: activeURL, options: .atomic)
    }

    private func appendLocked(_ fields: [String: String]) {
        guard var data = try? encoder.encode(fields) else { return }
        data.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: journalURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: journalURL)
        }
        guard let size = try? FileManager.default.attributesOfItem(
            atPath: journalURL.path(percentEncoded: false))[.size] as? Int,
              size > maxBytes,
              let contents = try? Data(contentsOf: journalURL)
        else { return }
        let tail = contents.suffix(maxBytes / 2)
        let start = tail.firstIndex(of: 0x0A).map { tail.index(after: $0) } ?? tail.startIndex
        try? Data(tail[start...]).write(to: journalURL, options: .atomic)
    }
}

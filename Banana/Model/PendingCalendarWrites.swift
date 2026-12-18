import Foundation
import os

struct PendingCalendarWrite: Codable, Identifiable, Sendable {
    typealias State = PendingWriteState

    var id: UUID = UUID()
    var input: CalendarEventInput
    var calendarID: String?
    var createdAt: Date
    var state: State = .writing
    var remoteID: String?
    var lastError: String?
    var attempts: Int = 0
    var retryAt: Date?
    var status: String?

    var isFailed: Bool { state == .failed }

    var providerEventID: String? {
        (input.assistantOperationID ?? input.googleMeetRequestID ?? input.clientOperationID)
            .map { $0.uuidString.lowercased().replacingOccurrences(of: "-", with: "") }
    }
}

@MainActor
final class PendingCalendarWriteStore: ObservableObject {
    struct Writer {
        var write: (PendingCalendarWrite) async throws -> (remoteID: String, calendarInfoID: String)
        var outcome: (Error) -> PendingChangeResult
        var status: (Error) -> String = { _ in "error" }
        var written: (PendingCalendarWrite, String, String) -> Void = { _, _, _ in }
        var changed: () -> Void = {}
        var journal: (CalendarWriteJournal.Line) -> Void = { _ in }
    }

    @Published private(set) var pending: [PendingCalendarWrite] = []

    static let auditLocalWriteFailureEnabled: Bool = {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--stress-days") && arguments.contains("--calendar-fail-local-write")
        #else
        return false
        #endif
    }()

    private let log = Logger(subsystem: "com.boris.banana", category: "pending-events")
    private let url: URL
    private let assistantReceiptsURL: URL
    private var assistantReceipts: [UUID] = []
    private var mustRefuseSaves = false
    private var writer: Writer?
    private var sending: Set<UUID> = []
    private var draining: Task<Void, Never>?
    private var wake: Task<Void, Never>?
    private let clock: () -> Date
    private let jitter: () -> Double

    init(directory: URL = AppSupport.directory, now: Date = Date(), clock: @escaping () -> Date = Date.init,
         jitter: @escaping () -> Double = RetryPause.jitter) {
        self.clock = clock
        self.jitter = jitter
        self.url = directory.appendingPathComponent("pending-calendar-writes.json")
        assistantReceiptsURL = directory.appendingPathComponent("assistant-calendar-receipts.json")
        if let data = try? Data(contentsOf: assistantReceiptsURL),
           let receipts = try? JSONDecoder().decode([UUID].self, from: data) {
            assistantReceipts = Array(receipts.suffix(128))
        }
        load(now: now)
        for entry in pending where entry.state == .awaitingReadBack {
            recordAssistantReceipt(for: entry)
        }
    }

    private func load(now: Date) {
        switch SnapshotLoader.load(from: url, as: [PendingCalendarWrite].self, now: now) {
        case .empty:
            pending = []
        case .loaded(let stored):
            pending = stored.map { entry in
                let recoveredState: PendingWriteState
                if let operation = entry.input.assistantOperationID, hasAssistantReceipt(operation) {
                    recoveredState = .awaitingReadBack
                } else {
                    recoveredState = PendingCalendarWriteRules.stateAfterRelaunch(
                        state: entry.state, retriesSafely: entry.providerEventID != nil)
                }
                var recovered = entry
                recovered.retryAt = nil
                if PendingCalendarWriteRules.requeuesStoredFailure(
                    state: recoveredState, status: entry.status, lastError: entry.lastError,
                    retriesSafely: entry.providerEventID != nil, isTemporary: CalendarWriteOutcome.isTemporary(stored:)) {
                    recovered.state = .writing
                    recovered.status = PendingCalendarWriteRules.requeued
                    recovered.lastError = nil
                    return recovered
                }
                guard recoveredState != entry.state else { return recovered }
                recovered.state = recoveredState
                recovered.lastError = recoveredState == .failed ? CalendarWriteOutcome.interrupted : nil
                return recovered
            }
            let requeued = pending.filter { $0.state == .writing && $0.status == PendingCalendarWriteRules.requeued }
            if !requeued.isEmpty {
                save()
                log.notice("[pending-events] requeued \(requeued.count, privacy: .public) failed event(s) that can retry")
            }
            if !pending.isEmpty {
                log.notice("[pending-events] restored \(self.pending.count, privacy: .public) unconfirmed event(s)")
            }
        case .corrupt(let error, let quarantinedTo):
            pending = []
            if let quarantinedTo {
                log.error("""
                    [pending-events] could not decode \(self.url.lastPathComponent, privacy: .public) \
                    (\(String(describing: error), privacy: .public)); original preserved at \
                    \(quarantinedTo.lastPathComponent, privacy: .public)
                    """)
            } else {
                mustRefuseSaves = true
                log.error("[pending-events] unreadable and could not be quarantined; refusing to save over it")
            }
        }
    }

    private func persist(_ entries: [PendingCalendarWrite]) throws {
        if Self.auditLocalWriteFailureEnabled { throw CocoaError(.fileWriteOutOfSpace) }
        guard !mustRefuseSaves else {
            throw CalendarEventCreationError.saveFailed(
                "The existing pending-event file could not be recovered. Your draft has not been saved.")
        }
        try JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }

    private func save() {
        do {
            try persist(pending)
        } catch {
            log.error("[pending-events] save failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func enqueue(input: CalendarEventInput, calendarID: String?, now: Date = Date()) throws -> UUID {
        var entry = PendingCalendarWrite(input: input, calendarID: calendarID, createdAt: now)
        if entry.input.clientOperationID == nil { entry.input.clientOperationID = entry.id }
        let next = pending + [entry]
        try persist(next)
        pending = next
        log.notice("[pending-events] enqueued; count=\(self.pending.count, privacy: .public)")
        writer?.journal(line(.saved, entry))
        return entry.id
    }

    func start(_ writer: Writer) {
        self.writer = writer
        resume()
    }

    func resume() {
        guard writer != nil, draining == nil else { return }
        draining = Task { [weak self] in
            await self?.drainDue()
            self?.draining = nil
            self?.scheduleWake()
        }
    }

    func drain() async {
        resume()
        await draining?.value
    }

    func retry(_ id: UUID) {
        guard entry(id)?.state == .failed else { return resume() }
        markRetrying(id)
        resume()
    }

    private func isDue(_ entry: PendingCalendarWrite) -> Bool {
        entry.state == .writing && !sending.contains(entry.id) && (entry.retryAt ?? .distantPast) <= clock()
    }

    private func drainDue() async {
        var tried: Set<UUID> = []
        while let writer, let next = pending.first(where: { isDue($0) && !tried.contains($0.id) }) {
            tried.insert(next.id)
            sending.insert(next.id)
            writer.journal(line(.sending, next))
            do {
                let created = try await writer.write(next)
                sending.remove(next.id)
                guard entry(next.id) != nil else { continue }
                markWritten(next.id, remoteID: created.remoteID)
                writer.journal(line(.sent, next, status: "ok"))
                writer.written(next, created.remoteID, created.calendarInfoID)
            } catch {
                sending.remove(next.id)
                guard entry(next.id) != nil else { continue }
                settle(next.id, after: error, writer: writer)
            }
            writer.changed()
        }
    }

    private func settle(_ id: UUID, after error: Error, writer: Writer) {
        let status = writer.status(error)
        let verdict = writer.outcome(error)
        guard verdict.waitsToRetry else {
            markFailed(id, error: error, status: status)
            if let failed = entry(id) { writer.journal(line(.failed, failed, status: status)) }
            return
        }
        update(id) {
            $0.attempts += 1
            $0.lastError = error.localizedDescription
            $0.retryAt = clock().addingTimeInterval(verdict.retryDelay(streak: $0.attempts, jitter: jitter()))
        }
        if let waiting = entry(id) { writer.journal(line(.retry, waiting, status: status, next: waiting.retryAt)) }
    }

    private func scheduleWake() {
        wake?.cancel()
        guard let soonest = pending.filter({ $0.state == .writing }).compactMap(\.retryAt).min() else { return }
        let delay = max(0, soonest.timeIntervalSince(clock()))
        wake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.resume()
        }
    }

    private func line(_ phase: CalendarWriteJournal.Phase, _ entry: PendingCalendarWrite,
                      status: String? = nil, next: Date? = nil) -> CalendarWriteJournal.Line {
        CalendarWriteJournal.line(phase, kind: "create", operation: entry.id, event: entry.providerEventID,
                                  status: status, next: next, now: clock())
    }

    func markWritten(_ id: UUID, remoteID: String?) {
        if let entry = entry(id) { recordAssistantReceipt(for: entry) }
        update(id) {
            $0.state = .awaitingReadBack
            $0.remoteID = remoteID
            $0.lastError = nil
        }
    }

    func hasAssistantReceipt(_ operation: UUID) -> Bool {
        assistantReceipts.contains(operation)
    }

    private func recordAssistantReceipt(for entry: PendingCalendarWrite) {
        guard let operation = entry.input.assistantOperationID,
              !assistantReceipts.contains(operation) else { return }
        assistantReceipts = Array((assistantReceipts + [operation]).suffix(128))
        do {
            try JSONEncoder().encode(assistantReceipts).write(to: assistantReceiptsURL, options: .atomic)
        } catch {
            log.error("[pending-events] assistant receipt save failed")
        }
    }

    func markFailed(_ id: UUID, error: Error, status: String = "error") {
        log.notice("[pending-events] write failed: \(error.localizedDescription, privacy: .public)")
        update(id) {
            $0.state = .failed
            $0.lastError = error.localizedDescription
            $0.status = status
            $0.attempts += 1
        }
    }

    func markRetrying(_ id: UUID, now: Date = Date()) {
        update(id) {
            $0.state = .writing
            $0.createdAt = now
            $0.lastError = nil
            $0.retryAt = nil
        }
    }

    func discard(_ id: UUID) {
        pending.removeAll { $0.id == id }
        save()
    }

    func entry(_ id: UUID) -> PendingCalendarWrite? { pending.first { $0.id == id } }

    var hasAwaitingReadBack: Bool { pending.contains { $0.state == .awaitingReadBack } }

    private func update(_ id: UUID, _ change: (inout PendingCalendarWrite) -> Void) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        change(&pending[index])
        save()
    }

    @discardableResult
    func reconcile(confirmedRemoteIDs: Set<String>,
                   confirmedSignatures: Set<String>,
                   coveredRange: (start: Date, end: Date)? = nil,
                   coveredCalendarIDs: Set<String>? = nil,
                   readWasComplete: Bool = true,
                   now: Date = Date()) -> Bool {
        guard !pending.isEmpty else { return false }
        let before = pending.count
        var expandedIDs = confirmedRemoteIDs
        for id in confirmedRemoteIDs {
            if let master = GoogleCalendarIDs.recurringMasterEventInfoID(from: id) {
                expandedIDs.insert(master)
            }
        }
        pending.removeAll { entry in
            let expired = PendingCalendarWriteRules.shouldExpire(
                state: entry.state,
                createdAt: entry.createdAt,
                eventStart: entry.input.start,
                calendarID: entry.calendarID,
                coveredRange: coveredRange,
                coveredCalendarIDs: coveredCalendarIDs,
                readWasComplete: readWasComplete,
                now: now)
            if expired {
                log.notice("[pending-events] giving up on \(entry.input.title, privacy: .public): never seen on a calendar read")
            }
            return expired
        }
        pending.removeAll { entry in
            PendingCalendarWriteRules.shouldRetire(
                state: entry.state,
                remoteID: entry.remoteID,
                signature: Self.signature(title: entry.input.title, start: entry.input.start),
                confirmedRemoteIDs: expandedIDs,
                confirmedSignatures: confirmedSignatures)
        }
        if pending.count != before {
            save()
            return true
        }
        return false
    }

    static func signature(title: String, start: Date) -> String {
        PendingCalendarWriteRules.signature(title: title, start: start)
    }
}

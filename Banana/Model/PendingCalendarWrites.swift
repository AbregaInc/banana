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

    var isFailed: Bool { state == .failed }
}

@MainActor
final class PendingCalendarWriteStore: ObservableObject {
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

    init(directory: URL = AppSupport.directory, now: Date = Date()) {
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
                    recoveredState = PendingCalendarWriteRules.stateAfterRelaunch(state: entry.state)
                }
                guard recoveredState != entry.state else { return entry }
                var recovered = entry
                recovered.state = recoveredState
                recovered.lastError = recoveredState == .failed ? "Interrupted before it finished saving." : nil
                return recovered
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
        return entry.id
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

    func markFailed(_ id: UUID, error: Error) {
        log.notice("[pending-events] write failed: \(error.localizedDescription, privacy: .public)")
        update(id) {
            $0.state = .failed
            $0.lastError = error.localizedDescription
            $0.attempts += 1
        }
    }

    func markRetrying(_ id: UUID, now: Date = Date()) {
        update(id) {
            $0.state = .writing
            $0.createdAt = now
            $0.lastError = nil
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

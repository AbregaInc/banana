import Foundation
import os

enum PendingChangeState: String, Codable, Sendable {
    case waiting
    case sending
    case failed
}

struct PendingChange<Change: Codable & Sendable & Equatable>: Codable, Identifiable, Sendable, Equatable {
    var id: UUID
    var change: Change
    var createdAt: Date
    var state: PendingChangeState = .waiting
    var attempts = 0
    var retryAt: Date?
    var lastError: String?
    var supersededBy: UUID?

    var isFailed: Bool { state == .failed }
    var isRetrying: Bool { state != .failed && attempts > 0 }

    func isDue(at now: Date) -> Bool {
        state == .waiting && supersededBy == nil && (retryAt ?? .distantPast) <= now
    }
}

enum PendingChangeResult: Sendable, Equatable {
    case done
    case temporary(String)
    case held(String, seconds: TimeInterval)
    case refused(String)

    var waitsToRetry: Bool {
        switch self {
        case .temporary, .held: true
        case .done, .refused: false
        }
    }

    func retryDelay(streak: Int, jitter: Double) -> TimeInterval {
        if case .held(_, let seconds) = self {
            return RetryPause.delay(streak: streak, hint: seconds, jitter: jitter, cap: RetryPause.heldCap)
        }
        return RetryPause.delay(streak: streak, jitter: jitter)
    }
}

enum PendingChangeRules {
    static func afterRelaunch<Change>(_ entry: PendingChange<Change>) -> PendingChange<Change> {
        guard entry.state == .sending else { return entry }
        var restored = entry
        restored.state = .waiting
        restored.attempts += 1
        restored.retryAt = nil
        return restored
    }

    static func after<Change>(_ result: PendingChangeResult, _ entry: PendingChange<Change>,
                              now: Date, jitter: Double) -> PendingChange<Change>? {
        var next = entry
        next.attempts += 1
        switch result {
        case .done:
            return nil
        case .temporary(let message), .held(let message, _):
            next.state = .waiting
            next.lastError = message
            next.retryAt = now.addingTimeInterval(result.retryDelay(streak: next.attempts, jitter: jitter))
        case .refused(let message):
            next.state = .failed
            next.lastError = message
            next.retryAt = nil
        }
        return next
    }

    static func live<Change>(_ entries: [PendingChange<Change>]) -> [PendingChange<Change>] {
        let ids = Set(entries.map(\.id))
        return entries.filter { entry in entry.supersededBy.map { !ids.contains($0) } ?? true }
    }

    static func result(of error: Error, temporary: (Error) -> Bool = isTemporary) -> PendingChangeResult {
        temporary(error) ? .temporary(error.localizedDescription) : .refused(error.localizedDescription)
    }

    static let temporaryURLCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
        .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed, .callIsActive, .cannotLoadFromNetwork,
        .backgroundSessionWasDisconnected, .secureConnectionFailed, .cancelled, .resourceUnavailable,
    ]

    static func isTemporary(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        guard let failure = error as? URLError else { return false }
        return temporaryURLCodes.contains(failure.code)
    }
}

@MainActor
final class PendingChangeQueue<Change: Codable & Sendable & Equatable>: ObservableObject {
    typealias Send = @MainActor (PendingChange<Change>) async -> PendingChangeResult

    @Published private(set) var changes: [PendingChange<Change>] = []
    private(set) var restoreProblem: String?
    var onSettled: (@MainActor (PendingChange<Change>, PendingChangeResult) -> Void)?

    private let url: URL
    private let now: () -> Date
    private let jitter: () -> Double
    private let log = Logger(subsystem: "com.boris.banana", category: "pending-changes")
    private var send: Send?
    private var mustRefuseSaves = false
    private var draining: Task<Void, Never>?
    private var wake: Task<Void, Never>?

    init(file: URL, now: @escaping () -> Date = Date.init, jitter: @escaping () -> Double = RetryPause.jitter) {
        url = file
        self.now = now
        self.jitter = jitter
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        switch SnapshotLoader.load(from: file, as: [PendingChange<Change>].self, now: now()) {
        case .empty:
            changes = []
        case .loaded(let stored):
            changes = PendingChangeRules.live(stored).map {
                var entry = PendingChangeRules.afterRelaunch($0)
                entry.supersededBy = nil
                return entry
            }
        case .corrupt(let error, let quarantinedTo):
            changes = []
            restoreProblem = "Saved changes could not be read."
            if quarantinedTo == nil { mustRefuseSaves = true }
            log.error("[pending-changes] \(file.lastPathComponent, privacy: .public) unreadable: \(String(describing: error), privacy: .public)")
        }
    }

    func start(sending: @escaping Send) {
        send = sending
        resume()
    }

    @discardableResult
    func enqueue(_ change: Change, holdUntil: Date? = nil,
                 replacing supersedes: (Change) -> Bool = { _ in false }) throws -> UUID {
        let entry = PendingChange(id: UUID(), change: change, createdAt: now(), retryAt: holdUntil)
        let next = changes.compactMap { existing -> PendingChange<Change>? in
            guard supersedes(existing.change) else { return existing }
            guard existing.state == .sending else { return nil }
            var replaced = existing
            replaced.supersededBy = entry.id
            return replaced
        } + [entry]
        try persist(next)
        changes = next
        resume()
        return entry.id
    }

    func release(_ id: UUID) {
        update(id) { $0.retryAt = nil }
        resume()
    }

    func retry(_ id: UUID) {
        update(id) {
            guard $0.state != .sending else { return }
            $0.state = .waiting
            $0.retryAt = nil
        }
        resume()
    }

    func discard(_ id: UUID) {
        guard let entry = entry(id), entry.state != .sending else { return }
        save(changes.filter { $0.id != id }.map { existing in
            guard existing.supersededBy == id else { return existing }
            var restored = existing
            restored.supersededBy = nil
            return restored
        })
    }

    func entry(_ id: UUID) -> PendingChange<Change>? { changes.first { $0.id == id } }

    func resume() {
        guard send != nil, draining == nil else { return }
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

    private func drainDue() async {
        while let send, let next = changes.first(where: { $0.isDue(at: now()) }) {
            update(next.id) { $0.state = .sending }
            guard let sending = entry(next.id) else { continue }
            let result = await send(sending)
            guard var current = entry(next.id) else { continue }
            if let replacing = current.supersededBy, entry(replacing) != nil {
                save(changes.filter { $0.id != current.id })
                continue
            }
            current.supersededBy = nil
            let settled = PendingChangeRules.after(result, current, now: now(), jitter: jitter())
            if let settled {
                save(changes.map { $0.id == settled.id ? settled : $0 })
            } else {
                save(changes.filter { $0.id != current.id })
            }
            onSettled?(settled ?? current, result)
        }
    }

    private func scheduleWake() {
        wake?.cancel()
        guard let soonest = changes.filter({ $0.state == .waiting }).compactMap(\.retryAt).min() else { return }
        let delay = max(0, soonest.timeIntervalSince(now()))
        wake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.resume()
        }
    }

    private func update(_ id: UUID, _ change: (inout PendingChange<Change>) -> Void) {
        guard let index = changes.firstIndex(where: { $0.id == id }) else { return }
        var next = changes
        change(&next[index])
        guard next != changes else { return }
        save(next)
    }

    private func save(_ next: [PendingChange<Change>]) {
        changes = next
        do { try persist(next) } catch {
            log.error("[pending-changes] save failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func persist(_ entries: [PendingChange<Change>]) throws {
        guard !mustRefuseSaves else { throw CocoaError(.fileWriteNoPermission) }
        try JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }
}

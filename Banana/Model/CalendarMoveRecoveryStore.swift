import Foundation
import Combine

@MainActor
final class CalendarMoveRecoveryStore: ObservableObject {
    enum Progress: Equatable {
        case saved
        case sending
        case sent
        case retry(status: String, next: Date)
        case failed(status: String)
    }

    enum Feedback: Equatable {
        case sent
        case waiting
        case refused(String)

        init(_ result: PendingChangeResult, message: String) {
            switch result {
            case .done: self = .sent
            case .temporary, .held: self = .waiting
            case .refused: self = .refused(message)
            }
        }

        var error: String? {
            if case .refused(let message) = self { return message }
            return nil
        }
    }

    static let seriesBusy = "This series is still being changed. Try again once it has saved."

    struct Mover {
        var prepare: (CalendarMoveIntent) async throws -> CalendarMoveIntent.PreparedMove
        var apply: (CalendarMoveIntent.PreparedMove) async throws -> Void
        var outcome: (Error) -> PendingChangeResult
        var isStale: (Error) -> Bool
        var status: (Error) -> String = { _ in "error" }
        var landed: (CalendarMoveIntent) async -> Void = { _ in }
        var report: (Progress, CalendarMoveIntent) -> Void = { _, _ in }
    }

    @Published private(set) var pending: [CalendarMoveIntent] = []
    @Published private(set) var active: Set<UUID> = []
    @Published private(set) var errors: [UUID: String] = [:]
    @Published private(set) var unsaved: Set<UUID> = []
    @Published private(set) var refused: Set<UUID> = []
    @Published private(set) var loadError: String?
    private(set) var retryAt: [UUID: Date] = [:]
    private var attempts: [UUID: Int] = [:]
    private let journal: CalendarMoveJournal
    private let initial: Task<[CalendarMoveIntent], Error>
    private var loaded = false
    private var activeEvents: Set<String> = []
    private var mover: Mover?
    private let now: () -> Date
    private let jitter: () -> Double
    private var draining: Task<Void, Never>?
    private var wake: Task<Void, Never>?

    init(directory: URL, now: @escaping () -> Date = Date.init, jitter: @escaping () -> Double = RetryPause.jitter) {
        let journal = CalendarMoveJournal(directory: directory)
        self.journal = journal
        self.now = now
        self.jitter = jitter
        initial = Task { try await journal.pending() }
        Task { [weak self] in
            try? await self?.load()
            self?.resume()
        }
    }

    func load() async throws {
        guard !loaded else { return }
        do {
            let restored = try await initial.value
            guard !loaded else { return }
            pending = restored
            for intent in restored {
                guard let refusal = intent.refusal else { continue }
                refused.insert(intent.id)
                errors[intent.id] = refusal
            }
            loaded = true
            loadError = nil
        } catch {
            loadError = error.localizedDescription
            throw error
        }
    }

    var needingAttention: [CalendarMoveIntent] {
        pending.filter { !active.contains($0.id) || retryAt[$0.id] != nil || refused.contains($0.id) }
    }

    func start(_ mover: Mover) {
        self.mover = mover
        resume()
    }

    func perform(_ requested: CalendarMoveIntent) async -> Feedback {
        guard let mover else { return .refused("Calendar moves aren\u{2019}t ready yet.") }
        return await perform(requested, prepare: mover.prepare, apply: mover.apply, isStale: mover.isStale,
                             outcome: mover.outcome)
    }

    func perform(_ requested: CalendarMoveIntent,
                 prepare: (CalendarMoveIntent) async throws -> CalendarMoveIntent.PreparedMove,
                 apply: (CalendarMoveIntent.PreparedMove) async throws -> Void,
                 isStale: (Error) -> Bool = { _ in false },
                 outcome: (Error) -> PendingChangeResult = { .refused($0.localizedDescription) }) async -> Feedback {
        guard !active.contains(requested.id), activeEvents.insert(requested.eventID).inserted else {
            return .refused("A move for this event is already in progress.")
        }
        active.insert(requested.id)
        defer { active.remove(requested.id); activeEvents.remove(requested.eventID) }
        var intent = requested
        do {
            try await load()
            if let stored = pending.first(where: { $0.id == intent.id }) { intent = stored }
            if intent.refusal != nil {
                intent.refusal = nil
                refused.remove(intent.id)
                try await journal.replace(intent)
                replace(intent)
            }
            let others = pending.filter { $0.eventID == intent.eventID && $0.id != intent.id }
            if others.contains(where: { $0.createdAt > intent.createdAt }) {
                try await journal.acknowledge(intent.id)
                pending.removeAll { $0.id == intent.id }
                forget(intent.id)
                return .sent
            }
            let isNew = !pending.contains(where: { $0.id == intent.id })
            if isNew, others.contains(where: { splitsSeries($0) }) { return .refused(Self.seriesBusy) }
            let earlier = isNew ? others : []
            intent = earlier.reduce(intent) { $0.superseding($1) }
            if isNew { pending.append(intent) }
            unsaved.insert(intent.id)
            try await journal.enqueue(intent)
            unsaved.remove(intent.id)
            for replaced in earlier {
                try await journal.acknowledge(replaced.id)
                pending.removeAll { $0.id == replaced.id }
                forget(replaced.id)
            }
            errors[intent.id] = nil
            if isNew { mover?.report(.saved, intent) }
            mover?.report(.sending, intent)
            if intent.prepared == nil {
                let target = try await prepare(intent)
                intent = try await journal.prepare(intent.id, mutation: target)
                replace(intent)
            }
            do {
                try await apply(intent.prepared!)
            } catch {
                guard isStale(error) else { throw error }
                let target = try await prepare(intent)
                intent = try await journal.reprepare(intent.id, mutation: target)
                replace(intent)
                try await apply(target)
            }
            try await journal.acknowledge(intent.id)
            mover?.report(.sent, intent)
            await mover?.landed(intent)
            pending.removeAll { $0.id == intent.id }
            forget(intent.id)
            return .sent
        } catch {
            if !pending.contains(where: { $0.id == intent.id }) {
                pending.append(intent)
                unsaved.insert(intent.id)
            }
            let feedback = settle(intent, after: error, outcome: outcome)
            if case .refused(let message) = feedback, !unsaved.contains(intent.id) {
                intent.refusal = message
                replace(intent)
                try? await journal.replace(intent)
            }
            return feedback
        }
    }

    func retry(_ id: UUID) async -> Feedback {
        guard let intent = pending.first(where: { $0.id == id }) else { return .sent }
        refused.remove(id)
        retryAt[id] = nil
        return await perform(intent)
    }

    private func splitsSeries(_ other: CalendarMoveIntent) -> Bool {
        other.scope == .following && other.prepared?.following != nil && !refused.contains(other.id)
    }

    func resume() {
        guard mover != nil, draining == nil else { return }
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

    func discard(_ id: UUID) async {
        guard !active.contains(id), let intent = pending.first(where: { $0.id == id }),
              activeEvents.insert(intent.eventID).inserted else { return }
        active.insert(id)
        defer { active.remove(id); activeEvents.remove(intent.eventID) }
        do {
            try await journal.acknowledge(id)
            pending.removeAll { $0.id == id }
            errors[id] = nil
            unsaved.remove(id)
            forget(id)
        } catch { errors[id] = error.localizedDescription }
    }

    private func isDue(_ intent: CalendarMoveIntent) -> Bool {
        !active.contains(intent.id) && !refused.contains(intent.id) && !unsaved.contains(intent.id)
            && (retryAt[intent.id] ?? .distantPast) <= now()
    }

    private func drainDue() async {
        guard (try? await load()) != nil else { return }
        var tried: Set<UUID> = []
        while mover != nil, let next = pending.first(where: { isDue($0) && !tried.contains($0.id) }) {
            tried.insert(next.id)
            _ = await perform(next)
        }
    }

    private func scheduleWake() {
        wake?.cancel()
        let waiting = pending.filter { !refused.contains($0.id) && !unsaved.contains($0.id) }
        guard let soonest = waiting.compactMap({ retryAt[$0.id] }).min() else { return }
        let delay = max(0, soonest.timeIntervalSince(now()))
        wake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.resume()
        }
    }

    private func settle(_ intent: CalendarMoveIntent, after error: Error,
                        outcome: (Error) -> PendingChangeResult) -> Feedback {
        let status = mover?.status(error) ?? "error"
        let verdict = unsaved.contains(intent.id) ? .refused(error.localizedDescription) : outcome(error)
        let message = unsaved.contains(intent.id)
            ? "This move could not be saved locally. Keep the app open and retry. \(error.localizedDescription)"
            : error.localizedDescription
        errors[intent.id] = message
        switch verdict {
        case .temporary, .held:
            let streak = (attempts[intent.id] ?? 0) + 1
            attempts[intent.id] = streak
            let next = now().addingTimeInterval(verdict.retryDelay(streak: streak, jitter: jitter()))
            retryAt[intent.id] = next
            refused.remove(intent.id)
            mover?.report(.retry(status: status, next: next), intent)
        case .refused, .done:
            refused.insert(intent.id)
            retryAt[intent.id] = nil
            mover?.report(.failed(status: status), intent)
        }
        if draining == nil { scheduleWake() }
        return Feedback(verdict == .done ? .refused(message) : verdict, message: message)
    }

    private func replace(_ intent: CalendarMoveIntent) {
        if let index = pending.firstIndex(where: { $0.id == intent.id }) { pending[index] = intent }
    }

    private func forget(_ id: UUID) {
        errors[id] = nil
        retryAt[id] = nil
        attempts[id] = nil
        refused.remove(id)
        unsaved.remove(id)
    }
}

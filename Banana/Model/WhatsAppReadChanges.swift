#if (BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED) || BANANA_WHATSAPP_ARCHIVE_TESTS
import Foundation

struct WhatsAppReadChange: Codable, Sendable, Equatable {
    let account: String
    let chat: String
    let through: String?
    let read: Bool
}

enum WhatsAppReadDelivery: Error, Equatable {
    case waiting(String)
    case refused(String)
}

enum WhatsAppReadOutcome: Equatable {
    case done
    case waiting
    case refused(String)
}

@MainActor
final class WhatsAppReadChanges {
    static let confirmationWindow: TimeInterval = 300

    let queue: PendingChangeQueue<WhatsAppReadChange>
    var onRefused: ((WhatsAppReadChange) -> Void)?

    private struct Chat: Hashable {
        let account: String
        let chat: String
    }

    private struct Taken {
        let read: Bool
        let madeAt: Date
        let takenAt: Date
    }

    private let now: () -> Date
    private let journal: (String) -> Void
    private var taken: [Chat: Taken] = [:]
    private var awaited: Set<UUID> = []
    private var outcomes: [UUID: WhatsAppReadOutcome] = [:]

    init(file: URL, now: @escaping () -> Date = Date.init, jitter: @escaping () -> Double = RetryPause.jitter,
         journal: @escaping (String) -> Void = { _ in }) {
        queue = PendingChangeQueue(file: file, now: now, jitter: jitter)
        self.now = now
        self.journal = journal
    }

    func start(deliver: @escaping @MainActor (WhatsAppReadChange) async throws -> Void) {
        queue.onSettled = { [weak self] entry, result in self?.settled(entry, result) }
        queue.start { entry in
            do {
                try await deliver(entry.change)
                return .done
            } catch WhatsAppReadDelivery.waiting(let reason) {
                return .temporary(reason)
            } catch WhatsAppReadDelivery.refused(let reason) {
                return .refused(reason)
            } catch is CancellationError {
                return .temporary("Stopped before WhatsApp answered.")
            } catch {
                return .refused(error.localizedDescription)
            }
        }
    }

    @discardableResult
    func record(_ change: WhatsAppReadChange) throws -> UUID {
        let queued = PendingChangeRules.live(queue.changes)
        if let same = queued.last(where: { $0.change == change && !$0.isFailed }) { return same.id }
        taken[Chat(account: change.account, chat: change.chat)] = nil
        return try queue.enqueue(change) { earlier in
            earlier.account == change.account && earlier.chat == change.chat && (change.through == nil || earlier.through != nil)
        }
    }

    func settle(_ id: UUID) async -> WhatsAppReadOutcome {
        guard queue.entry(id) != nil else { return outcomes.removeValue(forKey: id) ?? .done }
        awaited.insert(id)
        await queue.drain()
        awaited.remove(id)
        if let outcome = outcomes.removeValue(forKey: id) { return outcome }
        return queue.entry(id) == nil ? .done : .waiting
    }

    func shownRead(account: String, chat: String, lastMessage: Date?) -> Bool? {
        if let pending = queue.changes.last(where: { $0.change.account == account && $0.change.chat == chat && !$0.isFailed }) {
            return Self.shown(pending.change.read, madeAt: pending.createdAt, lastMessage: lastMessage)
        }
        let key = Chat(account: account, chat: chat)
        guard let done = taken[key] else { return nil }
        guard now().timeIntervalSince(done.takenAt) < Self.confirmationWindow else {
            taken[key] = nil
            return nil
        }
        return Self.shown(done.read, madeAt: done.madeAt, lastMessage: lastMessage)
    }

    func applying(to summary: MessagesChatSummary, account: String?) -> MessagesChatSummary {
        guard let account, let read = shownRead(account: account, chat: summary.jid, lastMessage: summary.lastDate),
              read == summary.isUnread else { return summary }
        return MessagesChatSummary(jid: summary.jid, title: summary.title, preview: summary.preview, lastDate: summary.lastDate,
                                   isUnread: !read, isArchived: summary.isArchived, isGroup: summary.isGroup, isDraft: summary.isDraft,
                                   draftPreview: summary.draftPreview)
    }

    func retryWaiting() {
        for entry in queue.changes where entry.state == .waiting && entry.retryAt != nil {
            queue.release(entry.id)
        }
    }

    private static func shown(_ read: Bool, madeAt: Date, lastMessage: Date?) -> Bool? {
        guard read else { return false }
        if let lastMessage, lastMessage > madeAt { return nil }
        return true
    }

    private func settled(_ entry: PendingChange<WhatsAppReadChange>, _ result: PendingChangeResult) {
        let change = entry.change
        switch result {
        case .done:
            taken[Chat(account: change.account, chat: change.chat)] = Taken(read: change.read, madeAt: entry.createdAt, takenAt: now())
            if awaited.contains(entry.id) { outcomes[entry.id] = .done }
        case .temporary(let reason), .held(let reason, _):
            journal("waiting, try \(entry.attempts): \(reason)")
        case .refused(let reason):
            queue.discard(entry.id)
            journal("given up: \(reason)")
            if awaited.contains(entry.id) { outcomes[entry.id] = .refused(reason) }
            onRefused?(change)
        }
    }
}
#endif

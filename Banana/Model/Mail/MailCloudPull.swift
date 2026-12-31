#if !BANANA_PUBLIC
import Foundation
import GRDB

actor MailCloudPull {
    static let batch = 25
    static let perConversation = 8

    enum Tier: Int, Comparable, Sendable {
        case opened = 0, arrivals = 1, screen = 2, fill = 3
        static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }
    }
    struct Fallback: Equatable, Sendable { var id: MailMessageID; var urgent: Bool }
    struct Step: Equatable, Sendable {
        var tier: Tier?
        var stored: [MailMessageID] = []
        var fallback: [Fallback] = []
        var problems: [String] = []
        var worked: Bool { tier != nil }
    }

    private let stores: MailStores
    private let loader: GmailConversationLoader
    private let source: any MailCloudFeedSource
    private let clock: @Sendable () -> Int64
    private let pause: @Sendable (TimeInterval) -> TimeInterval?
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let stored: @Sendable (String, Int) -> Void
    private var opened: [MailMessageID] = []
    private var screen: [MailMessageID] = []
    private var inFlight = Set<MailMessageID>()
    private var retryAt: [String: Int64] = [:]
    private var emptyLaterStreak: [String: Int] = [:]
    private var noCloud: [String: Int64] = [:]
    private var arrivalRetry: [MailMessageID: (at: Int64, attempts: Int)] = [:]
    private var laterRetry: [MailMessageID: (at: Int64, attempts: Int)] = [:]
    static let arrivalWindowMS: Int64 = 3 * 86_400_000
    static let transientRetryMS: Int64 = 5_000
    static let arrivalRetryMostMS: Int64 = 300_000

    init(stores: MailStores, loader: GmailConversationLoader, source: any MailCloudFeedSource,
         clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
         pace: @escaping @Sendable () -> MailWorkPace = { .full },
         pause: (@Sendable (TimeInterval) -> TimeInterval?)? = nil,
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
         stored: @escaping @Sendable (String, Int) -> Void = { _, _ in }) {
        self.stores = stores; self.loader = loader; self.source = source; self.clock = clock; self.stored = stored
        self.pause = pause ?? { work in pace().pause(afterWorking: work) }
        self.sleep = sleep
    }

    func isCloud(_ account: String) async throws -> Bool {
        let account = account.lowercased()
        if let until = noCloud[account], until > clock() { return false }
        return try await stores.index.read { try MailCloudFeedIndex.state(account: account, in: $0) != nil }
    }

    private func missing(_ conversations: [MailConversationID]) async throws -> [(id: MailMessageID, thread: String, prepareOnly: Bool)] {
        try await stores.index.read { db in
            var out: [(id: MailMessageID, thread: String, prepareOnly: Bool)] = []
            for conversation in conversations {
                let rows = try Row.fetchAll(db, sql: """
                    SELECT m.gmail_id, m.fetch_state FROM message m JOIN thread t ON t.thread_pk=m.thread_pk
                    JOIN account a ON a.account_pk=t.account_pk
                    WHERE a.email=? AND t.gmail_id=? AND (m.fetch_state<2 OR m.prep_state=0) AND m.vis!=4
                    ORDER BY m.internal_date DESC, m.msg_pk DESC LIMIT ?
                    """, arguments: [conversation.account.lowercased(), conversation.thread, Self.perConversation])
                for row in rows {
                    let state: Int = row[1]
                    out.append((id: MailMessageID(account: conversation.account.lowercased(), message: row[0]), thread: conversation.thread, prepareOnly: state == 2))
                }
            }
            return out
        }
    }

    func holds(_ conversation: MailConversationID) async throws -> Bool {
        try await stores.index.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM thread t JOIN account a ON a.account_pk=t.account_pk
                WHERE a.email=? AND t.gmail_id=? AND t.message_count>0)
                """, arguments: [conversation.account.lowercased(), conversation.thread]) ?? false
        }
    }

    func open(_ conversation: MailConversationID) async throws -> [Fallback] {
        let wanted = try await missing([conversation])
        guard try await isCloud(conversation.account) else { return wanted.map { Fallback(id: $0.id, urgent: true) } }
        let pull = wanted.filter { !$0.prepareOnly }.map(\.id)
        opened.removeAll { pull.contains($0) }
        opened.insert(contentsOf: pull, at: 0)
        screen.removeAll { pull.contains($0) }
        return wanted.filter(\.prepareOnly).map { Fallback(id: $0.id, urgent: true) }
    }

    func onScreen(_ conversations: [MailConversationID]) async throws -> [Fallback] {
        let wanted = try await missing(conversations)
        var cloud: [String: Bool] = [:]
        for account in Set(wanted.map(\.id.account)) { cloud[account] = try await isCloud(account) }
        var next: [MailMessageID] = [], fallback: [Fallback] = [], seenThreads = Set<String>()
        for item in wanted {
            if cloud[item.id.account] == true && !item.prepareOnly { next.append(item.id); continue }
            if seenThreads.insert(item.id.account + "\u{0}" + item.thread).inserted {
                fallback.append(Fallback(id: item.id, urgent: false))
            }
        }
        screen = next.filter { !opened.contains($0) }
        return fallback
    }

    static func plan(opened: [MailMessageID], arrivals: [MailMessageID] = [], screen: [MailMessageID], fill: [MailMessageID],
                     inFlight: Set<MailMessageID>, blocked: Set<String>, limit: Int = batch) -> (tier: Tier, ids: [MailMessageID])? {
        for (tier, list) in [(Tier.opened, opened), (.arrivals, arrivals), (.screen, screen), (.fill, fill)] {
            let free = list.filter { !inFlight.contains($0) && !blocked.contains($0.account) }
            guard let first = free.first else { continue }
            var seen = Set<MailMessageID>()
            let ids = free.filter { $0.account == first.account && seen.insert($0).inserted }.prefix(limit)
            return (tier, Array(ids))
        }
        return nil
    }

    private func fillCandidates(limit: Int, blocked: Set<String>) async throws -> [MailMessageID] {
        let found: [(id: MailMessageID, date: Int64, pk: Int64)] = try await stores.index.read { db in
            var out: [(id: MailMessageID, date: Int64, pk: Int64)] = []
            for row in try Row.fetchAll(db, sql: "SELECT account_pk,email FROM account ORDER BY account_pk") {
                let owner: Int64 = row[0], account: String = row[1]
                guard !blocked.contains(account), try MailCloudFeedIndex.state(account: account, in: db) != nil else { continue }
                for item in try Row.fetchAll(db, sql: """
                    SELECT m.gmail_id, m.internal_date, m.msg_pk FROM message m INDEXED BY message_cloud_pull
                    WHERE m.account_pk=?
                      AND m.cloud_content=1 AND (m.fetch_state<2 OR m.prep_state=0) AND m.vis!=4 AND m.fetch_state<2
                      AND NOT EXISTS(SELECT 1 FROM held_removal h WHERE h.msg_pk=m.msg_pk)
                    ORDER BY m.internal_date DESC, m.msg_pk DESC LIMIT ?
                    """, arguments: [owner, limit]) {
                    out.append((id: MailMessageID(account: account, message: item[0]), date: item[1], pk: item[2]))
                }
                for item in try Row.fetchAll(db, sql: """
                    SELECT m.gmail_id, m.internal_date, m.msg_pk FROM message m INDEXED BY message_cloud_text
                    WHERE m.account_pk=? AND m.cloud_text=1 AND m.vis!=4
                      AND NOT EXISTS(SELECT 1 FROM held_removal h WHERE h.msg_pk=m.msg_pk)
                    ORDER BY m.internal_date DESC, m.msg_pk DESC LIMIT ?
                    """, arguments: [owner, limit]) {
                    out.append((id: MailMessageID(account: account, message: item[0]), date: item[1], pk: item[2]))
                }
            }
            return out
        }
        var seen = Set<MailMessageID>()
        return found.sorted { ($0.date, $0.pk) > ($1.date, $1.pk) }.map(\.id).filter { seen.insert($0).inserted }
    }

    private func arrivalCandidates(now: Int64, blocked: Set<String>, limit: Int) async throws -> [MailMessageID] {
        let inbox = try MailIndexReader.viewKey(.unified(.inbox))
        let since = now - Self.arrivalWindowMS
        let found: [(id: MailMessageID, date: Int64, pk: Int64)] = try await stores.index.read { db in
            guard let view = try Int64.fetchOne(db, sql: "SELECT view_pk FROM view WHERE key=?", arguments: [inbox]) else { return [] }
            var out: [(id: MailMessageID, date: Int64, pk: Int64)] = []
            for row in try Row.fetchAll(db, sql: "SELECT account_pk,email FROM account ORDER BY account_pk") {
                let owner: Int64 = row[0], account: String = row[1]
                guard !blocked.contains(account), try MailCloudFeedIndex.state(account: account, in: db) != nil else { continue }
                for item in try Row.fetchAll(db, sql: """
                    SELECT m.gmail_id, m.internal_date, m.msg_pk FROM message m
                    WHERE m.account_pk=? AND m.fetch_state=0 AND m.vis!=4 AND (m.fetch_state<2 OR m.prep_state=0)
                      AND m.internal_date>=?
                      AND EXISTS(SELECT 1 FROM view_thread v WHERE v.thread_pk=m.thread_pk AND v.view_pk=?)
                      AND NOT EXISTS(SELECT 1 FROM held_removal h WHERE h.msg_pk=m.msg_pk)
                    ORDER BY m.internal_date DESC, m.msg_pk DESC LIMIT ?
                    """, arguments: [owner, since, view, limit]) {
                    out.append((id: MailMessageID(account: account, message: item[0]), date: item[1], pk: item[2]))
                }
            }
            return out
        }
        let current = Set(found.map(\.id))
        arrivalRetry = arrivalRetry.filter { blocked.contains($0.key.account) || current.contains($0.key) }
        return found.sorted { ($0.date, $0.pk) > ($1.date, $1.pk) }.map(\.id).filter { (arrivalRetry[$0]?.at ?? 0) <= now }
    }

    private func deferArrivals(_ ids: [MailMessageID], now: Int64) {
        for id in ids {
            let attempts = (arrivalRetry[id]?.attempts ?? 0) + 1
            let wait = min(Self.arrivalRetryMostMS, Self.transientRetryMS << Int64(min(attempts - 1, 10)))
            arrivalRetry[id] = (at: now + wait, attempts: attempts)
        }
    }

    private func deferLater(_ ids: [MailMessageID], now: Int64) {
        for id in ids {
            let attempts = (laterRetry[id]?.attempts ?? 0) + 1
            let wait = min(Self.arrivalRetryMostMS, Self.transientRetryMS << Int64(min(attempts - 1, 10)))
            laterRetry[id] = (at: now + wait, attempts: attempts)
        }
    }

    func nextRetry() -> Int64? {
        let now = clock()
        let arrivals = arrivalRetry.map { max($0.value.at, retryAt[$0.key.account] ?? 0) }
        let later = laterRetry.map { max($0.value.at, retryAt[$0.key.account] ?? 0) }
        return (Array(retryAt.values) + arrivals + later).filter { $0 > now }.min()
    }

    private func postpone(_ account: String, delay: Int64 = transientRetryMS) {
        let (deadline, overflow) = clock().addingReportingOverflow(max(Self.transientRetryMS, delay))
        retryAt[account] = overflow ? .max : max(retryAt[account] ?? 0, deadline)
    }

    func step(fill: Bool) async throws -> Step {
        let now = clock()
        let blocked = Set(retryAt.filter { $0.value > now }.keys).union(noCloud.filter { $0.value > now }.keys)
        let stopped = pause(0) == nil
        laterRetry = laterRetry.filter { $0.value.at > now }
        let deferredNow = Set(laterRetry.keys)
        let arrivals = try await arrivalCandidates(now: now, blocked: blocked, limit: Self.batch * 2)
        var candidates: [MailMessageID] = []
        if fill && !stopped { candidates = try await fillCandidates(limit: Self.batch * 2, blocked: blocked) }
        let readyOpened = opened.filter { !deferredNow.contains($0) }
        let readyArrivals = arrivals.filter { !deferredNow.contains($0) }
        let readyScreen = stopped ? [] : screen.filter { !deferredNow.contains($0) }
        let readyFill = candidates.filter { !deferredNow.contains($0) }
        guard let plan = Self.plan(opened: readyOpened, arrivals: readyArrivals, screen: readyScreen, fill: readyFill,
                                   inFlight: inFlight, blocked: blocked) else {
            return Step(tier: nil)
        }
        let account = plan.ids[0].account
        inFlight.formUnion(plan.ids)
        defer { inFlight.subtract(plan.ids) }
        let span = PowerTrace.begin("mailBodyPull")
        defer { PowerTrace.end(span) }
        var step = Step(tier: plan.tier)
        func urgentFallback(_ ids: [MailMessageID]) -> [Fallback] {
            guard plan.tier <= .arrivals else { return [] }
            if plan.tier == .arrivals { deferArrivals(ids, now: now) }
            return ids.map { Fallback(id: $0, urgent: true) }
        }
        let answers: [MailCloudContent]
        do {
            answers = try await source.contents(account: account, ids: plan.ids.map(\.message))
        } catch MailCloudFeedError.unavailable {
            noCloud[account] = now + 600_000
            let taken = take(plan.ids, tier: plan.tier)
            step.fallback = plan.tier >= .screen ? taken.map { Fallback(id: $0, urgent: false) } : urgentFallback(taken)
            return step
        } catch GmailError.limited(_, let hint) {
            let delay = Int64(exactly: ((hint ?? 30) * 1000).rounded(.up)) ?? 30_000
            postpone(account, delay: delay)
            if plan.tier == .arrivals { deferArrivals(plan.ids, now: clock()) }
            return step
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            postpone(account)
            step.problems = [GmailConversationLoader.describe(error)]
            step.fallback = urgentFallback(take(plan.ids, tier: plan.tier == .opened ? .opened : .fill))
            return step
        }
        var messages: [GmailMessage] = [], missing: [MailMessageID] = [], gone: [MailMessageID] = [], later: [MailMessageID] = [], done = Set<MailMessageID>()
        var texts: [String: [MailCloudText.Part]] = [:]
        for answer in answers {
            let id = MailMessageID(account: account, message: answer.id)
            guard plan.ids.contains(id) else { continue }
            switch answer {
            case .message(let message, let text):
                messages.append(message)
                laterRetry[id] = nil
                if let text, let messageID = message.id { texts[messageID] = text }
            case .missing:
                missing.append(id); done.insert(id); laterRetry[id] = nil
            case .gone:
                gone.append(id); done.insert(id); laterRetry[id] = nil
            case .later:
                later.append(id)
            }
        }
        if !later.isEmpty && messages.isEmpty && done.isEmpty && plan.tier >= .screen {
            deferLater(later, now: clock())
        }
        guard !messages.isEmpty || !done.isEmpty else {
            if plan.tier >= .screen {
                let streak = (emptyLaterStreak[account] ?? 0) + 1
                emptyLaterStreak[account] = streak
                let backoff = min(Self.arrivalRetryMostMS, Self.transientRetryMS << Int64(min(streak - 1, 10)))
                postpone(account, delay: backoff)
            } else {
                postpone(account)
            }
            return step
        }
        emptyLaterStreak[account] = nil
        let started = ContinuousClock.now
        let whole = try await stores.index.read { db in
            Set(try messages.compactMap(\.id).filter { id in
                try Bool.fetchOne(db, sql: """
                    SELECT m.fetch_state=2 AND m.prep_state!=0 FROM message m JOIN account a ON a.account_pk=m.account_pk
                    WHERE a.email=? AND m.gmail_id=?
                    """, arguments: [account, id]) == true
            })
        }
        let result: GmailConversationLoader.CloudStored
        do {
            result = try await loader.storeCloud(messages.filter { !whole.contains($0.id ?? "") }, account: account)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            postpone(account)
            step.problems = [GmailConversationLoader.describe(error)]
            step.fallback = urgentFallback(take(plan.ids, tier: plan.tier == .opened ? .opened : .fill))
            return step
        }
        let held = Set(result.stored).union(whole)
        let answered = messages.compactMap(\.id).filter { held.contains($0) }
        let stored = result.stored.map { MailMessageID(account: account, message: $0) }
        let headed = Set(result.headersOnly.map { MailMessageID(account: account, message: $0) })
        step.stored = stored
        if !stored.isEmpty { self.stored(account, stored.count) }
        step.problems = result.problems
        done.formUnion(stored)
        done.formUnion(whole.map { MailMessageID(account: account, message: $0) })
        let unstored = messages.compactMap(\.id).map { MailMessageID(account: account, message: $0) }.filter { !done.contains($0) }
        missing += unstored; done.formUnion(unstored)
        _ = take(Array(done), tier: plan.tier)
        var cleared: [String] = []
        switch plan.tier {
        case .opened, .screen:
            step.fallback = missing.map { Fallback(id: $0, urgent: plan.tier == .opened) }
        case .arrivals:
            for id in stored { arrivalRetry[id] = nil }
            for id in headed { arrivalRetry[id] = nil }
            let owed = missing.filter { !headed.contains($0) }
            deferArrivals(owed + gone, now: now)
            step.fallback = owed.map { Fallback(id: $0, urgent: true) }
        case .fill:
            cleared = (missing + gone).map(\.message)
        }
        do {
            if !answered.isEmpty {
                try Task.checkCancellation()
                try await stores.blobs.write { db in
                    try MailCloudText.store(answered.compactMap { id in texts[id].map { (account, id, $0) } }, in: db)
                }
                try Task.checkCancellation()
                try await stores.index.write { db in
                    for id in answered {
                        try db.execute(sql: """
                            UPDATE message SET cloud_text=? WHERE gmail_id=? AND account_pk=(SELECT account_pk FROM account WHERE email=?)
                            """, arguments: [texts[id] == nil ? 0 : 2, id, account])
                    }
                }
            }
            if !cleared.isEmpty {
                try Task.checkCancellation()
                try await stores.index.write { db in
                    for id in cleared {
                        try db.execute(sql: "UPDATE message SET cloud_content=0, cloud_text=0 WHERE gmail_id=? AND account_pk=(SELECT account_pk FROM account WHERE email=?)",
                                       arguments: [id, account])
                    }
                }
            }
            if plan.tier >= .screen {
                let work = started.duration(to: .now).components
                let seconds = max(0, Double(work.seconds) + Double(work.attoseconds) / 1e18)
                if let wait = pause(seconds), wait > 0 { try await sleep(wait) }
            }
        } catch where Task.isCancelled {
        }
        return step
    }

    private func take(_ ids: [MailMessageID], tier: Tier) -> [MailMessageID] {
        let set = Set(ids)
        switch tier {
        case .opened: opened.removeAll { set.contains($0) }
        case .screen: screen.removeAll { set.contains($0) }
        case .arrivals, .fill: break
        }
        return ids
    }

    var pending: (opened: [MailMessageID], screen: [MailMessageID]) { (opened, screen) }
}

#endif

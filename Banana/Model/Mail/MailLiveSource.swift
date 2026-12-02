#if !BANANA_PUBLIC
import Foundation
import CryptoKit
import GRDB

enum MailOnDemandLoadResult: Equatable, Sendable {
    case loaded
    case notFound
    case failed
}

/// Production data adapter under integration. Normal app wiring follows conversation/action
/// coverage; unsupported protocol members still use the explicit not-yet diagnostics.
@MainActor final class MailLiveSource: MailSource {
    private final class Sink: MailChangeSink, @unchecked Sendable {
        let deliver: @Sendable (MailStoreChange) -> Void
        init(_ deliver: @escaping @Sendable (MailStoreChange) -> Void) { self.deliver = deliver }
        func committed(_ change: MailStoreChange) { deliver(change) }
    }
    private struct Subscription {
        var scope: MailScope
        var limit: Int
        var callback: @MainActor (MailListSnapshot) -> Void
        var task: Task<Void, Never>?
        var last: MailListSnapshot?
    }
    private struct ConversationSubscription {
        var id: MailConversationID
        var callback: @MainActor (MailConversation?) -> Void
        var task: Task<Void, Never>?
        var last: MailConversation?
        var delivered = false
    }
    private var conversationSubscriptions: [UUID: ConversationSubscription] = [:]
    private struct OnDemandKey: Hashable {
        var conversation: MailConversationID
        var message: String?
    }
    private var onDemandTasks: [OnDemandKey: Task<MailOnDemandLoadResult, Never>] = [:]
    private var followUpTasks: [MailConversationID: Task<Void, Never>] = [:]
    let stores: MailStores
    let access: any MailAccountAccess
    let api: any GmailAPI
    var reportReadFailure: (String) -> Void = { _ in }
    private lazy var writer = MailWriter(stores: stores, sink: Sink { [weak self] change in
        Task { @MainActor in self?.committed(change) }
    })
    private lazy var loader = GmailPageLoader(api: api, writer: writer) { [access] account in
        try await access.mailAccessToken(accountID: account).value
    }
    private lazy var conversationLoader = GmailConversationLoader(stores: stores, writer: writer, api: api) { [access] account in
        try await access.mailAccessToken(accountID: account).value
    }
    /// Gmail's half of a search (MAIL-ENGINE 9.4), and the body index local search reads.
    private lazy var gmailSearch = MailGmailSearch(stores: stores, ranked: MailRankedIndex(stores,writer:writer), dependencies: .init(
        api: api, token: { [access] account in try await access.mailAccessToken(accountID: account).value },
        store: { [writer] fetched, account in
            _ = try await writer.transact { db in
                var change = MailStoreChange()
                for message in fetched {
                    change.formUnion(try MailMessageImporter.apply(message, account: account, myAddresses: [account], in: db))
                }
                return change
            }
        },
        accounts: { [weak self] in
            guard let self, self.active else { return [] }
            return self.accounts.filter { $0.state == .connected }.map(\.id)
        },
        changed: { [weak self] in self?.refreshSearches() }))
    private lazy var searchIndexer = MailSearchIndexer(stores: stores) { [writer] messages in
        _ = try await writer.transact { try MailSearchIndexer.mark(messages, in: $0) }
    }
    private lazy var inlinePictures = MailInlinePictures(stores: stores, api: api) { [access] account in
        try await access.mailAccessToken(accountID: account).value
    }
    private lazy var attachmentFetcher = MailAttachmentFetcher(pictures: inlinePictures)
    private var attachmentProgressByID: [MailAttachmentID: MailProgress] = [:]
    private var attachmentTasks: [MailAttachmentID: Task<Void, Never>] = [:]
    private enum Download: Hashable {
        case thread(MailConversationID), body(MailMessageID), calendarCopies(MailMessageID)
        var account: String {
            switch self { case .thread(let id): return id.account; case .body(let id), .calendarCopies(let id): return id.account }
        }
    }
    private var calendarCheckAfter: [MailMessageID: Date] = [:]
    private var downloadQueue: [Download] = []
    private var downloads: [Download: Task<Void, Never>] = [:]
    /// Content from Banana Cloud in bulk (MAIL-CLOUD-SYNC §5a); nil without a cloud feed.
    /// Whether local CPU work may run now, and how fast (invariant 31).
    let paceGauge = MailPaceGauge()
    private lazy var cloudPull: MailCloudPull? = cloudFeed.map { [paceGauge] in
        MailCloudPull(stores: stores, loader: conversationLoader, source: $0, pace: { paceGauge.pace() },
            stored: { [weak self] account, count in
                Task { @MainActor in self?.recordSyncCompleted(account: account, count: count) }
            })
    }
    /// Re-prepares stored originals whose prepared body is missing or stale, newest first.
    private lazy var reprepare = MailReprepare(stores: stores, loader: conversationLoader, pace: { [paceGauge] in paceGauge.pace() })
    private var reprepareTask: Task<Void, Never>?
    private var reprepareToken = UUID()
    private var cloudToken = UUID()
    /// What the open path had to prepare because nothing prepared was here (tests, diagnostics).
    func preparationCounts() async -> (onRequest: Int, ahead: Int) {
        (await conversationLoader.preparedOnRequest, await conversationLoader.preparedAhead)
    }
    private var cloudTask: Task<Void, Never>?
    /// The pull's next try, when something waits on a retry time (MailCloudPull.nextRetry).
    private var cloudWake: Task<Void, Never>?
    private var screenWork: Task<Void, Never>?
    private var lastPushAccount: String?
    private var pushFeedFailures: [String: Int] = [:]
    private var pushCatchUp = 0
    let status = MailStatus(MailNotYet.emptyStatus)
    let badges = MailBadges(MailBadgeCounts(unreadInFirstSplit: 0, needsAnswer: 0))
    private var subscriptions: [UUID: Subscription] = [:]
    private var accountObservers: [UUID: @MainActor ([MailAccount]) -> Void] = [:]
    private var placeObservers: [UUID: @MainActor (MailPlaces) -> Void] = [:]
    /// The unified Inbox's unread and total, for `places.mailboxCounts[.inbox]` (the shell's Mail
    /// badge): read off the main thread on the index's queue, at most once a second
    /// (`refreshInboxCount`), only while someone observes the places.
    private var inboxCount: MailPlaceCount?
    private var inboxCountTask: Task<Void, Never>?
    private var inboxCountAgain = false
    private var inboxCountReadAt = Date.distantPast
    private var labelCatalog = MailLabelCatalog.Reading()
    private var labelTasks: [String: Task<Void, Never>] = [:]
    private var labelReadTask: Task<Void, Never>?
    private var pages: [String: GmailPageCursor] = [:]
    private var pageTasks: [String: Task<Void, Never>] = [:]
    private var completed = Set<String>()
    private var failures = Set<String>()
    private var pagingFailures = Set<String>()
    private var overnightSaves: [UUID: (account: String, permit: MailOvernightSavePermit)] = [:]
    private var firstPages: [MailScope: MailListSnapshot] = [:]
    private var firstPageOrder: [MailScope] = []
    private var active = false
    /// Delivery runs once the engine is prepared, whether or not Mail is on screen: what was
    /// sent or queued goes out without Mail having to stay open. With nothing queued it sleeps.
    private var delivering = false
    private var deliveryRuns: Bool { active || delivering }
    private var mailboxSync: GmailMailboxSync?
    private var syncTasks: [String: Task<Void, Never>] = [:]
    private var syncOwners: [String: UUID] = [:]
    private var syncRetryAt: [String: Date] = [:]
    private var syncHealth: [String: MailSyncHealth] = [:]
    private var lastSync: [String: Date] = [:]
    private var fillAfter: [String: MailSyncFill.Cursor] = [:]
    private var actionCoordinator: MailActionCoordinator?
    private var nextActionSequence: Int64 = 1
    private var actionThrough: UInt64 = 0
    private var lastFinishedAction: UInt64 = 0
    private var projectionNeedsRepair = false
    private var actionTask: Task<Void, Never>?
    lazy var syncProgress: MailSyncProgress? = MailSyncProgress { [weak self] in self?.refreshSyncProgress() }
    private var syncCompleted: [String: Int] = [:]
    private var syncEnumerationComplete: [String: Bool] = [:]
    // nil means the first sync pass has not established cloud versus direct ownership yet.
    private var syncUsesCloud: [String: Bool] = [:]
    private var progressReadTask: Task<Void, Never>?
    private var progressReadToken = UUID()
    private var progressRevision: UInt64 = 0
    private var progressReadAgain = false
    private var eventObservers: [UUID: @MainActor (MailEvent) -> Void] = [:]
    private var savedActions: [UInt64: (change: MailChange, applied: MailActionCoordinator.Applied)] = [:]
    private var savedActionOrder: [UInt64] = []
    private var pendingActions = Set<UInt64>()
    private var undoRequested = Set<UInt64>()
    private var intentStore: MailIntentStore?
    private var removalCoordinator: MailRemovalCoordinator?
    private var removalStatusTask: Task<Void, Never>?
    private var removalNeedsRepair = false
    private var keptCounts: [String: Int] = [:]
    private var delivery: GmailIntentDelivery?
    private var deliveryTask: Task<Void, Never>?
    private var deliveryWake: Task<Void, Never>?
    private var deliveryDirty = false
    private var deliveryRetryAt: [String: Int64] = [:]
    private var refusalTask: Task<Void, Never>?
    private let clock: any MailClock
    private var draftDriver: MailDraftDriver?
    private var draftWork: Task<Void, Never>?
    private var draftWake: Task<Void, Never>?
    private var draftDeliveryTask: Task<Void, Never>?
    private var draftDeliveryDirty = false
    private var draftReadTask: Task<Void, Never>?
    private var draftCache: [MailDraftID: MailDraft] = [:]
    private var draftStates: [MailDraftID: MailDraftRecord.State] = [:]
    private var draftSentMessages: [MailDraftID: MailMessageID] = [:]
    private var draftRemoteMessages: [MailDraftID: MailMessageID] = [:]
    private var draftUndo: [UInt64: MailDraftID] = [:]
    private var draftSaveFailures = Set<MailDraftID>()
    private var draftGenerations: [MailDraftID: Int] = [:]
    private var draftCacheOrder: [MailDraftID] = []
    private var durablePendingDraftSends = false
    private let deliveryAllowed: @MainActor @Sendable (String) -> Bool

    /// Banana Cloud's shared mailbox feed, when this app's service offers one (MAIL-CLOUD-SYNC).
    let cloudFeed: (any MailCloudFeedSource)?
    private let senderPolicyAPI: (any MailSenderPolicyAPI)?
    private var senderPolicyDriver: MailSenderPolicyDriver?
    private final class WeakSenderStatus {
        weak var value: MailSenderPolicyStatus?
        var checkedAt = Date.distantPast
        init(_ value: MailSenderPolicyStatus) { self.value = value }
    }
    private var senderStatuses: [String: WeakSenderStatus] = [:]

    init(stores: MailStores, access: any MailAccountAccess, api: any GmailAPI,
         cloudFeed: (any MailCloudFeedSource)? = nil,
         senderPolicyAPI: (any MailSenderPolicyAPI)? = nil, clock: any MailClock = SystemMailClock(),
         deliveryAllowed: @escaping @MainActor @Sendable (String) -> Bool = { _ in false }) {
        self.stores = stores; self.access = access; self.api = api; self.cloudFeed = cloudFeed
        self.senderPolicyAPI = senderPolicyAPI
        self.clock = clock
        self.deliveryAllowed = deliveryAllowed
        self.observedReadAccounts = Set(access.connectedAccountIDs.map { $0.lowercased() })
        status.value.store = .ready
    }
    var syncLimit: MailSyncLimit { .everything }
    var canCompose: Bool { draftDriver != nil && accounts.contains { $0.state == .connected && deliveryAllowed($0.id) } }
    var supportsScheduledSend: Bool { false }
    var supportsAccountSwitching: Bool { false }
    var accounts: [MailAccount] {
        access.connectedAccountIDs.map { account in
            let grant = access.mailGrant(accountID: account)
            let state: MailAccountState
            switch grant {
            case .none, .rejected: state = .notConnected
            case .granted: state = .connected
            }
            return MailAccount(id: account, shortName: account.components(separatedBy: "@").first ?? account,
                state: state, health: syncHealth[account] ?? (failures.contains(account) ? .offline : .catchingUp),
                lastSyncAt: lastSync[account], identities: [MailIdentity(account: account, address: account, name: nil, isDefault: true, hasSignature: true)], keptAfterRemoval: keptCounts[account] ?? 0)
        }
    }
    func activate() {
        guard !active else { return }; active = true
        syncCompleted.removeAll()
        // Coming back to Mail: a wait left by a failure that was not a limit (a request the
        // system suspended with the app, a dropped connection) does not hold the first pass or
        // the first downloads back. A limit's wait stands.
        for account in Array(syncRetryAt.keys) {
            if case .limited = syncHealth[account] { continue }
            syncRetryAt[account] = nil
        }
        publishAccounts(); checkNow()
        wants(conversationSubscriptions.values.map(\.id))
        startDownloads()
        kickCloud()
        kickReprepare(restart: true)
        searchIndexer.kick()
        if !readAccounts.isEmpty { gmailSearch.warm() }
        kickDelivery()
    }

    /// Walks stored originals newest first, preparing what the current preparer has not, at the
    /// work pace: after a `MailHTMLPreparer.version` change no open has to wait for it.
    private func kickReprepare(restart: Bool = false) {
        guard reprepareTask == nil, active || pushCatchUp > 0 else { return }
        let pass = reprepare, token = UUID()
        reprepareToken = token
        reprepareTask = Task(priority: .utility) { [weak self] in
            if restart { await pass.restart() }
            while !Task.isCancelled {
                guard let step = try? await pass.step(), step.more else { break }
            }
            // A walk cancelled by hiding Mail must not clear the one started when it came back.
            if self?.reprepareToken == token { self?.reprepareTask = nil }
        }
    }

    /// An open: the conversation's stored originals that have no current prepared body are
    /// prepared now, ahead of the walk (counted as preparations on request).
    private func prepareOpened(_ id: MailConversationID) {
        let pass = reprepare
        Task(priority: .userInitiated) { [weak self] in
            let stale = (try? await pass.stale(in: id)) ?? []
            guard let self else { return }
            for message in stale { self.enqueue(.body(message), priority: true) }
        }
    }
    /// Eligibility can recover while grace keeps the same screen mounted. Resume its work
    /// without requiring a tab switch; a hidden source only updates account presentation.
    func accessChanged() {
        publishAccounts()
        guard active, accounts.contains(where: { $0.state == .connected }) else { return }
        checkNow()
        wants(conversationSubscriptions.values.map(\.id))
        startDownloads()
        kickCloud()
    }

    func setVisible(_ visible: Bool) {
        paceGauge.setVisible(visible)
        if visible { activate() }
        else {
            stopSync()
            for task in pageTasks.values { task.cancel() }
            pageTasks.removeAll(); cancelDownloads(); access.cancelMailTokenRequests()
            gmailSearch.cancelAll(); searchIndexer.stop()
            screenWork?.cancel(); screenWork = nil
            active = false
            // The cloud pull stays where the device may work unseen (a Mac: MailWorkPace).
            if !worksUnseen {
                cloudTask?.cancel(); cloudTask = nil
                cloudWake?.cancel(); cloudWake = nil
            }
            if pushCatchUp == 0 { reprepareTask?.cancel(); reprepareTask = nil }
            for task in followUpTasks.values { task.cancel() }
            followUpTasks.removeAll()
            draftReadTask?.cancel()
            for task in labelTasks.values { task.cancel() }
            labelTasks.removeAll(); labelReadTask?.cancel()
        }
    }
    func observeAccounts(_ onChange: @escaping @MainActor ([MailAccount]) -> Void) -> MailObservation {
        let id = UUID(); accountObservers[id] = onChange; onChange(accounts)
        return MailObservation { [weak self] in Task { @MainActor in self?.accountObservers[id] = nil } }
    }
    func observePlaces(_ onChange: @escaping @MainActor (MailPlaces) -> Void) -> MailObservation {
        let id = UUID(); placeObservers[id] = onChange; onChange(places)
        refreshInboxCount()
        return MailObservation { [weak self] in Task { @MainActor in self?.placeObservers[id] = nil } }
    }
    private var places: MailPlaces {
        MailPlaces(splits: [MailSplit(id: MailSplit.importantID, name: "Important", query: nil),
                           MailSplit(id: MailSplit.calendarID, name: "Calendar", query: nil),
                           MailSplit(id: MailSplit.otherID, name: "Other", query: nil)],
            splitCounts: [:], mailboxCounts: inboxCount.map { [.inbox: $0] } ?? [:], outboxNeedsAnswer: false,
            labels: labelCatalog.places.filter { readAccounts.contains($0.key.lowercased()) })
    }

    /// Reads the unified Inbox's counts again: no sooner than a second after the last reading,
    /// and once more after it if anything changed while it ran. The read is the index's
    /// (`MailIndexReader.counts`, `unread = 1` on its partial index); the main thread only
    /// compares and publishes.
    private func refreshInboxCount() {
        guard !placeObservers.isEmpty else { return }
        guard inboxCountTask == nil else { inboxCountAgain = true; return }
        inboxCountAgain = false
        let wait = max(0, 1 - Date().timeIntervalSince(inboxCountReadAt))
        inboxCountTask = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard let self, !Task.isCancelled else { return }
            self.inboxCountReadAt = Date()
            let request = PageRequest(view: .unified(.inbox), account: nil, filters: [], before: nil, limit: 1,
                                      allowedAccounts: self.readAccounts)
            let counts = try? await MailIndexReader(stores: self.stores).counts(request)
            self.inboxCountTask = nil
            if let counts {
                let value = MailInboxCount.place(unread: counts.unread, total: counts.total)
                if value != self.inboxCount {
                    self.inboxCount = value
                    if self.badges.value.unreadInFirstSplit != value.unread.value {
                        self.badges.value.unreadInFirstSplit = value.unread.value
                        // The launch mirror (12.4): the badge has a number before any store opens.
                        self.badges.value.mirror(to: .standard)
                    }
                    let places = self.places
                    for callback in self.placeObservers.values { callback(places) }
                }
            }
            if self.inboxCountAgain { self.refreshInboxCount() }
        }
    }
    private var observedReadAccounts: Set<String>?
    private var readAccounts: Set<String> { Set(access.connectedAccountIDs.map { $0.lowercased() }) }

    func checkComposerEvidenceAccess(for conversation: MailConversationID) throws {
        try Task.checkCancellation()
        let account = conversation.account.lowercased()
        guard readAccounts.contains(account), access.mailGrant(accountID: account) == .granted else {
            throw MailAccessError.notGranted
        }
    }

    /// The composer receives one account capability fixed by the selected native conversation.
    func composerEvidence(for conversation: MailConversationID, selectedMessageID: String? = nil, query: String? = nil,
                          includeAttachments: Bool = false, matchingParticipants: Bool = false,
                          earlierThreadAttachments: Bool = false, exactTitle: Bool = false,
                          threadAudience: Set<String>? = nil) async throws -> [MailComposerEvidenceItem] {
        try checkComposerEvidenceAccess(for: conversation)
        let ownerAddresses = Set(accounts.flatMap { [$0.id.lowercased()] + $0.identities.map { $0.address.lowercased() } })
        let evidence = try await MailComposerEvidenceReader(stores: stores).read(
            account: conversation.account.lowercased(), thread: conversation.thread, selectedMessageID: selectedMessageID,
            query: query, includeAttachments: includeAttachments, matchingParticipants: matchingParticipants, ownerAddresses: ownerAddresses,
            earlierThreadAttachments: earlierThreadAttachments, exactTitle: exactTitle, threadAudience: threadAudience)
        try checkComposerEvidenceAccess(for: conversation)
        return evidence
    }

    private static let extractableAttachmentMimes: Set<String> = [
        "application/pdf", "text/plain", "text/csv", "text/markdown",
    ]

    private nonisolated static func selectionKey(account: String, thread: String) -> String {
        let identity = MailConversationID(account: account, thread: thread).text
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func viewKey(for mailbox: AssistantMailQuery.Mailbox) -> MailViewKey {
        switch mailbox {
        case .inbox: .unified(.inbox)
        case .sent: .unified(.sent)
        case .drafts: .unified(.draft)
        case .starred: .unified(.starred)
        case .important: .unified(.important)
        case .all: .allMail(account: nil)
        }
    }

    private nonisolated static func sqlSlots(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }

    private nonisolated static func rankRowsBySubject(_ rows: [IndexRow], query: String?) -> [IndexRow] {
        guard let query else { return rows }
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }
        guard !words.isEmpty else { return rows }
        let ranked = rows.enumerated().map { index, row in
            let subject = row.subject.lowercased().split { !$0.isLetter && !$0.isNumber }
            let titleMatches = words.count { word in subject.contains { $0.hasPrefix(word) } }
            let phrase = subject.joined(separator: " ").contains(words.joined(separator: " "))
            return (index: index, score: titleMatches + (phrase ? words.count : 0), row: row)
        }
        return ranked.sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }.map(\.row)
    }

    private nonisolated static func decodeIndexRowBySelectingPK(_ pk: Int64, viewPK: Int64, in db: Database) throws -> IndexRow? {
        try Row.fetchOne(db, sql: """
            SELECT t.thread_pk, a.email, t.gmail_id, v.sort_key, v.tie, v.unread,
                   t.message_count, t.flags, t.subject, t.snippet, t.people, t.people_total,
                   t.labels, t.wake_at, t.returned_at, t.waiting_until, t.pending,
                   t.last_date, t.recipients, t.recipients_total, t.arrival_seq
            FROM view_thread v
            JOIN thread t ON t.thread_pk = v.thread_pk
            JOIN account a ON a.account_pk = t.account_pk
            WHERE v.view_pk = ? AND t.thread_pk = ? AND v.sort_key > 0
            LIMIT 1
            """, arguments: [viewPK, pk]).map(MailIndexReader.decode)
    }

    private func findThreadBySelectionKey(_ key: String, accounts: Set<String>) async throws -> [IndexRow] {
        guard !accounts.isEmpty else { return [] }
        let allViewKey = try MailIndexReader.viewKey(.allMail(account: nil))
        return try await stores.index.read { db in
            guard let viewPK = try Int64.fetchOne(db, sql: "SELECT view_pk FROM view WHERE key=?", arguments: [allViewKey]) else {
                return []
            }
            var predicates = ["v.view_pk = ?", "v.sort_key > 0"]
            var arguments: [(any DatabaseValueConvertible)?] = [viewPK]
            MailIndexReader.constrainAccounts(accounts, predicates: &predicates, arguments: &arguments)
            let candidates = try Row.fetchAll(db, sql: """
                SELECT t.thread_pk, a.email, t.gmail_id
                FROM view_thread v
                JOIN thread t ON t.thread_pk = v.thread_pk
                JOIN account a ON a.account_pk = t.account_pk
                WHERE \(predicates.joined(separator: " AND "))
                """, arguments: StatementArguments(arguments))
            for candidate in candidates {
                let email: String = candidate[1]
                let gmailID: String = candidate[2]
                if Self.selectionKey(account: email, thread: gmailID) == key {
                    let pk: Int64 = candidate[0]
                    return try Self.decodeIndexRowBySelectingPK(pk, viewPK: viewPK, in: db).map { [$0] } ?? []
                }
            }
            return []
        }
    }

    private func matchingThreads(
        _ request: AssistantMailQuery.ListRequest,
        accounts: Set<String>
    ) async throws -> (rows: [IndexRow], hasMore: Bool, nextCursor: String?) {
        guard !accounts.isEmpty else { return ([], false, nil) }
        var liveFilter = LiveFilter(scope: "mail")
        if let q = request.query { liveFilter.terms.append(.init(field: "text", op: "contains", value: q)) }
        if let s = request.sender { liveFilter.terms.append(.init(field: "person", op: "contains", value: s)) }
        if let p = request.period { liveFilter.terms.append(.init(field: "date", op: "in", value: p)) }
        let searchQuery = MailLocalSearchQuery(text: liveFilter.searchExpression, account: nil, limit: request.limit, allowedAccounts: accounts)
        if request.query != nil || request.sender != nil {
            guard searchQuery.match != nil else { return ([], false, nil) }
        }
        let dateInterval = request.period != nil ? liveFilter.interval(now: clock.now, calendar: .current) : nil
        let targetViewKey = try MailIndexReader.viewKey(Self.viewKey(for: request.mailbox ?? .all))
        return try await stores.index.read { db in
            guard let viewPK = try Int64.fetchOne(db, sql: "SELECT view_pk FROM view WHERE key=?", arguments: [targetViewKey]) else {
                return ([], false, nil)
            }
            var predicates = ["v.view_pk = ?", "v.sort_key > 0"]
            var arguments: [(any DatabaseValueConvertible)?] = [viewPK]
            MailIndexReader.constrainAccounts(accounts, predicates: &predicates, arguments: &arguments)
            if let ftsMatch = searchQuery.match {
                predicates.append("""
                    t.thread_pk IN (
                        SELECT DISTINCT m_fts.thread_pk
                        FROM mail_header_search
                        JOIN message m_fts ON m_fts.msg_pk = mail_header_search.rowid
                        WHERE mail_header_search MATCH ? AND m_fts.vis = 0
                    )
                    """)
                arguments.append(ftsMatch)
            }
            if let dateInterval {
                predicates.append("t.last_date >= ? AND t.last_date < ?")
                arguments += [Int64(dateInterval.start.timeIntervalSince1970 * 1000), Int64(dateInterval.end.timeIntervalSince1970 * 1000)]
            }
            if let unread = request.unread {
                predicates.append(unread ? "v.unread = 1" : "v.unread = 0")
            }
            if request.hasAttachment == true {
                predicates.append("(t.flags & ?) != 0")
                arguments.append(MailThreadFlags.hasAttachment.rawValue)
            }
            if let label = request.label {
                predicates.append("""
                    EXISTS (
                        SELECT 1 FROM message m_lbl
                        JOIN message_label ml_lbl ON ml_lbl.msg_pk = m_lbl.msg_pk
                        JOIN label l_lbl ON l_lbl.label_pk = ml_lbl.label_pk
                        WHERE m_lbl.thread_pk = t.thread_pk AND m_lbl.vis = 0
                          AND upper(l_lbl.gmail_id) NOT IN ('SPAM', 'TRASH')
                          AND (lower(l_lbl.name) = lower(?) OR lower(l_lbl.gmail_id) = lower(?))
                    )
                    """)
                arguments += [label, label]
            }
            if let before = request.before {
                predicates.append("(v.sort_key, v.tie) < (?, ?)")
                arguments += [before.sortKey, before.tie]
            }
            arguments.append(request.limit + 1)
            let fetched = try Row.fetchAll(db, sql: """
                SELECT t.thread_pk, a.email, t.gmail_id, v.sort_key, v.tie, v.unread,
                       t.message_count, t.flags, t.subject, t.snippet, t.people, t.people_total,
                       t.labels, t.wake_at, t.returned_at, t.waiting_until, t.pending,
                       t.last_date, t.recipients, t.recipients_total, t.arrival_seq
                FROM view_thread v
                JOIN thread t ON t.thread_pk = v.thread_pk
                JOIN account a ON a.account_pk = t.account_pk
                WHERE \(predicates.joined(separator: " AND "))
                ORDER BY v.sort_key DESC, v.tie DESC
                LIMIT ?
                """, arguments: StatementArguments(arguments)).map(MailIndexReader.decode)
            let hasMore = fetched.count > request.limit
            var slice = Array(fetched.prefix(request.limit))
            if !hasMore && request.before == nil, request.query != nil {
                slice = Self.rankRowsBySubject(slice, query: request.query)
            }
            let nextCursor = hasMore ? slice.last.map { AssistantMailQuery.encodeKeysetCursor(sortKey: $0.sortKey, tie: $0.tie) } : nil
            return (slice, hasMore, nextCursor)
        }
    }

    /// One bounded read of the retained header index. Never asks Gmail or reads message bodies.
    func assistantSearch(_ filter: LiveFilter) async throws -> [IndexRow] {
        let accounts = readAccounts
        guard !accounts.isEmpty else { throw MailAccessError.notGranted }
        let found = try await MailIndexReader(stores: stores).search(
            MailLocalSearchQuery(text: filter.searchExpression, account: nil, limit: filter.text.isEmpty ? 6 : 24, allowedAccounts: accounts))
        try Task.checkCancellation()
        guard accounts == readAccounts else { throw MailAccessError.notGranted }
        return Array(Self.rankRowsBySubject(found, query: filter.text).prefix(6))
    }

    private static func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw CancellationError()
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    private func buildRemoteGmailQuery(
        query: String?,
        sender: String?,
        mailbox: AssistantMailQuery.Mailbox?,
        label: String?,
        hasAttachment: Bool?
    ) -> String? {
        var parts: [String] = []
        if let query, !query.isEmpty {
            let words = query.split(whereSeparator: \.isWhitespace).compactMap { MailGmailQuery.word(String($0)) }
            parts.append(contentsOf: words)
        }
        if let sender, let phrase = MailGmailQuery.phrase(sender) {
            parts.append("from:" + phrase)
        }
        if let label, let phrase = MailGmailQuery.phrase(label) {
            parts.append("label:" + phrase)
        }
        if hasAttachment == true {
            parts.append("has:attachment")
        }
        switch mailbox {
        case .inbox: parts.append("in:inbox")
        case .sent: parts.append("in:sent")
        case .starred: parts.append("is:starred")
        case .important: parts.append("is:important")
        case .drafts: return nil
        case .all, .none: break
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " ")
    }

    private func assistantRemoteSearch(
        query: String?,
        sender: String?,
        mailbox: AssistantMailQuery.Mailbox?,
        label: String?,
        hasAttachment: Bool?,
        limit: Int,
        accounts: Set<String>
    ) async -> Bool {
        guard deliveryRuns, mailbox != .drafts,
              let gmailQuery = buildRemoteGmailQuery(query: query, sender: sender, mailbox: mailbox, label: label, hasAttachment: hasAttachment) else {
            return false
        }
        let targetAccounts = accounts.filter { access.mailGrant(accountID: $0) == .granted }.sorted()
        guard !targetAccounts.isEmpty else { return false }
        let api = self.api
        let access = self.access
        let writer = self.writer
        let stores = self.stores
        let maxList = min(15, max(5, limit))
        do {
            return try await Self.withTimeout(seconds: 8) {
                var importedAny = false
                for account in targetAccounts {
                    try Task.checkCancellation()
                    let token = try await access.mailAccessToken(accountID: account).value
                    let page = try await MailGmailSearch.paced {
                        try await api.listMessages(
                            token: token,
                            labelIDs: [],
                            query: gmailQuery,
                            includeSpamTrash: false,
                            pageToken: nil,
                            maxResults: maxList
                        )
                    }
                    try Task.checkCancellation()
                    let refs = (page.messages ?? []).compactMap { ref -> (id: String, thread: String)? in
                        guard let id = ref.id, !id.isEmpty, let thread = ref.threadId, !thread.isEmpty else { return nil }
                        return (id, thread)
                    }
                    guard !refs.isEmpty else { continue }
                    let candidateIDs = refs.map(\.id)
                    let heldIDs: Set<String> = try await stores.index.read { db in
                        let slots = Array(repeating: "?", count: candidateIDs.count).joined(separator: ",")
                        let existing = try String.fetchAll(db, sql: """
                            SELECT m.gmail_id FROM message m
                            JOIN account a ON a.account_pk = m.account_pk
                            WHERE a.email = ? AND m.gmail_id IN (\(slots))
                            """, arguments: StatementArguments([account] + candidateIDs))
                        return Set(existing)
                    }
                    let missing = refs.filter { !heldIDs.contains($0.id) }.prefix(8)
                    var fetched: [FetchedMessage] = []
                    for hit in missing {
                        try Task.checkCancellation()
                        do {
                            let wire = try await MailGmailSearch.paced {
                                try await api.message(token: token, id: hit.id, format: .header)
                            }
                            if wire.id == hit.id {
                                fetched.append(FetchedMessage(wire: wire, floor: 0, headers: MessageHeaders(payload: wire.payload), structure: nil))
                            }
                        } catch GmailError.notFound {
                            continue
                        }
                    }
                    if !fetched.isEmpty {
                        _ = try await writer.transact { db in
                            var change = MailStoreChange()
                            for message in fetched {
                                change.formUnion(try MailMessageImporter.apply(message, account: account, myAddresses: [account], in: db))
                            }
                            return change
                        }
                        importedAny = true
                    }
                }
                return importedAny
            }
        } catch {
            return false
        }
    }

    func assistantSearchMail(_ request: AssistantMailQuery.ListRequest) async throws -> (rows: [IndexRow], hasMore: Bool, nextCursor: String?, searchedRemote: Bool) {
        let accounts = readAccounts
        guard !accounts.isEmpty else { throw MailAccessError.notGranted }
        var result = try await matchingThreads(request, accounts: accounts)
        try Task.checkCancellation()
        var searchedRemote = false
        let shouldTryRemote = request.before == nil && request.mailbox != .drafts && (
            request.includeRemote == true ||
            (request.includeRemote != false && result.rows.isEmpty && (request.query != nil || request.sender != nil))
        )
        if shouldTryRemote {
            let imported = await assistantRemoteSearch(
                query: request.query,
                sender: request.sender,
                mailbox: request.mailbox,
                label: request.label,
                hasAttachment: request.hasAttachment,
                limit: request.limit,
                accounts: accounts
            )
            searchedRemote = true
            try Task.checkCancellation()
            if imported {
                result = try await matchingThreads(request, accounts: accounts)
            }
        }
        guard accounts == readAccounts else { throw MailAccessError.notGranted }
        return (rows: result.rows, hasMore: result.hasMore, nextCursor: result.nextCursor, searchedRemote: searchedRemote)
    }

    struct AssistantInboxEvidence: Encodable {
        struct Thread: Encodable {
            let subject: String
            let snippet: String
            let date: String
            let unread: Bool
            let latestMessageIsMine: Bool
            let selectionKey: String
            let sender: String
            let hasAttachment: Bool
            let messageCount: Int
        }
        let mailbox: String
        let threads: [Thread]
        let returnedCount: Int
        let hasMore: Bool
        let nextCursor: String?
        let pagination: String?
    }

    func assistantInbox(unread: Bool) async throws -> AssistantInboxEvidence {
        let request = AssistantMailQuery.ListRequest(
            mailbox: .inbox,
            query: nil,
            sender: nil,
            period: nil,
            unread: unread ? true : nil,
            hasAttachment: nil,
            label: nil,
            limit: 12,
            before: nil
        )
        return try await assistantListMail(request)
    }

    nonisolated static func displayPerson(for row: IndexRow, mailbox: AssistantMailQuery.Mailbox?) -> String {
        let person: SummaryPerson? = (mailbox == .sent || mailbox == .drafts)
            ? (row.recipients.first ?? row.people.first)
            : (row.people.first(where: { !$0.isMe }) ?? row.people.first ?? row.recipients.first)
        return String(((person?.n?.isEmpty == false ? person?.n : person?.a) ?? "").prefix(100))
    }

    func assistantListMail(_ request: AssistantMailQuery.ListRequest) async throws -> AssistantInboxEvidence {
        let accounts = readAccounts
        guard !accounts.isEmpty else { throw MailAccessError.notGranted }
        let normalized = AssistantMailQuery.ListRequest(
            mailbox: request.mailbox ?? .inbox,
            query: request.query,
            sender: request.sender,
            period: request.period,
            unread: request.unread,
            hasAttachment: request.hasAttachment,
            label: request.label,
            limit: request.limit,
            before: request.before
        )
        let result = try await matchingThreads(normalized, accounts: accounts)
        try Task.checkCancellation()
        guard accounts == readAccounts else { throw MailAccessError.notGranted }
        let box = normalized.mailbox ?? .inbox
        let mapped = result.rows.map { row in
            let displayPerson = Self.displayPerson(for: row, mailbox: box)
            return AssistantInboxEvidence.Thread(
                subject: String(row.subject.prefix(160)),
                snippet: String(row.snippet.prefix(240)),
                date: Date(timeIntervalSince1970: Double(row.lastDate) / 1000).ISO8601Format(),
                unread: row.unread,
                latestMessageIsMine: row.flags.contains(.lastIsMine),
                selectionKey: Self.selectionKey(account: row.account, thread: row.thread),
                sender: displayPerson,
                hasAttachment: row.flags.contains(.hasAttachment),
                messageCount: row.messageCount
            )
        }
        return AssistantInboxEvidence(
            mailbox: box.rawValue,
            threads: mapped,
            returnedCount: mapped.count,
            hasMore: result.hasMore,
            nextCursor: result.nextCursor,
            pagination: AssistantMailQuery.paginationNote(
                hasMore: result.hasMore,
                nextCursor: result.nextCursor,
                returnedCount: mapped.count,
                tool: "read_mail_inbox"
            )
        )
    }

    struct AssistantThreadEvidence: Encodable {
        struct Message: Encodable {
            let sender: String
            let sent: String
            let text: String
            let coverage: String
            let isDraft: Bool
        }
        struct Choice: Encodable {
            let key: String
            let detail: String
        }
        struct AttachmentSummary: Encodable {
            let filename: String
            let mimeType: String
            let cached: Bool
            let extractable: Bool
            let sizeBytes: Int?
        }
        struct ThreadDetail: Encodable {
            let subject: String
            let selectionKey: String
            let messages: [Message]
            let moreMessages: Bool
            let nextCursor: String?
            let attachments: [AttachmentSummary]
        }
        let matches: [String]
        let choices: [Choice]
        let messages: [Message]
        let moreMessages: Bool
        let hasMoreMessages: Bool
        let nextCursor: String?
        let pagination: String?
        let attachments: [AttachmentSummary]
        let threads: [ThreadDetail]?
        let searchedRemote: Bool?
        let source: String?
    }

    /// Read unambiguous thread(s) or compare up to 4 threads. Raw HTML is never loaded.
    func assistantThreadEvidence(_ filter: LiveFilter, selectionKey: String? = nil) async throws -> AssistantThreadEvidence {
        let query = filter.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = AssistantMailQuery.ThreadRequest(
            query: query.isEmpty ? nil : query,
            sender: filter.value("person"),
            selectionKey: selectionKey,
            mailbox: nil,
            label: nil,
            hasAttachment: nil,
            includeDrafts: false,
            maxThreads: 1,
            messageLimit: 4,
            messageOffset: 0,
            includeAttachmentsList: true
        )
        return try await assistantThreadEvidence(request)
    }

    private func resolveThreadCandidates(
        selectionKey: String?,
        query: String?,
        sender: String?,
        mailbox: AssistantMailQuery.Mailbox?,
        label: String?,
        hasAttachment: Bool?,
        limit: Int,
        accounts: Set<String>
    ) async throws -> [(row: IndexRow, key: String)] {
        let found: [IndexRow]
        if let selectionKey,
           query == nil, sender == nil, mailbox == nil, label == nil, hasAttachment != true {
            found = try await findThreadBySelectionKey(selectionKey, accounts: accounts)
        } else {
            let listRequest = AssistantMailQuery.ListRequest(
                mailbox: mailbox,
                query: query,
                sender: sender,
                period: nil,
                unread: nil,
                hasAttachment: hasAttachment,
                label: label,
                limit: (query != nil || sender != nil) ? 24 : max(6, limit),
                before: nil
            )
            let raw = try await matchingThreads(listRequest, accounts: accounts).rows
            let ranked = Self.rankRowsBySubject(raw, query: query)
            found = Array(ranked.prefix((query != nil || sender != nil) ? 6 : max(6, limit)))
        }
        return found.map { (row: $0, key: Self.selectionKey(account: $0.account, thread: $0.thread)) }
            .filter { selectionKey == nil || $0.key == selectionKey }
    }

    private static func makeChoices(_ items: [(row: IndexRow, key: String)]) -> [AssistantThreadEvidence.Choice] {
        items.map { item in
            let date = Date(timeIntervalSince1970: Double(item.row.lastDate) / 1000)
            let person = item.row.people.first(where: { !$0.isMe }) ?? item.row.people.first
            let sender = String(((person?.n?.isEmpty == false ? person?.n : person?.a) ?? "").prefix(100))
            return AssistantThreadEvidence.Choice(
                key: item.key,
                detail: [sender, date.formatted(date: .abbreviated, time: .shortened)]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
            )
        }
    }

    private static func isExtractableAttachment(filename: String, mimeType: String) -> Bool {
        guard extractableAttachmentMimes.contains(mimeType.lowercased()) else { return false }
        let kind = MailAttachmentKind.of(name: filename, mimeType: mimeType)
        return !kind.isProgram && kind.nameSays == nil
    }

    func assistantThreadEvidence(_ request: AssistantMailQuery.ThreadRequest) async throws -> AssistantThreadEvidence {
        let accounts = readAccounts
        guard !accounts.isEmpty else { throw MailAccessError.notGranted }
        var matches = try await resolveThreadCandidates(
            selectionKey: request.selectionKey,
            query: request.query,
            sender: request.sender,
            mailbox: request.mailbox,
            label: request.label,
            hasAttachment: request.hasAttachment,
            limit: request.maxThreads,
            accounts: accounts
        )
        var searchedRemote = false
        let shouldTryRemote = request.selectionKey == nil && request.mailbox != .drafts && !request.includeDrafts && (
            request.includeRemote == true ||
            (request.includeRemote != false && matches.isEmpty && (request.query != nil || request.sender != nil))
        )
        var remoteImported = false
        if shouldTryRemote {
            searchedRemote = true
            remoteImported = await assistantRemoteSearch(
                query: request.query,
                sender: request.sender,
                mailbox: request.mailbox,
                label: request.label,
                hasAttachment: request.hasAttachment,
                limit: 8,
                accounts: accounts
            )
            try Task.checkCancellation()
            if remoteImported {
                matches = try await resolveThreadCandidates(
                    selectionKey: nil,
                    query: request.query,
                    sender: request.sender,
                    mailbox: request.mailbox,
                    label: request.label,
                    hasAttachment: request.hasAttachment,
                    limit: request.maxThreads,
                    accounts: accounts
                )
            }
        }
        let titles = matches.map { String($0.row.subject.prefix(160)) }
        let choices = Self.makeChoices(matches)
        guard !matches.isEmpty else {
            return .init(matches: [], choices: [], messages: [], moreMessages: false, hasMoreMessages: false, nextCursor: nil, pagination: nil, attachments: [], threads: nil, searchedRemote: searchedRemote ? true : nil, source: remoteImported ? "gmail_live" : "local")
        }
        if matches.count > 1 && request.maxThreads == 1 {
            return .init(matches: titles, choices: choices, messages: [], moreMessages: false, hasMoreMessages: false, nextCursor: nil, pagination: nil, attachments: [], threads: nil, searchedRemote: searchedRemote ? true : nil, source: remoteImported ? "gmail_live" : "local")
        }

        if (remoteImported || request.includeRemote == true) && matches.count == 1, let onlyMatch = matches.first?.row, deliveryRuns {
            let convID = MailConversationID(account: onlyMatch.account, thread: onlyMatch.thread)
            let loader = self.conversationLoader
            _ = try? await Self.withTimeout(seconds: 6) {
                let ids = try await loader.thread(convID)
                for msgID in ids.prefix(min(4, request.messageLimit)) {
                    try Task.checkCancellation()
                    try? await loader.body(msgID)
                }
                return true
            }
            try Task.checkCancellation()
        }

        let targets = Array(matches.prefix(request.maxThreads))
        var details: [AssistantThreadEvidence.ThreadDetail] = []
        for target in targets {
            let match = target.row
            let draftPredicate = request.includeDrafts
                ? ""
                : " AND NOT EXISTS (SELECT 1 FROM message_label ml JOIN label l ON ml.label_pk=l.label_pk WHERE ml.msg_pk=m.msg_pk AND l.gmail_id='DRAFT')"
            let (headers, allMessageIDs) = try await stores.index.read { db in
                let rows = try Row.fetchAll(db, sql: """
                    SELECT m.gmail_id, m.internal_date, m.from_name, m.from_addr, m.snippet,
                           EXISTS (
                               SELECT 1 FROM message_label ml JOIN label l ON ml.label_pk=l.label_pk
                               WHERE ml.msg_pk=m.msg_pk AND l.gmail_id='DRAFT'
                           ) AS is_draft
                    FROM message m
                    WHERE m.thread_pk=? AND m.vis=0 \(draftPredicate)
                    ORDER BY m.internal_date DESC
                    LIMIT ? OFFSET ?
                    """, arguments: [match.threadPK, request.messageLimit + 1, request.messageOffset]).map { row in
                        (id: row["gmail_id"] as String, date: row["internal_date"] as Int64,
                         name: (row["from_name"] as String?) ?? (row["from_addr"] as String?) ?? "Unknown sender",
                         snippet: (row["snippet"] as String?) ?? "",
                         isDraft: (row["is_draft"] as Int64? ?? 0) != 0)
                    }
                let allIDs: [String] = request.includeAttachmentsList
                    ? try String.fetchAll(db, sql: """
                        SELECT m.gmail_id FROM message m
                        WHERE m.thread_pk=? AND m.vis=0 \(draftPredicate)
                        """, arguments: [match.threadPK])
                    : []
                return (rows, allIDs)
            }
            var evidence: [AssistantThreadEvidence.Message] = []
            for header in headers.prefix(request.messageLimit) {
                try Task.checkCancellation()
                guard accounts == readAccounts else { throw MailAccessError.notGranted }
                let prepared = try await MailBlobStore(stores: stores).prepared(account: match.account, messageID: header.id)?.body
                let plain: MailText?
                switch prepared {
                case .text(let value, _, _), .designed(_, _, _, let value, _): plain = value
                default: plain = nil
                }
                var excerpt = ""
                if let plain {
                    for block in plain.blocks {
                        switch block.kind {
                        case .quote, .fineprint: continue
                        default: break
                        }
                        for run in block.runs where excerpt.count < 1000 {
                            excerpt += run.text.prefix(1000 - excerpt.count)
                        }
                        if excerpt.count >= 1000 { break }
                        excerpt += "\n"
                    }
                }
                let preparedText = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
                let date = Date(timeIntervalSince1970: Double(header.date) / 1000)
                evidence.append(.init(
                    sender: String(header.name.prefix(100)),
                    sent: date.ISO8601Format(),
                    text: preparedText.isEmpty ? String(header.snippet.prefix(400)) : preparedText,
                    coverage: preparedText.isEmpty ? "header snippet only" : "cached excerpt",
                    isDraft: header.isDraft
                ))
            }

            var attachments: [AssistantThreadEvidence.AttachmentSummary] = []
            if request.includeAttachmentsList, !allMessageIDs.isEmpty {
                let slots = Self.sqlSlots(allMessageIDs.count)
                let attRows = try await stores.blobs.read { db in
                    try Row.fetchAll(db, sql: """
                        SELECT filename, declared_mime, sniffed_mime, state, bytes
                        FROM attachment
                        WHERE account=? AND gmail_id IN (\(slots)) AND inline=0
                        ORDER BY gmail_id, part_id
                        LIMIT 20
                        """, arguments: StatementArguments([match.account] + allMessageIDs))
                }
                for att in attRows {
                    let filename = (att["filename"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard !filename.isEmpty else { continue }
                    let sniffed = (att["sniffed_mime"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let declared = (att["declared_mime"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let mime = sniffed.isEmpty ? (declared.isEmpty ? "application/octet-stream" : declared) : sniffed
                    let cached = (att["state"] as Int64? ?? 0) == 1
                    let sizeBytes = (att["bytes"] as Int64?).map { Int($0) }
                    attachments.append(.init(
                        filename: filename,
                        mimeType: mime,
                        cached: cached,
                        extractable: Self.isExtractableAttachment(filename: filename, mimeType: mime),
                        sizeBytes: sizeBytes
                    ))
                }
            }

            let hasMore = headers.count > request.messageLimit
            let nextCursor = hasMore ? AssistantMailQuery.encodeMessageCursor(offset: request.messageOffset + request.messageLimit) : nil
            details.append(.init(
                subject: String(match.subject.prefix(160)),
                selectionKey: target.key,
                messages: evidence,
                moreMessages: hasMore,
                nextCursor: nextCursor,
                attachments: attachments
            ))
        }

        try Task.checkCancellation()
        guard accounts == readAccounts else { throw MailAccessError.notGranted }
        let primary = details[0]
        return .init(
            matches: titles,
            choices: details.count == 1 ? matches.map { .init(key: $0.key, detail: "") } : choices,
            messages: primary.messages,
            moreMessages: primary.moreMessages,
            hasMoreMessages: primary.moreMessages,
            nextCursor: primary.nextCursor,
            pagination: AssistantMailQuery.paginationNote(
                hasMore: primary.moreMessages,
                nextCursor: primary.nextCursor,
                returnedCount: primary.messages.count,
                tool: "read_mail_thread"
            ),
            attachments: primary.attachments,
            threads: request.maxThreads > 1 ? details : nil,
            searchedRemote: searchedRemote ? true : nil,
            source: remoteImported ? "gmail_live" : "local"
        )
    }

    struct AssistantAttachmentEvidence: Encodable {
        struct ExtractedFile: Encodable {
            let filename: String
            let mimeType: String
            let status: String
            let text: String?
            let coverage: String
            let sender: String
            let sent: String
            let subject: String
            let downloadedNow: Bool?
        }
        let matches: [String]
        let choices: [AssistantThreadEvidence.Choice]
        let attachments: [ExtractedFile]
    }

    func assistantAttachmentEvidence(_ request: AssistantMailQuery.AttachmentRequest) async throws -> AssistantAttachmentEvidence {
        let accounts = readAccounts
        guard !accounts.isEmpty else { throw MailAccessError.notGranted }
        let matches: [(row: IndexRow, key: String)]
        if request.selectionKey != nil || request.query != nil || request.sender != nil {
            matches = try await resolveThreadCandidates(
                selectionKey: request.selectionKey,
                query: request.query,
                sender: request.sender,
                mailbox: nil,
                label: nil,
                hasAttachment: request.filename == nil && request.query == nil ? nil : true,
                limit: 6,
                accounts: accounts
            )
        } else if let filename = request.filename {
            let escaped = filename.lowercased()
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            let sortedAccounts = accounts.sorted()
            let accountSlots = Self.sqlSlots(sortedAccounts.count)
            let blobHits = try await stores.blobs.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT DISTINCT account, gmail_id
                    FROM attachment
                    WHERE account IN (\(accountSlots)) AND inline = 0
                      AND filename IS NOT NULL AND lower(filename) LIKE ? ESCAPE '\\'
                    LIMIT 60
                    """, arguments: StatementArguments(sortedAccounts + ["%\(escaped)%"]))
            }
            if blobHits.isEmpty {
                matches = []
            } else {
                let allViewKey = try MailIndexReader.viewKey(.allMail(account: nil))
                let rows = try await stores.index.read { db -> [IndexRow] in
                    guard let viewPK = try Int64.fetchOne(db, sql: "SELECT view_pk FROM view WHERE key=?", arguments: [allViewKey]) else {
                        return []
                    }
                    let msgPreds = Array(repeating: "(a.email = ? AND m.gmail_id = ?)", count: blobHits.count).joined(separator: " OR ")
                    var args: [(any DatabaseValueConvertible)?] = [viewPK]
                    for hit in blobHits {
                        args.append(hit["account"] as String)
                        args.append(hit["gmail_id"] as String)
                    }
                    return try Row.fetchAll(db, sql: """
                        SELECT DISTINCT t.thread_pk, a.email, t.gmail_id, v.sort_key, v.tie, v.unread,
                               t.message_count, t.flags, t.subject, t.snippet, t.people, t.people_total,
                               t.labels, t.wake_at, t.returned_at, t.waiting_until, t.pending,
                               t.last_date, t.recipients, t.recipients_total, t.arrival_seq
                        FROM view_thread v
                        JOIN thread t ON t.thread_pk = v.thread_pk
                        JOIN account a ON a.account_pk = t.account_pk
                        JOIN message m ON m.thread_pk = t.thread_pk
                        WHERE v.view_pk = ? AND v.sort_key > 0 AND m.vis = 0
                          AND NOT EXISTS (
                              SELECT 1 FROM message_label ml JOIN label l ON ml.label_pk = l.label_pk
                              WHERE ml.msg_pk = m.msg_pk AND l.gmail_id = 'DRAFT'
                          )
                          AND (\(msgPreds))
                        ORDER BY v.sort_key DESC, v.tie DESC
                        LIMIT 6
                        """, arguments: StatementArguments(args)).map(MailIndexReader.decode)
                }
                matches = rows.map { (row: $0, key: Self.selectionKey(account: $0.account, thread: $0.thread)) }
            }
        } else {
            matches = []
        }

        // If `hasAttachment: true` missed a test/fixture thread whose attachment row wasn't reflected in flags,
        // fall back once without `hasAttachment` when query/sender/selectionKey was supplied.
        let resolvedMatches: [(row: IndexRow, key: String)]
        if matches.isEmpty && (request.selectionKey != nil || request.query != nil || request.sender != nil) {
            resolvedMatches = try await resolveThreadCandidates(
                selectionKey: request.selectionKey,
                query: request.query,
                sender: request.sender,
                mailbox: nil,
                label: nil,
                hasAttachment: nil,
                limit: 6,
                accounts: accounts
            )
        } else {
            resolvedMatches = matches
        }

        let titles = resolvedMatches.map { String($0.row.subject.prefix(160)) }
        let choices = Self.makeChoices(resolvedMatches)
        guard !resolvedMatches.isEmpty else {
            return .init(matches: [], choices: [], attachments: [])
        }
        guard resolvedMatches.count == 1, let match = resolvedMatches.first?.row else {
            return .init(matches: titles, choices: choices, attachments: [])
        }

        let messageRows = try await stores.index.read { db in
            try Row.fetchAll(db, sql: """
                SELECT m.gmail_id, m.internal_date, m.from_name, m.from_addr
                FROM message m
                WHERE m.thread_pk=? AND m.vis=0 AND NOT EXISTS (
                    SELECT 1 FROM message_label ml JOIN label l ON ml.label_pk=l.label_pk
                    WHERE ml.msg_pk=m.msg_pk AND l.gmail_id='DRAFT'
                )
                ORDER BY m.internal_date DESC
                """, arguments: [match.threadPK]).map { row in
                    (id: row["gmail_id"] as String,
                     date: row["internal_date"] as Int64,
                     sender: (row["from_name"] as String?) ?? (row["from_addr"] as String?) ?? "Unknown sender")
                }
        }
        guard !messageRows.isEmpty else {
            return .init(matches: titles, choices: choices, attachments: [])
        }
        let headerByID = Dictionary(uniqueKeysWithValues: messageRows.map { ($0.id, $0) })
        let msgIDs = messageRows.map(\.id)
        let msgSlots = Self.sqlSlots(msgIDs.count)
        let blobRows = try await stores.blobs.read { db in
            try Row.fetchAll(db, sql: """
                SELECT gmail_id, part_id, filename, declared_mime, sniffed_mime, state, path, bytes, size
                FROM attachment
                WHERE account=? AND gmail_id IN (\(msgSlots)) AND inline=0
                ORDER BY part_id
                """, arguments: StatementArguments([match.account] + msgIDs))
        }

        var extractedFiles: [AssistantAttachmentEvidence.ExtractedFile] = []
        let subject = String(match.subject.prefix(160))
        for row in blobRows {
            guard extractedFiles.count < 3 else { break }
            let messageID: String = row["gmail_id"]
            let partID: String = row["part_id"]
            guard let msgHeader = headerByID[messageID] else { continue }
            let filename = ((row["filename"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "attachment"
            if let needle = request.filename, !filename.localizedCaseInsensitiveContains(needle) { continue }
            var sniffed = (row["sniffed_mime"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var declared = (row["declared_mime"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var effectiveMime = sniffed.isEmpty ? (declared.isEmpty ? "application/octet-stream" : declared) : sniffed
            var state = row["state"] as Int64? ?? 0
            var path = row["path"] as String? ?? ""
            var bytes = row["bytes"] as Int64?
            let declaredSize = row["size"] as Int64?
            let sent = Date(timeIntervalSince1970: Double(msgHeader.date) / 1000).ISO8601Format()
            let sender = String(msgHeader.sender.prefix(100))
            var downloadedNow: Bool? = nil

            if state != 1 || path.isEmpty {
                if !request.download {
                    extractedFiles.append(.init(
                        filename: filename, mimeType: effectiveMime, status: "not_downloaded", text: nil,
                        coverage: "Not downloaded locally yet. Call read_mail_attachments with download: true to fetch it on demand.",
                        sender: sender, sent: sent, subject: subject, downloadedNow: nil
                    ))
                    continue
                }
                guard access.mailGrant(accountID: match.account.lowercased()) == .granted else {
                    extractedFiles.append(.init(
                        filename: filename, mimeType: effectiveMime, status: "download_failed", text: nil,
                        coverage: "Email permission is required to download this attachment.",
                        sender: sender, sent: sent, subject: subject, downloadedNow: nil
                    ))
                    continue
                }
                if let size = bytes ?? declaredSize, size > 5_242_880 {
                    extractedFiles.append(.init(
                        filename: filename, mimeType: effectiveMime, status: "too_large", text: nil,
                        coverage: "Attachment exceeds the 5 MB on-demand download limit.",
                        sender: sender, sent: sent, subject: subject, downloadedNow: nil
                    ))
                    continue
                }
                let mailMsgID = MailMessageID(account: match.account, message: messageID)
                let hasStructure = (try? await stores.blobs.read { db in
                    try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM content WHERE account=? AND gmail_id=? AND structure IS NOT NULL)",
                                      arguments: [match.account.lowercased(), messageID])
                }) ?? false
                if !hasStructure {
                    let loader = self.conversationLoader
                    _ = try? await Self.withTimeout(seconds: 6) {
                        try await loader.body(mailMsgID)
                        return true
                    }
                }
                try Task.checkCancellation()
                do {
                    _ = try await attachmentFetcher.file(for: MailAttachmentID(message: mailMsgID, part: partID), deadline: 15)
                    downloadedNow = true
                } catch MailAttachmentFetcher.Failure.tooLarge {
                    extractedFiles.append(.init(
                        filename: filename, mimeType: effectiveMime, status: "too_large", text: nil,
                        coverage: "Attachment exceeds the on-demand download size limit.",
                        sender: sender, sent: sent, subject: subject, downloadedNow: nil
                    ))
                    continue
                } catch {
                    extractedFiles.append(.init(
                        filename: filename, mimeType: effectiveMime, status: "download_failed", text: nil,
                        coverage: "Couldn’t download this attachment right now; try again when online or open the email in Email.",
                        sender: sender, sent: sent, subject: subject, downloadedNow: nil
                    ))
                    continue
                }
                if let refreshed = try await stores.blobs.read({ db in
                    try Row.fetchOne(db, sql: """
                        SELECT declared_mime, sniffed_mime, state, path, bytes
                        FROM attachment WHERE account=? AND gmail_id=? AND part_id=?
                        """, arguments: [match.account, messageID, partID])
                }) {
                    sniffed = (refreshed["sniffed_mime"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? sniffed
                    declared = (refreshed["declared_mime"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? declared
                    effectiveMime = sniffed.isEmpty ? (declared.isEmpty ? effectiveMime : declared) : sniffed
                    state = refreshed["state"] as Int64? ?? state
                    path = refreshed["path"] as String? ?? path
                    bytes = refreshed["bytes"] as Int64? ?? bytes
                }
            }
            if state != 1 || path.isEmpty {
                extractedFiles.append(.init(
                    filename: filename, mimeType: effectiveMime, status: "download_failed", text: nil,
                    coverage: "Attachment download did not complete; try opening the email in Email.",
                    sender: sender, sent: sent, subject: subject, downloadedNow: downloadedNow
                ))
                continue
            }
            if let bytes, bytes <= 0 || bytes > 524_288 {
                extractedFiles.append(.init(
                    filename: filename, mimeType: effectiveMime, status: "too_large", text: nil,
                    coverage: downloadedNow == true
                        ? "Attachment was downloaded but exceeds the 512 KB on-device text extraction limit."
                        : "Attachment exceeds the 512 KB on-device text extraction limit.",
                    sender: sender, sent: sent, subject: subject, downloadedNow: downloadedNow
                ))
                continue
            }
            if bytes == nil {
                extractedFiles.append(.init(
                    filename: filename, mimeType: effectiveMime, status: "unreadable", text: nil,
                    coverage: "The cached attachment size is unknown and couldn’t be read.",
                    sender: sender, sent: sent, subject: subject, downloadedNow: downloadedNow
                ))
                continue
            }
            guard Self.extractableAttachmentMimes.contains(effectiveMime.lowercased()) else {
                extractedFiles.append(.init(
                    filename: filename, mimeType: effectiveMime, status: "unsupported", text: nil,
                    coverage: "Only cached .txt, .csv, .md, and .pdf attachments can be read on this device.",
                    sender: sender, sent: sent, subject: subject, downloadedNow: downloadedNow
                ))
                continue
            }
            try Task.checkCancellation()
            if let text = MailComposerEvidenceReader.attachmentText(
                root: stores.directories.attachments,
                account: match.account,
                message: messageID,
                filename: filename,
                mime: effectiveMime,
                path: path,
                maxChars: request.maxChars,
                maxPages: 6
            ) {
                extractedFiles.append(.init(
                    filename: filename, mimeType: effectiveMime, status: "extracted", text: text,
                    coverage: downloadedNow == true ? "downloaded and extracted attachment excerpt" : "cached attachment excerpt",
                    sender: sender, sent: sent, subject: subject, downloadedNow: downloadedNow
                ))
            } else {
                extractedFiles.append(.init(
                    filename: filename, mimeType: effectiveMime, status: "unreadable", text: nil,
                    coverage: "The cached attachment could not be read as text on this device.",
                    sender: sender, sent: sent, subject: subject, downloadedNow: downloadedNow
                ))
            }
        }
        try Task.checkCancellation()
        guard accounts == readAccounts else { throw MailAccessError.notGranted }
        return .init(matches: titles, choices: choices, attachments: extractedFiles)
    }

    func cachedFirstPage(_ scope: MailScope) -> MailListSnapshot? {
        guard observedReadAccounts == readAccounts else { return nil }
        return firstPages[scope]
    }
    func observeList(_ scope: MailScope, limit: Int, _ onChange: @escaping @MainActor (MailListSnapshot) -> Void) -> MailObservation {
        let id = UUID()
        subscriptions[id] = Subscription(scope: scope, limit: min(MailTuning.listCap, max(1, limit)), callback: onChange)
        refresh(id)
        if case .mailbox(.drafts) = scope.place { refreshDrafts() }
        return MailObservation { [weak self] in Task { @MainActor in
            guard let self else { return }
            self.subscriptions[id]?.task?.cancel(); self.subscriptions[id] = nil
            self.gmailSearch.keep(self.subscriptions.values.map(\.scope))
        } }
    }
    func observeConversation(_ id: MailConversationID, _ onChange: @escaping @MainActor (MailConversation?) -> Void) -> MailObservation {
        let token = UUID()
        conversationSubscriptions[token] = ConversationSubscription(id: id, callback: onChange)
        refreshConversation(token)
        wants([id])
        return MailObservation { [weak self] in Task { @MainActor in
            self?.conversationSubscriptions[token]?.task?.cancel()
            self?.conversationSubscriptions[token] = nil
        } }
    }
    func conversation(_ id: MailConversationID) async -> MailConversation? {
        let through = actionThrough
        do {
            var value = try await MailConversationReader(stores: stores).conversation(id)
            value?.appliedThrough = through
            for message in value?.messages ?? [] {
                let calendars = message.attachments.filter {
                    $0.mimeType == "text/calendar" || ($0.name.lowercased().hasSuffix(".ics") &&
                        ["application/ics", "application/octet-stream"].contains($0.mimeType))
                }
                // Resolve invitation metadata and verify copies without delaying the body.
                let needsCounterUpgrade = value?.invite?.method == .counter && value?.invite?.proposedStart == nil
                let minimum = (value?.invite == nil || needsCounterUpgrade) ? 1 : 2
                guard active, downloads.isEmpty, downloadQueue.isEmpty,
                      (minimum...4).contains(calendars.count), calendars.allSatisfy({ $0.bytes <= 256 * 1024 }),
                      (calendarCheckAfter[message.id] ?? .distantPast) <= Date() else { continue }
                if calendarCheckAfter.count >= 128 {
                    calendarCheckAfter = calendarCheckAfter.filter { $0.value > Date() }
                    if calendarCheckAfter.count >= 128 { continue }
                }
                calendarCheckAfter[message.id] = Date().addingTimeInterval(15 * 60)
                enqueue(.calendarCopies(message.id), priority: false)
            }
            if let record = try await draftDriver?.forConversation(id) {
                let draft = record.snapshot.value
                if value == nil {
                    value = MailConversation(id: id, subject: draft.subject, labels: [], inInbox: false,
                        isStarred: false, isImportant: false, isMuted: false, snoozedUntil: nil, system: nil,
                        messages: [], invite: nil, unsubscribe: nil, draft: draft.id, newestIsMine: true, appliedThrough: through)
                } else { value?.draft = [.editing, .failed].contains(record.state) ? draft.id : nil }
                if ![.editing, .failed].contains(record.state) { value?.draft = nil }
            }
            for draft in draftCache.values.filter({ $0.conversation == id }).sorted(by: { $0.editedAt < $1.editedAt }) {
                guard let state = draftStates[draft.id], [.held, .sending, .uncertain, .sent].contains(state) else { continue }
                let confirmed = draftSentMessages[draft.id]
                if let remote = draftRemoteMessages[draft.id], remote != confirmed {
                    value?.messages.removeAll { $0.id == remote }
                }
                if state == .sent {
                    guard let confirmed else { continue }
                    if let provider = value?.messages.first(where: { $0.id == confirmed }) {
                        if [.text, .designed, .tooLarge].contains(provider.body) { continue }
                        fetchBody(confirmed)
                        value?.messages.removeAll { $0.id == confirmed }
                    }
                }
                let message = MailOutgoingDraft.message(draft)
                if value == nil {
                    value = MailConversation(id: id, subject: draft.subject, labels: [], inInbox: false,
                        isStarred: false, isImportant: false, isMuted: false, snoozedUntil: nil, system: nil,
                        messages: [], invite: nil, unsubscribe: nil, draft: nil, newestIsMine: true, appliedThrough: through)
                }
                value?.messages.removeAll { $0.id == message.id || $0.draft == draft.id }
                value?.messages.insert(message, at: 0)
                value?.newestIsMine = true
            }
            return value
        }
        catch { if !Task.isCancelled { status.value.store = .unavailable(.unavailable) }; return nil }
    }
    func reportHTML(_ id: MailMessageID) async throws -> String? {
        try await MailBlobStore(stores: stores).content(account: id.account, messageID: id.message)?.html
    }
    func originalHTML(_ id: MailMessageID) async throws -> String? {
        try await MailOriginalDocument.load(stores: stores, id: id)
    }
    var supportsSenderBlocking: Bool { senderPolicyAPI != nil && senderPolicyDriver != nil }
    func senderPolicyStatus(account: String, sender: String) -> MailSenderPolicyStatus {
        let key = account.lowercased() + "\0" + sender.lowercased()
        let value: MailSenderPolicyStatus
        let entry: WeakSenderStatus
        if let existing = senderStatuses[key], let hit = existing.value {
            value = hit; entry = existing
            guard Date().timeIntervalSince(entry.checkedAt) >= 15 else { return value }
        } else {
            if senderStatuses.count > 128 { senderStatuses = senderStatuses.filter { $0.value.value != nil } }
            value = MailSenderPolicyStatus(); entry = WeakSenderStatus(value); senderStatuses[key] = entry
        }
        entry.checkedAt = Date()
        Task { [weak self, weak value] in
            guard let self, let value else { return }
            do {
                let cached = try await intentStore?.senderPolicy(account: account, sender: sender)
                value.update(cached)
                if cached?.pending != true, let senderPolicyAPI {
                    let remote = try await senderPolicyAPI.read(account: account, sender: sender)
                    try await intentStore?.observeSenderPolicy(account: account.lowercased(), sender: sender.lowercased(),
                        remote: remote, expectedOperation: cached?.operation)
                    await refreshSenderStatus(account: account, sender: sender)
                }
            } catch { value.loading = false }
        }
        return value
    }
    private func refreshSenderStatus(account: String, sender: String) async {
        guard let value = senderStatuses[account.lowercased() + "\0" + sender.lowercased()]?.value else { return }
        do { value.update(try await intentStore?.senderPolicy(account: account, sender: sender)) }
        catch { value.failed = true; value.loading = false }
    }
    func setSenderBlocked(_ blocked: Bool, account: String, sender: String) async throws {
        guard let senderPolicyDriver else { throw MailSenderPolicyError.unavailable }
        try await senderPolicyDriver.queue(account: account, sender: sender, blocked: blocked)
        await refreshSenderStatus(account: account, sender: sender)
        activate(); kickDelivery()
    }
    /// One progress object for each attachment, for as long as the app runs: the chip watches it.
    func attachmentProgress(_ id: MailAttachmentID) -> MailProgress {
        if let existing = attachmentProgressByID[id] { return existing }
        let created = MailProgress()
        attachmentProgressByID[id] = created
        return created
    }

    /// Fetches a received attachment now. It is a person waiting for it, so it does not go through the download
    /// queue: not behind body prefetch, not held by its two slots or by a read backoff. Asked twice, it is one fetch.
    func fetchAttachment(_ id: MailAttachmentID) {
        if let draft = outgoingDraft(for: id.message) {
            let file = draft.attachments.first { $0.id == id.part }?.file
            attachmentProgress(id).state = file == nil ? .failed(.unavailable) : .done
            return
        }
        let progress = attachmentProgress(id)
        guard attachmentTasks[id] == nil else { return }
        let account = id.message.account.lowercased()
        guard access.mailGrant(accountID: account) == .granted else {
            progress.state = .failed(.unavailable)
            return
        }
        progress.state = .queued; progress.fraction = 0; progress.bytes = 0
        let fetcher = attachmentFetcher
        attachmentTasks[id] = Task(priority: .userInitiated) { [weak self] in
            var outcome: MailProgress.State = .done
            do {
                _ = try await fetcher.file(for: id) { phase in
                    guard case .downloading(let bytes, let total) = phase else { return }
                    Task { @MainActor in
                        progress.state = .downloading; progress.bytes = bytes
                        progress.fraction = total > 0 ? min(1, Double(bytes) / Double(total)) : 0
                    }
                }
            } catch let failure as MailAttachmentFetcher.Failure {
                outcome = .failed(failure.reason)
            } catch {
                outcome = .failed(.unavailable)
            }
            guard let self else { return }
            self.attachmentTasks[id] = nil
            progress.state = outcome
            if outcome == .done {
                progress.fraction = 1
                // The conversation says where the file is now; the chip that asked is waiting for that.
                for token in self.conversationSubscriptions.keys { self.refreshConversation(token) }
            }
        }
    }

    /// A picture that is a part of the message (`cid:`), from the stored parts. Nothing else is a resource here:
    /// remote pictures are `MailImageSource`'s.
    func resource(_ url: URL, for message: MailMessageID, presentation: MailPresentation) async -> MailResource? {
        if let draft = outgoingDraft(for: message) { return await resource(url, forDraft: draft.id, presentation: presentation) }
        guard presentation == .onScreen, url.scheme?.lowercased() == "cid" else { return nil }
        return await inlinePictures.resource(contentID: String(url.absoluteString.dropFirst(4)), message: message)
    }
    private func outgoingDraft(for message: MailMessageID) -> MailDraft? {
        guard let id = MailOutgoingDraft.draftID(message), let draft = draftCache[id], draft.account == message.account else { return nil }
        return draft
    }
    func body(_ id: MailMessageID) async -> MailBody {
        if let draft = outgoingDraft(for: id) { return MailOutgoingDraft.body(draft) }
        do { return try await MailBlobStore(stores: stores).prepared(account: id.account, messageID: id.message)?.body ?? .notOnDevice }
        catch { if !Task.isCancelled { status.value.store = .unavailable(.unavailable) }; return .notOnDevice }
    }
    private func refreshConversation(_ token: UUID) {
        guard let subscription = conversationSubscriptions[token] else { return }
        conversationSubscriptions[token]?.task?.cancel()
        let through = actionThrough
        conversationSubscriptions[token]?.task = Task { [weak self] in
            var value = await self?.conversation(subscription.id)
            value?.appliedThrough = through
            guard !Task.isCancelled, let self, let current = self.conversationSubscriptions[token] else { return }
            guard !current.delivered || current.last != value else { return }
            self.conversationSubscriptions[token]?.last = value
            self.conversationSubscriptions[token]?.delivered = true
            current.callback(value)
        }
    }

    private func refresh(_ id: UUID) {
        guard let subscription = subscriptions[id] else { return }
        subscriptions[id]?.task?.cancel()
        let reader = MailIndexReader(stores: stores)
        subscriptions[id]?.task = Task { [weak self] in
            guard let self else { return }
            let scope = subscription.scope
            let allowedAccounts = self.readAccounts
            // Capture before the read; never tag old rows with a newer action's receipt.
            let through = self.actionThrough
            if let driver = self.draftDriver, scope.place == .mailbox(.drafts) || scope.place == .mailbox(.outbox) {
                do {
                    let records = try await driver.page(account: scope.account, outbox: scope.place == .mailbox(.outbox), before: scope.before, limit: subscription.limit + 1)
                    guard !Task.isCancelled else { return }
                    let shown = Array(records.prefix(subscription.limit))
                    let rows = scope.filters.isEmpty ? shown.map { Self.draftRow($0, uniqueDraft: scope.place == .mailbox(.drafts)) } : []
                    self.deliver(MailListSnapshot(scope: scope, rows: rows,
                        total: MailCount(value: rows.count, isAtLeast: records.count > subscription.limit || scope.before != nil),
                        hasMore: records.count > subscription.limit, stillLoading: 0, isRebuilding: false,
                        remote: nil, coverage: nil, appliedThrough: through), to: id)
                } catch {
                    self.deliver(MailListSnapshot(scope: scope, rows: [], total: MailCount(value: 0, isAtLeast: true),
                        hasMore: false, stillLoading: 0, isRebuilding: false, remote: .failed, coverage: nil, appliedThrough: through), to: id)
                }
                return
            }
            if case .search = scope.place {
                do {
                    var snapshot = try await self.gmailSearch.snapshot(scope, limit: subscription.limit,
                        fresh: subscription.last == nil, allowedAccounts: allowedAccounts, through: through) { row in
                        MailRowMapper.row(row, labels: row.labelPKs.compactMap { self.labelCatalog.refs[$0] }, reason: nil, in: scope)
                    }
                    if let driver = self.draftDriver {
                        let states = try? await driver.draftStates(among: snapshot.rows.map(\.id))
                        for index in snapshot.rows.indices {
                            let rowID = snapshot.rows[index].id
                            if states?.suppressed.contains(rowID) == true, case .draft? = snapshot.rows[index].reason {
                                snapshot.rows[index].reason = nil
                            } else if snapshot.rows[index].reason == nil, states?.active.contains(rowID) == true {
                                snapshot.rows[index].reason = .draft(firstLine: "")
                            }
                        }
                    }
                    guard !Task.isCancelled else { return }
                    guard allowedAccounts == self.readAccounts else { return }
                    self.deliver(snapshot, to: id)
                    self.gmailSearch.delivered(snapshot)
                } catch {
                    guard !Task.isCancelled else { return }
                    self.deliver(MailListSnapshot(scope: scope, rows: [], total: MailCount(value: 0, isAtLeast: true),
                        hasMore: false, stillLoading: 0, isRebuilding: false, remote: .failed, coverage: nil, appliedThrough: through), to: id)
                }
                return
            }
            guard let view = Self.view(for: scope) else {
                self.deliver(MailListSnapshot(scope: scope, rows: [], total: MailCount(value: 0, isAtLeast: true),
                    hasMore: false, stillLoading: 0, isRebuilding: false, remote: .failed, coverage: nil, appliedThrough: through), to: id)
                return
            }
            do {
                let request = PageRequest(view: view, account: Self.account(for: scope), filters: scope.filters, before: scope.before, limit: subscription.limit, allowedAccounts: allowedAccounts)
                let window = try await reader.listWindow(request)
                let draftStates = try? await self.draftDriver?.draftStates(among: window.rows.map {
                    MailConversationID(account: $0.account, thread: $0.thread)
                })
                var mapped = window.rows.map { row in
                    let convID = MailConversationID(account: row.account, thread: row.thread)
                    return MailRowMapper.row(row, labels: row.labelPKs.compactMap { self.labelCatalog.refs[$0] },
                                             reason: nil, in: scope,
                                             suppressProviderDraft: draftStates?.suppressed.contains(convID) == true)
                }
                if let active = draftStates?.active {
                    for index in mapped.indices where mapped[index].reason == nil && active.contains(mapped[index].id) {
                        mapped[index].reason = .draft(firstLine: "")
                    }
                }
                guard !Task.isCancelled, allowedAccounts == self.readAccounts else { return }
                let connected = self.accounts.filter { $0.state == .connected && (Self.account(for: scope) == nil || Self.account(for: scope) == $0.id) }
                let pending = connected.contains { self.pageTasks[$0.id] != nil }
                let more = connected.contains {
                    self.syncUsesCloud[$0.id] == true
                        ? self.syncEnumerationComplete[$0.id] != true
                        : !self.completed.contains($0.id)
                }
                // Label, sync and delivery failures belong to account health. The list's
                // Retry control represents an actual failure fetching its next remote page.
                let failed = connected.contains { self.pagingFailures.contains($0.id) }
                self.deliver(MailListSnapshot(scope: scope,
                    rows: mapped,
                    total: MailCount(value: window.total.value, isAtLeast: window.total.isAtLeast || more),
                    hasMore: window.hasMore || more, stillLoading: window.stillLoading,
                    isRebuilding: false, remote: pending ? .pending : failed ? .failed : nil, coverage: nil, appliedThrough: through), to: id)
            } catch {
                guard !Task.isCancelled else { return }
                self.status.value.store = .unavailable(.unavailable)
            }
        }
    }
    private func deliver(_ snapshot: MailListSnapshot, to id: UUID) {
        guard let subscription = subscriptions[id], subscription.last != snapshot else { return }
        subscriptions[id]?.last = snapshot
        var first = snapshot; first.rows = Array(snapshot.rows.prefix(MailTuning.firstPageRows))
        first.hasMore = snapshot.hasMore || snapshot.rows.count > first.rows.count
        firstPages[snapshot.scope] = first
        firstPageOrder.removeAll { $0 == snapshot.scope }; firstPageOrder.append(snapshot.scope)
        while firstPageOrder.count > 8 { firstPages[firstPageOrder.removeFirst()] = nil }
        subscription.callback(snapshot)
    }
    private func refreshSearches() {
        for (id, subscription) in subscriptions {
            if case .search = subscription.scope.place { refresh(id) }
        }
    }
    private func committed(_ change: MailStoreChange) {
        refreshSyncProgress()
        if change.labelsChanged { refreshLabelCatalog() }
        if active, !change.conversations.isEmpty { searchIndexer.kick() }
        guard !change.viewKeys.isEmpty || !change.conversations.isEmpty else { return }
        refreshInboxCount()
        for (token, subscription) in conversationSubscriptions where change.conversations.contains(subscription.id) {
            refreshConversation(token)
        }
        firstPages.removeAll(); firstPageOrder.removeAll()
        for id in subscriptions.keys { refresh(id) }
    }
    func checkNow() {
        publishAccounts()
        refreshInboxCount()
        refreshDrafts()
        resumeDraftDelivery()
        refreshRemovalStatus()
        refreshLabelCatalog()
        repairActionProjection()
        refreshRefusals()
        kickDelivery()
        for account in accounts where account.state == .connected {
            startSync(account.id)
            loadLabels(account.id)
            pageTasks[account.id]?.cancel(); pageTasks[account.id] = nil
            pages[account.id] = nil; completed.remove(account.id)
            loadPage(account.id)
        }
    }
    func askGmail(_ scope: MailScope) {
        if case .search = scope.place { gmailSearch.ask(scope); return }
        for account in accounts where account.state == .connected && (Self.account(for: scope) == nil || Self.account(for: scope) == account.id) {
            loadPage(account.id)
        }
    }
    private func loadLabels(_ account: String) {
        guard active, access.mailGrant(accountID: account) == .granted,
              (syncRetryAt[account] ?? .distantPast) <= clock.now,
              labelTasks[account] == nil else { return }
        labelTasks[account] = Task { [weak self] in
            guard let self else { return }
            do {
                let token = try await self.access.mailAccessToken(accountID: account).value
                try await MailLabelCatalog.fetch(account: account, api: self.api, token: token, writer: self.writer)
                guard !Task.isCancelled else { return }
            } catch {
                guard !Task.isCancelled else { return }
                self.recordReadFailure(error, account: account)
                self.publishAccounts()
            }
            self.labelTasks[account] = nil
        }
    }

    private func refreshLabelCatalog() {
        labelReadTask?.cancel()
        labelReadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let reading = try await self.stores.index.read { try MailLabelCatalog.read(in: $0) }
                guard !Task.isCancelled, reading != self.labelCatalog else { return }
                self.labelCatalog = reading
                let places = self.places
                for callback in self.placeObservers.values { callback(places) }
                for id in self.subscriptions.keys { self.refresh(id) }
            } catch {
                guard !Task.isCancelled else { return }
                self.status.value.store = .unavailable(.unavailable)
            }
        }
    }

    private func loadPage(_ account: String) {
        // The cloud feed already enumerates this mailbox. Starting the legacy list loader here
        // duplicates that work and keeps a bottom-edge request loading through the whole archive.
        // Defer until the sync worker establishes whether the feed supports this account; an
        // unavailable feed explicitly restores the direct path. Searches retain their own loader.
        if cloudFeed != nil, mailboxSync != nil, syncUsesCloud[account] != false {
            startSync(account)
            return
        }
        guard access.mailGrant(accountID: account) == .granted,
              (syncRetryAt[account] ?? .distantPast) <= clock.now, pageTasks[account] == nil, !completed.contains(account) else { return }
        failures.remove(account)
        pagingFailures.remove(account)
        let loader = self.loader, cursor = pages[account]
        pageTasks[account] = Task { [weak self] in
            do {
                let result = try await loader.load(GmailPageScope(account: account, includeSpamTrash: true), after: cursor)
                guard !Task.isCancelled, let self else { return }
                self.pages[account] = result.next
                if result.next == nil { self.completed.insert(account) }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.pagingFailures.insert(account)
                self.recordReadFailure(error, account: account)
            }
            guard let self else { return }
            self.pageTasks[account] = nil; self.publishAccounts()
            for id in self.subscriptions.keys { self.refresh(id) }
        }
        for id in subscriptions.keys { refresh(id) }
    }
    func wants(_ ids: [MailConversationID]) {
        for id in ids.prefix(8) { prepareOpened(id) }
        guard let pull = cloudPull else {
            for id in ids.prefix(8) { enqueue(.thread(id), priority: true) }
            return
        }
        for id in ids.prefix(8) {
            Task { [weak self] in
                // A conversation this device holds, on an account the cloud mailbox serves: its
                // text comes from the cloud first, ahead of everything else. The feed keeps its
                // messages current, so no thread read is needed; anything the cloud lacks comes
                // the per-message way at once.
                let cloud = (try? await pull.isCloud(id.account)) ?? false
                let holds = cloud ? ((try? await pull.holds(id)) ?? false) : false
                guard let self else { return }
                guard cloud, holds else { self.enqueue(.thread(id), priority: true); return }
                let fallback = (try? await pull.open(id)) ?? []
                for item in fallback { self.enqueue(.body(item.id), priority: true) }
                // The opened conversation's pull runs now, at the person's priority, beside any
                // utility-priority batch already in flight.
                Task(priority: .userInitiated) { [weak self] in
                    guard let step = try? await pull.step(fill: false), let self else { return }
                    self.reportPullProblems(step)
                    for item in step.fallback { self.enqueue(.body(item.id), priority: item.urgent) }
                }
                self.kickCloud()
            }
        }
    }

    func onScreen(_ ids: [MailConversationID]) {
        // Rows change at scroll speed; the reading happens once things settle, off this thread.
        screenWork?.cancel()
        let pull = cloudPull
        screenWork = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            if let pull {
                let fallback = (try? await pull.onScreen(ids)) ?? []
                guard !Task.isCancelled, let self else { return }
                for item in fallback.prefix(16) { self.enqueue(.body(item.id), priority: false) }
                self.kickCloud()
            } else {
                // No cloud: the newest message of each visible conversation, the per-message way,
                // below anything opened. Ids already here cost a local read only.
                guard let self else { return }
                let newest = (try? await self.stores.index.read { db in try Self.newestMissing(ids, in: db) }) ?? []
                guard !Task.isCancelled else { return }
                for id in newest.prefix(16) { self.enqueue(.body(id), priority: false) }
            }
        }
    }

    /// The newest message of each conversation, where its text is not here.
    nonisolated private static func newestMissing(_ ids: [MailConversationID], in db: Database) throws -> [MailMessageID] {
        try ids.compactMap { conversation in
            let account = conversation.account.lowercased()
            guard let row = try Row.fetchOne(db, sql: """
                SELECT m.gmail_id, (m.fetch_state<2 OR m.prep_state=0) FROM message m JOIN thread t ON t.thread_pk=m.thread_pk
                JOIN account a ON a.account_pk=t.account_pk
                WHERE a.email=? AND t.gmail_id=? AND m.vis!=4 ORDER BY m.internal_date DESC, m.msg_pk DESC LIMIT 1
                """, arguments: [account, conversation.thread]) else { return nil }
            let owed: Bool = row[1]
            return owed ? MailMessageID(account: account, message: row[0]) : nil
        }
    }

    /// Runs bulk pulls until there is nothing to pull: opened, then on screen, then (while Mail is
    /// in use or a push's window is open) the rest newest first. One request at a time.
    /// When something waits on a retry time (an account after a failure, an arrival not here yet),
    /// the pull comes back then, for as long as Mail is in use: new mail is not left until the next
    /// push or the next time Mail is opened.
    /// Background pulls may run now: Mail in use, a push's window open, or a device whose pace lets
    /// it work with Mail off screen (`MailWorkPace`: a Mac, unless warm or in Low Power Mode). Old
    /// mail fills in on a Mac whether or not Mail is showing; a phone or iPad works only with Mail
    /// on screen or in a push's window, as before.
    private var worksUnseen: Bool { active || pushCatchUp > 0 || paceGauge.pace() != .stopped }

    private func kickCloud() {
        guard let pull = cloudPull, cloudTask == nil, worksUnseen else { return }
        let token = UUID()
        cloudToken = token
        cloudTask = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let step: MailCloudPull.Step
                do { step = try await pull.step(fill: self.worksUnseen) }
                catch {
                    if !Task.isCancelled { self.reportReadFailure("cloud pull " + Self.failureDetail(error)) }
                    break
                }
                guard !Task.isCancelled else { break }
                self.reportPullProblems(step)
                for item in step.fallback { self.enqueue(.body(item.id), priority: item.urgent) }
                if !step.worked { break }
            }
            guard let self, self.cloudToken == token else { return }
            self.cloudTask = nil
            if !Task.isCancelled, let at = await pull.nextRetry() { self.wakeCloud(at: at) }
        }
    }
    private func wakeCloud(at: Int64) {
        guard worksUnseen else { return }
        cloudWake?.cancel()
        let delay = max(0.1, Double(at - Int64(Date().timeIntervalSince1970 * 1000)) / 1000)
        cloudWake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.cloudWake = nil
            self.kickCloud()
        }
    }
    /// A batch the pull could not store whole: the kinds of failure, never ids or content.
    private func reportPullProblems(_ step: MailCloudPull.Step) {
        guard !step.problems.isEmpty else { return }
        let kinds = Dictionary(grouping: step.problems, by: { $0 }).map { "\($0.key)×\($0.value.count)" }.sorted()
        reportReadFailure("cloud pull " + kinds.joined(separator: ", "))
    }

    /// Loads a specific conversation (and hinted message) immediately on demand, using Banana Cloud
    /// bulk content first so an incoming push target opens without waiting on a list or archive sync.
    func loadConversationOnDemand(_ id: MailConversationID,
                                  hintMessageID: String? = nil,
                                  scheduleFollowUp: Bool = true) async -> MailOnDemandLoadResult {
        let account = id.account.lowercased()
        let targetID = MailConversationID(account: account, thread: id.thread)
        let hint = hintMessageID.flatMap { $0.isEmpty ? nil : $0 }
        let key = OnDemandKey(conversation: targetID, message: hint)
        if let existing = onDemandTasks[key] {
            return await existing.value
        }
        let task = Task<MailOnDemandLoadResult, Never> { @MainActor [weak self] in
            guard let self else { return .failed }
            defer { self.onDemandTasks[key] = nil }
            do {
                _ = try await self.access.mailAccessToken(accountID: account)
            } catch is CancellationError {
                return .failed
            } catch {
                if await self.hasReadableConversation(targetID) {
                    await self.refreshOpenConversation(targetID)
                    return .loaded
                }
                return .failed
            }

            if let hint, await self.hasMessagePrepared(MailMessageID(account: account, message: hint)) {
                await self.refreshOpenConversation(targetID)
                if scheduleFollowUp { self.scheduleFollowUpAfterOnDemandLoad(targetID) }
                return .loaded
            }

            var cloudSaidGone = false
            var alreadyTriedCloudID: String?
            if let hint, let feed = self.cloudFeed {
                alreadyTriedCloudID = hint
                do {
                    let items = try await feed.contents(account: account, ids: [hint])
                    try Task.checkCancellation()
                    if let matched = items.first(where: { $0.id == hint }) {
                        switch matched {
                        case .message(var wire, let text):
                            if wire.threadId == nil || wire.threadId == targetID.thread {
                                if wire.threadId == nil { wire.threadId = targetID.thread }
                                if try await self.conversationLoader.ingestCloudMessage(wire, text: text, account: account) {
                                    self.recordSyncCompleted(account: account, count: 1)
                                    await self.refreshOpenConversation(targetID)
                                    if scheduleFollowUp { self.scheduleFollowUpAfterOnDemandLoad(targetID) }
                                    return .loaded
                                }
                            }
                        case .gone:
                            cloudSaidGone = true
                        case .missing, .later:
                            break
                        }
                    }
                } catch is CancellationError {
                    return .failed
                } catch {
                    // Fall through to Gmail thread/message loading when bulk content isn't ready or fails.
                }
            }

            do {
                let messageIDs = try await self.conversationLoader.thread(targetID)
                try Task.checkCancellation()
                var prioritized: [MailMessageID] = []
                if let hint, let matched = messageIDs.first(where: { $0.message == hint }) {
                    prioritized.append(matched)
                }
                if let newest = messageIDs.last, !prioritized.contains(newest) {
                    prioritized.append(newest)
                }
                for msgID in prioritized {
                    try Task.checkCancellation()
                    if await self.hasMessagePrepared(msgID) { continue }
                    var ingestedFromCloud = false
                    if msgID.message != alreadyTriedCloudID, let feed = self.cloudFeed {
                        if let items = try? await feed.contents(account: account, ids: [msgID.message]),
                           let matched = items.first(where: { $0.id == msgID.message }),
                           case .message(var wire, let text) = matched,
                           wire.threadId == nil || wire.threadId == targetID.thread {
                            if wire.threadId == nil { wire.threadId = targetID.thread }
                            ingestedFromCloud = (try? await self.conversationLoader.ingestCloudMessage(wire, text: text, account: account)) == true
                        }
                    }
                    if !ingestedFromCloud {
                        do {
                            try await self.conversationLoader.body(msgID)
                        } catch is CancellationError {
                            return .failed
                        } catch {
                            if case GmailError.limited(_, let hintSeconds) = error {
                                self.recordReadFailure(error, account: account,
                                                       minimumDelay: hintSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 30)
                            }
                            if msgID == prioritized.first, !(await self.hasReadableConversation(targetID)) {
                                return .failed
                            }
                            break
                        }
                    }
                    self.recordSyncCompleted(account: account, count: 1)
                }
                await self.refreshOpenConversation(targetID)
                if messageIDs.count > prioritized.count {
                    self.wants([targetID])
                }
                if scheduleFollowUp { self.scheduleFollowUpAfterOnDemandLoad(targetID) }
                if messageIDs.isEmpty {
                    return await self.hasReadableConversation(targetID) ? .loaded : .notFound
                }
                return .loaded
            } catch is CancellationError {
                return .failed
            } catch GmailError.notFound {
                if await self.hasReadableConversation(targetID) {
                    await self.refreshOpenConversation(targetID)
                    return .loaded
                }
                return .notFound
            } catch {
                if await self.hasReadableConversation(targetID) {
                    await self.refreshOpenConversation(targetID)
                    return .loaded
                }
                if cloudSaidGone {
                    return .failed
                }
                if case GmailError.limited(_, let hintSeconds) = error {
                    self.recordReadFailure(error, account: account,
                                           minimumDelay: hintSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 30)
                }
                return .failed
            }
        }
        onDemandTasks[key] = task
        return await task.value
    }

    private func hasMessagePrepared(_ id: MailMessageID) async -> Bool {
        (try? await stores.index.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT EXISTS(
                    SELECT 1 FROM message m
                    JOIN account a ON a.account_pk=m.account_pk
                    WHERE a.email=? AND m.gmail_id=? AND m.fetch_state=2 AND m.prep_state=2 AND m.vis!=4
                )
                """, arguments: [id.account.lowercased(), id.message])
        }) == true
    }

    private func hasReadableConversation(_ id: MailConversationID) async -> Bool {
        guard let conv = await conversation(id), !conv.messages.isEmpty else { return false }
        if !conv.subject.isEmpty { return true }
        return conv.messages.contains {
            !$0.from.address.isEmpty || !$0.firstLine.isEmpty
                || $0.body == .text || $0.body == .designed || $0.body == .tooLarge
        }
    }

    private func refreshOpenConversation(_ id: MailConversationID) async {
        var tasks: [Task<Void, Never>] = []
        for (token, sub) in conversationSubscriptions where sub.id == id {
            refreshConversation(token)
            if let task = conversationSubscriptions[token]?.task {
                tasks.append(task)
            }
        }
        for task in tasks {
            await task.value
        }
    }

    private func scheduleFollowUpAfterOnDemandLoad(_ id: MailConversationID) {
        guard let sync = mailboxSync else { return }
        followUpTasks[id]?.cancel()
        followUpTasks[id] = Task(priority: .utility) { [weak self] in
            defer { self?.followUpTasks[id] = nil }
            guard let self, !Task.isCancelled else { return }
            if (self.syncRetryAt[id.account] ?? .distantPast) <= self.clock.now {
                do {
                    let progress = try await sync.pass(account: id.account, nowMS: Int64(self.clock.now.timeIntervalSince1970 * 1000))
                    guard !Task.isCancelled else { return }
                    self.pushFeedFailures[id.account] = nil
                    self.acceptSyncProgress(progress, account: id.account)
                    let finished = self.clock.now
                    self.lastSync[id.account] = finished
                    if (self.syncRetryAt[id.account] ?? .distantPast) <= finished {
                        self.syncRetryAt[id.account] = nil
                        self.failures.remove(id.account)
                        self.syncHealth[id.account] = progress.hasMore ? .catchingUp : .live
                    }
                    self.publishAccounts()
                } catch GmailMailboxSync.Failure.busy, MailCloudFeedSync.Failure.busy {
                    // An active sync pass is already running for this account.
                } catch {
                    // Background feed refresh is best-effort after on-demand open.
                }
            }
            guard !Task.isCancelled else { return }
            if self.conversationSubscriptions.values.contains(where: { $0.id == id }) {
                self.wants([id])
            }
            if self.active { self.kickCloud() }
        }
    }

    /// A silent push said new mail is here (MAIL-CLOUD-SYNC §2a): one feed pass for each account,
    /// then the new messages' text, within `budget`. Runs inside the push's background window;
    /// returns whether the pass got through.
    func catchUpFromPush(budget: Duration = .seconds(20), includeContent: Bool = true,
                         account targetAccount: String? = nil,
                         thread targetThread: String? = nil,
                         message targetMessage: String? = nil) async -> Bool {
        guard budget > .zero, !Task.isCancelled, let sync = mailboxSync else { return false }
        let deadline = ContinuousClock.now + budget
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask { @MainActor in
                await self.pullFromPush(sync, until: deadline, includeContent: includeContent,
                                        targetAccount: targetAccount, targetThread: targetThread, targetMessage: targetMessage)
            }
            group.addTask {
                try? await Task.sleep(until: deadline, clock: .continuous)
                return false
            }
            let completed = await group.next() ?? false
            group.cancelAll()
            return completed
        }
    }

    private func pullFromPush(_ sync: GmailMailboxSync, until deadline: ContinuousClock.Instant,
                              includeContent: Bool,
                              targetAccount: String? = nil,
                              targetThread: String? = nil,
                              targetMessage: String? = nil) async -> Bool {
        pushCatchUp += 1
        paceGauge.enterWindow()
        defer { pushCatchUp -= 1; paceGauge.leaveWindow() }
        defer { publishAccounts() }
        // However the window ends, what it left goes on where the device may work unseen (a Mac);
        // elsewhere the pull stops with the window (`worksUnseen`).
        defer { kickCloud() }
        var ok = false
        let normalizedTarget = targetAccount?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if includeContent, let account = normalizedTarget, !account.isEmpty,
           let thread = targetThread, !thread.isEmpty {
            let loaded = await loadConversationOnDemand(
                MailConversationID(account: account, thread: thread),
                hintMessageID: targetMessage,
                scheduleFollowUp: false
            )
            if loaded == .loaded { ok = true }
        }
        let connected = accounts.filter { $0.state == .connected }
        let split = lastPushAccount.flatMap { last in connected.firstIndex { $0.id == last } }.map { $0 + 1 } ?? 0
        // Resume after the last attempted account if the previous window expired partway,
        // putting any pushed account first.
        let rotated = connected[split...] + connected[..<split]
        let ordered: [MailAccount]
        if let normalizedTarget, !normalizedTarget.isEmpty {
            ordered = rotated.filter { $0.id.lowercased() == normalizedTarget }
                + rotated.filter { $0.id.lowercased() != normalizedTarget }
        } else {
            ordered = Array(rotated)
        }
        for account in ordered {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return ok }
            guard (syncRetryAt[account.id] ?? .distantPast) <= clock.now else { continue }
            lastPushAccount = account.id
            do {
                let progress = try await sync.pass(account: account.id, nowMS: Int64(clock.now.timeIntervalSince1970 * 1000))
                pushFeedFailures[account.id] = nil
                acceptSyncProgress(progress, account: account.id)
                let finished = clock.now
                lastSync[account.id] = finished
                // Another simultaneous reader may have installed a longer provider deadline.
                if (syncRetryAt[account.id] ?? .distantPast) <= finished {
                    syncRetryAt[account.id] = nil
                    failures.remove(account.id)
                    syncHealth[account.id] = progress.hasMore ? .catchingUp : .live
                }
                ok = true
            } catch GmailMailboxSync.Failure.busy, MailCloudFeedSync.Failure.busy {
                ok = true   // a pass is running already; it brings the same
            } catch {
                guard !Task.isCancelled else { return ok }
                let attempts = min((pushFeedFailures[account.id] ?? 0) + 1, 7)
                pushFeedFailures[account.id] = attempts
                recordReadFailure(error, account: account.id, minimumDelay: min(300, 5 * pow(2, Double(attempts - 1))))
            }
        }
        guard includeContent, let pull = cloudPull else { return ok }
        let fillArchive = normalizedTarget == nil || normalizedTarget?.isEmpty == true
        while ContinuousClock.now < deadline, !Task.isCancelled {
            let step: MailCloudPull.Step
            do { step = try await pull.step(fill: fillArchive) }
            catch { reportReadFailure("cloud pull " + Self.failureDetail(error)); break }
            reportPullProblems(step)
            for item in step.fallback where item.urgent { enqueue(.body(item.id), priority: true) }
            if step.worked { continue }
            // Nothing to ask now. Something waiting on a retry time (a pull the network dropped, an
            // arrival not here yet) is tried again inside the window when its time comes in it.
            guard let at = await pull.nextRetry() else { break }
            let wait = Duration.milliseconds(max(0, at - Int64(Date().timeIntervalSince1970 * 1000)))
            guard ContinuousClock.now + wait < deadline else { break }
            try? await Task.sleep(for: wait)
        }
        return ok
    }
    func fetchBody(_ id: MailMessageID) { enqueue(.body(id), priority: true) }
    private func enqueue(_ item: Download, priority: Bool) {
        guard access.mailGrant(accountID: item.account) == .granted,
              (syncRetryAt[item.account] ?? .distantPast) <= clock.now, downloads[item] == nil else { return }
        downloadQueue.removeAll { $0 == item }
        if priority { downloadQueue.insert(item, at: 0) } else { downloadQueue.append(item) }
        if downloadQueue.count > 64 { downloadQueue.removeLast(downloadQueue.count - 64) }
        startDownloads()
    }
    private func startDownloads() {
        guard active else { return }
        while downloads.count < 2, !downloadQueue.isEmpty {
            let item = downloadQueue.removeFirst()
            guard access.mailGrant(accountID: item.account) == .granted,
                  (syncRetryAt[item.account] ?? .distantPast) <= clock.now else { continue }
            let loader = conversationLoader
            downloads[item] = Task { [weak self] in
                do {
                    switch item {
                    case .thread(let id):
                        let messages = try await loader.thread(id)
                        guard !Task.isCancelled, let self else { return }
                        if let pull = self.cloudPull, (try? await pull.isCloud(id.account)) == true {
                            // The conversation is here now: its text from the cloud, first in line.
                            let fallback = (try? await pull.open(id)) ?? []
                            for item in fallback { self.enqueue(.body(item.id), priority: true) }
                            self.kickCloud()
                        } else {
                            // Older bodies remain reachable through explicit Load message controls.
                            for message in messages.suffix(8) { self.enqueue(.body(message), priority: false) }
                        }
                    case .body(let id):
                        try await loader.body(id)
                        if !Task.isCancelled { self?.recordSyncCompleted(account: id.account, count: 1) }
                    case .calendarCopies(let id):
                        // Verification is optional: offline mail and body readiness do not depend on it.
                        try? await loader.verifyCalendarCopies(id)
                    }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    self.failures.insert(item.account)
                    if error as? GmailError == .unauthorized { self.access.dropMailAccessToken(accountID: item.account) }
                    if case GmailError.limited(_, let hint) = error {
                        // The service's own pacing says when (Retry-After, often a second): that,
                        // not half a minute of every read and the sync for the account waiting.
                        self.recordReadFailure(error, account: item.account,
                                               minimumDelay: hint.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 30)
                    }
                }
                guard !Task.isCancelled, let self else { return }
                self.downloads[item] = nil
                // Also refresh after a warm cache hit or crash recovery that needed no import.
                for token in self.conversationSubscriptions.keys { self.refreshConversation(token) }
                self.publishAccounts(); self.startDownloads()
            }
        }
    }
    private func cancelDownloads(account: String? = nil) {
        let keys = downloads.keys.filter { account == nil || $0.account == account }
        for key in keys { downloads[key]?.cancel(); downloads[key] = nil }
        downloadQueue.removeAll { account == nil || $0.account == account }
    }

    func requestPermission(account: String) async -> MailPermissionResult {
        let outcome = await access.requestMailAccess(accountID: account)
        publishAccounts()
        switch outcome {
        case .granted:
            publishAccounts()
            completed.remove(account); loadPage(account); loadLabels(account); startSync(account); kickDelivery()
            wants(conversationSubscriptions.values.filter { $0.id.account == account }.map(\.id))
            return .granted
        case .declined: return .notGranted
        case .cancelled: return .cancelled
        case .differentAccount: return .differentAccount
        case .noWindow: return .noWindow
        case .failed: return .failed
        }
    }
    private func publishAccounts() {
        let current = readAccounts
        for (account, permit) in overnightSaves.values {
            if !current.contains(account)
                || access.mailGrant(accountID: account) != .granted || !deliveryAllowed(account) { permit.invalidate() }
        }
        if observedReadAccounts != current {
            observedReadAccounts = current
            firstPages.removeAll(); firstPageOrder.removeAll()
            for id in subscriptions.keys { refresh(id) }
            refreshInboxCount()
            let value = places
            for callback in placeObservers.values { callback(value) }
        }
        let value = accounts
        for callback in accountObservers.values { callback(value) }
        refreshSyncProgress()
    }

    private static func account(for scope: MailScope) -> String? {
        if case .label(let account, _) = scope.place { return account }
        return scope.account
    }

    static func view(for scope: MailScope) -> MailViewKey? {
        switch scope.place {
        case .split(let id): return .split(id: id)
        case .label(let account, let id): return .label(account: account, labelID: id)
        case .mailbox(let mailbox):
            switch mailbox {
            case .inbox: return .unified(.inbox)
            case .starred: return .unified(.starred)
            case .important: return .unified(.important)
            case .drafts: return .unified(.draft)
            case .sent: return .unified(.sent)
            case .spam: return .unified(.spam)
            case .trash: return .unified(.trash)
            case .done: return .done(account: scope.account)
            case .all: return .allMail(account: scope.account)
            case .snoozed: return .snoozed
            case .muted: return .muted
            case .outbox: return nil
            }
        case .search, .heldRemoval: return nil
        }
    }
}


extension MailLiveSource {
    /// Complete before installing a live session; recovery performs no provider writes.
    func prepareActions(intent: MailIntentStore) async throws {
        guard actionCoordinator == nil else { return }
        let coordinator = MailActionCoordinator(stores: stores, intent: intent, writer: writer)
        try await intent.discardUncommittedStages()
        let removals = MailRemovalCoordinator(stores: stores, intent: intent, writer: writer)
        removalCoordinator = removals
        do { try await removals.recover(at: Int64(Date().timeIntervalSince1970 * 1000)) }
        catch { removalNeedsRepair = true; status.value.store = .cannotSave(.unavailable) }
        try await coordinator.recover()
        nextActionSequence = try await intent.nextSequence()
        actionCoordinator = coordinator
        intentStore = intent
        if let senderPolicyAPI {
            senderPolicyDriver = MailSenderPolicyDriver(store: intent, api: senderPolicyAPI,
                allowed: { [weak self] account in
                    await MainActor.run { self?.canDeliver(account) == true }
                }, settled: { [weak self] account, sender in
                    await self?.refreshSenderStatus(account: account, sender: sender)
                })
        }
        mailboxSync = GmailMailboxSync(stores: stores, writer: writer, api: api,
            token: { [access] account in try await access.mailAccessToken(accountID: account).value },
            recovery: MailRemovalRecovery(stores: stores, intents: intent), feed: cloudFeed,
            sourceSelected: { [weak self] account, cloud in
                await self?.selectSyncSource(cloud: cloud, account: account)
            })
        let writer = self.writer
        delivery = GmailIntentDelivery(store: intent, api: api, token: { [access] account in
            try await access.mailAccessToken(accountID: account).value
        }, allowed: { [weak self] account in
            await self?.canDeliver(account) ?? false
        }, accept: { account, value in
            guard let message = value.id, let history = value.historyId else { throw GmailIntentDelivery.Failure.malformedConfirmation }
            _ = try await writer.transact { db in
                let previous = try String.fetchOne(db, sql: "SELECT m.history_id FROM message m JOIN account a ON a.account_pk=m.account_pk WHERE a.email=? AND m.gmail_id=?", arguments: [account, message]).flatMap(GmailNumber.unsigned)
                if let previous, previous > history { throw GmailIntentDelivery.Failure.staleConfirmation }
                let change = try MailMessageImporter.apply(FetchedMessage(wire: value, floor: history, headers: MessageHeaders(payload: value.payload), structure: nil), account: account, myAddresses: [account], in: db)
                guard !change.conversations.isEmpty else { throw GmailIntentDelivery.Failure.staleConfirmation }
                return change
            }
        }, settled: { [weak self] account, message, keys, outcome in
            await self?.deliverySettled(account: account, message: message, keys: keys, outcome: outcome)
        }, relabeled: { [weak self] account, name, id, messages in
            await self?.labelResolved(account: account, name: name, id: id, messages: messages)
        })
        // What a rule made in an earlier run was derived on state that is no longer fresh: it is
        // never sent; the rules run again after this run's first pass (MAIL-ENGINE 8.3).
        for account in access.connectedAccountIDs {
            if let purged = try? await intent.discardUndeliveredRuleAssertions(account: account), !purged.isEmpty {
                try? await coordinator.refresh(account: account, messages: purged)
            }
        }
        refreshRefusals()
        // Publish recovered review state before this source is handed to the UI.
        // A background refresh here races the caller's initial status read and activation.
        do { try await loadRemovalStatus() }
        catch {
            if Task.isCancelled { throw error }
            status.value.store = .unavailable(.unavailable)
        }
        delivering = true
        kickDelivery()
    }

    func observeEvents(_ onEvent: @escaping @MainActor (MailEvent) -> Void) -> MailObservation {
        let token = UUID()
        eventObservers[token] = onEvent
        return MailObservation { [weak self] in
            Task { @MainActor in self?.eventObservers[token] = nil }
        }
    }
    private func emit(_ event: MailEvent) {
        for observer in Array(eventObservers.values) { observer(event) }
    }
    private func refreshAfterAction() {
        firstPages.removeAll(); firstPageOrder.removeAll()
        for id in subscriptions.keys { refresh(id) }
        for token in conversationSubscriptions.keys { refreshConversation(token) }
    }

    @discardableResult func apply(_ change: MailChange, to target: MailTarget) -> MailReceipt {
        guard nextActionSequence > 0, nextActionSequence < Int64.max else {
            status.value.store = .cannotSave(.unavailable)
            return MailReceipt(sequence: 0, count: 0)
        }
        let sequence = nextActionSequence
        nextActionSequence += 1
        let readings: [MailActionReading]?
        let count: Int?
        switch target {
        case .reading(let values): readings = values; count = Set(values.map(\.id)).count
        case .conversations(let ids):
            let rows = subscriptions.values.flatMap { $0.last?.rows ?? [] }
            let found = ids.compactMap { id in rows.first { $0.id == id } }
            if found.count == ids.count, case .reading(let values) = MailTarget.asShown(found) { readings = values }
            else { readings = nil }
            count = ids.count
        case .message: readings = nil; count = 1
        case .scope: readings = nil; count = nil
        }
        let receipt = MailReceipt(sequence: UInt64(sequence), count: count)
        pendingActions.insert(receipt.sequence)
        let prior = actionTask
        actionTask = Task { [weak self] in
            await prior?.value
            guard let self else { return }
            defer { self.pendingActions.remove(receipt.sequence) }
            do {
                guard let coordinator = self.actionCoordinator else { throw MailIntentStore.Failure.invalidGroup }
                if case .scope(let scope, let from) = target {
                    let selection: MailActionCoordinator.Selection
                    if let query = self.gmailSearch.actionQuery(scope, from: from, allowed: self.readAccounts) {
                        selection = .search(query)
                    } else if let view = Self.view(for: scope) {
                        selection = .list(view: view, account: Self.account(for: scope), filters: scope.filters, from: from)
                    } else { throw MailIntentStore.Failure.invalidGroup }
                    let result = try await coordinator.apply(change, selection: selection, sequence: sequence,
                        at: Int64(Date().timeIntervalSince1970 * 1000))
                    self.finishedAction(result, receipt: receipt, remember: change)
                    return
                }
                let resolved: [MailActionReading]
                if let readings { resolved = readings }
                else if case .message(let message) = target {
                    resolved = try await self.stores.index.read { db in
                        guard let row = try Row.fetchOne(db, sql: """
                            SELECT t.gmail_id AS thread, m.internal_date, m.arrival_seq
                            FROM message m JOIN thread t ON t.thread_pk=m.thread_pk
                            JOIN account a ON a.account_pk=m.account_pk
                            WHERE a.email=? AND m.gmail_id=?
                            """, arguments: [message.account, message.message]) else {
                            throw MailActionCoordinator.Failure.missingConversation
                        }
                        return [MailActionReading(id: MailConversationID(account: message.account, thread: row["thread"]),
                            asOf: row["internal_date"], arrivalSequence: row["arrival_seq"])]
                    }
                } else { throw MailIntentStore.Failure.invalidGroup }
                let targets = resolved.map {
                    MailActionCoordinator.Target(id: $0.id, asOf: $0.asOf, messageArrivalCeiling: $0.arrivalSequence)
                }
                let result = try await coordinator.apply(change, to: targets, sequence: sequence,
                    at: Int64(Date().timeIntervalSince1970 * 1000))
                self.finishedAction(result, receipt: receipt, remember: change)
            } catch {
                self.failedAction(error, receipt: receipt)
            }
        }
        return receipt
    }

    private func finishedAction(_ result: MailActionCoordinator.Applied, receipt: MailReceipt, remember change: MailChange? = nil) {
        lastFinishedAction = receipt.sequence
        if let change, result.sequence != nil {
            savedActions[receipt.sequence] = (change, result)
            savedActionOrder.append(receipt.sequence)
            while savedActionOrder.count > 50 { savedActions[savedActionOrder.removeFirst()] = nil }
        }
        if result.projectionError != nil {
            projectionNeedsRepair = true
            status.value.store = .unavailable(.unavailable)
        }
        if !projectionNeedsRepair {
            actionThrough = receipt.sequence
            if result.sequence != nil { status.value.store = .ready }
        }
        emit(.applied(receipt, count: result.count))
        refreshAfterAction()
        refreshRefusals()
        kickDelivery()
    }
    private func failedAction(_ error: any Error, receipt: MailReceipt) {
        lastFinishedAction = receipt.sequence
        if !projectionNeedsRepair { actionThrough = receipt.sequence }
        let problem: MailStoreProblem = (error as? DatabaseError)?.resultCode == .SQLITE_FULL ? .diskFull : .unavailable
        status.value.store = .cannotSave(problem)
        emit(.notSaved(receipt, problem))
        refreshAfterAction()
    }

    @discardableResult func undo(_ original: MailReceipt) -> MailReceipt {
        if let id = draftUndo.removeValue(forKey: original.sequence), let driver = draftDriver {
            let receipt = draftReceipt()
            enqueueDraftWork { [weak self] in
                do { try await driver.restore(id); self?.emit(.applied(receipt, count: 1)); try await driver.flush(id) }
                catch { self?.emit(.notSaved(receipt, .unavailable)) }
            }
            return receipt
        }
        guard (pendingActions.contains(original.sequence) || savedActions[original.sequence] != nil),
              !undoRequested.contains(original.sequence), nextActionSequence > 0, nextActionSequence < Int64.max else {
            return MailReceipt(sequence: 0, count: 0)
        }
        let sequence = nextActionSequence
        nextActionSequence += 1
        let receipt = MailReceipt(sequence: UInt64(sequence), count: original.count)
        undoRequested.insert(original.sequence)
        let prior = actionTask
        actionTask = Task { [weak self] in
            await prior?.value
            guard let self else { return }
            defer { self.undoRequested.remove(original.sequence) }
            do {
                guard let saved = self.savedActions[original.sequence], let coordinator = self.actionCoordinator else {
                    self.finishedAction(.init(sequence: nil, count: 0, before: [], projectionError: nil), receipt: receipt)
                    return
                }
                let result = try await coordinator.undo(saved.applied, change: saved.change, sequence: sequence,
                    at: Int64(Date().timeIntervalSince1970 * 1000))
                self.savedActions[original.sequence] = nil
                self.savedActionOrder.removeAll { $0 == original.sequence }
                self.finishedAction(result, receipt: receipt)
            } catch {
                // Keep the original inverse so Undo can be tried again after a save failure.
                self.failedAction(error, receipt: receipt)
            }
        }
        return receipt
    }

    func unsubscribe(_ id: MailConversationID, expected: URL) async -> MailUnsubscribeResult {
        guard canDeliver(id.account),
              (try? await MailConversationReader(stores: stores).conversation(id))?.unsubscribe == .oneClick(expected),
              canDeliver(id.account), !Task.isCancelled else { return .unavailable }
        return await MailUnsubscribeTransport.post(expected)
    }

    /// UI policy only; delivery independently rechecks permission before every provider write.
    func permitsChanges(to target: MailTarget) -> Bool {
        let accounts: Set<String>
        switch target {
        case .reading(let rows): accounts = Set(rows.map { $0.id.account })
        case .conversations(let ids): accounts = Set(ids.map(\.account))
        case .message(let id): accounts = [id.account]
        case .scope(let scope, _):
            if let account = Self.account(for: scope) { accounts = [account] }
            else { accounts = Set(access.connectedAccountIDs) }
        }
        return !accounts.isEmpty && accounts.allSatisfy(deliveryAllowed)
    }

    private func canDeliver(_ account: String) -> Bool {
        deliveryRuns && !removalNeedsRepair && access.mailGrant(accountID: account) == .granted && deliveryAllowed(account)
    }

    private func kickDelivery() {
        deliveryWake?.cancel(); deliveryWake = nil
        guard deliveryRuns, delivery != nil else { return }
        MailOutgoingMirror.record(true)
        if deliveryTask != nil { deliveryDirty = true; return }
        deliveryTask = Task { [weak self] in await self?.runDelivery() }
    }

    private func runDelivery() async {
        guard let delivery, let intentStore else { deliveryTask = nil; return }
        defer {
            deliveryTask = nil
            // Reactivation can arrive while a cancelled HTTP pass is unwinding.
            // Its queued wake must survive until this pass releases the worker.
            if deliveryRuns && deliveryDirty { kickDelivery() }
        }
        while deliveryRuns && !Task.isCancelled {
            deliveryDirty = false
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            let eligible = access.connectedAccountIDs.filter { canDeliver($0) }
            var worked = false, next: Int64?
            for account in eligible {
                if let retry = deliveryRetryAt[account], retry > now {
                    next = min(next ?? retry, retry); continue
                }
                do {
                    if try await senderPolicyDriver?.deliverNext(account: account, at: Date()) == true { worked = true }
                    let outcome = try await delivery.deliverNext(account: account, at: now)
                    if outcome != .idle { worked = true }
                    deliveryRetryAt[account] = nil
                    if let due = try await intentStore.nextAttempt(account: account) {
                        // A paused account is not woken for work that is already due: it would only be refused again.
                        let wake = max(due, await delivery.pausedUntil(account: account) ?? 0)
                        next = min(next ?? wake, wake)
                    }
                    if senderPolicyDriver != nil, let due = try await intentStore.nextSenderPolicyAttempt(account: account) {
                        let millis = Int64(due.timeIntervalSince1970 * 1000)
                        next = min(next ?? millis, millis)
                    }
                } catch is CancellationError { return }
                catch {
                    let retry = now + 30_000
                    deliveryRetryAt[account] = retry
                    next = min(next ?? retry, retry)
                    failures.insert(account); publishAccounts()
                }
            }
            if Task.isCancelled || !deliveryRuns { return }
            if worked || deliveryDirty { continue }
            await recordOutgoingWork()
            if let next {
                let delay = max(0.05, Double(next - now) / 1000)
                deliveryWake = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(delay)) }
                    catch { return }
                    self?.kickDelivery()
                }
            }
            return
        }
    }

    private func deliverySettled(account: String, message: String, keys: [SentKey], outcome: GmailIntentDelivery.Outcome) async {
        guard let coordinator = actionCoordinator, let intentStore else { return }
        do {
            try await coordinator.refresh(account: account, messages: [message])
            if outcome == .refused {
                // A superseded in-flight response cannot refuse a newer user action.
                let current = try await intentStore.assertions(account: account, messages: [message])
                let sent = Set(keys.map { "\($0.sentSeq):\($0.labelRef)" })
                var emitted = Set<Int64>()
                for row in current where row.state == .refused && sent.contains("\(row.seq):\(row.assertion.labelRef)") {
                    if emitted.insert(row.groupSeq).inserted, let failure = row.failure {
                        emit(.refused(MailReceipt(sequence: UInt64(row.groupSeq), count: nil), failure))
                    }
                }
            }
            refreshAfterAction()
            refreshRefusals()
        } catch {
            projectionNeedsRepair = true
            status.value.store = .unavailable(.unavailable)
        }
    }

    private func labelResolved(account: String, name: String, id: String, messages: [String]) async {
        guard let coordinator = actionCoordinator else { return }
        do {
            try await coordinator.adopt(account: account, name: name, id: id, messages: messages)
            refreshAfterAction()
        } catch {
            projectionNeedsRepair = true
            status.value.store = .unavailable(.unavailable)
        }
    }

    /// How long past its time a snooze is left to the cloud mailbox, which wakes it on time with every
    /// device asleep, before a device that finds it still asleep wakes it itself.
    static let snoozeFallbackGrace: Int64 = 2 * 60 * 1000

    /// After a pass that caught up: the snooze rules on what it left (8.3), and Banana's labels named
    /// in Gmail's directory if a label this device has no name for has appeared.
    private func afterCaughtUpPass(_ account: String) async {
        guard let coordinator = actionCoordinator, nextActionSequence > 0, nextActionSequence < Int64.max else { return }
        let sequence = nextActionSequence
        nextActionSequence += 1
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        // In line with his actions, so sequences reach the intent store in the order they were taken.
        let prior = actionTask
        let derived = Task { () -> Int in
            await prior?.value
            return (try? await coordinator.deriveRules(account: account, now: now - Self.snoozeFallbackGrace,
                                                        sequence: sequence, at: now)) ?? -1
        }
        actionTask = Task { _ = await derived.value }
        let changed = await derived.value
        do {
            if changed < 0 { throw MailIntentStore.Failure.invalidGroup }
            if changed > 0 {
                refreshAfterAction()
                kickDelivery()
            }
            let unnamed = try await stores.index.read { db in
                try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM label l JOIN account a ON a.account_pk=l.account_pk
                    WHERE a.email=? AND l.kind=1 AND l.listed=0 AND l.name=l.gmail_id AND l.gmail_id NOT LIKE 'name:%'
                    AND coalesce(a.labels_at,0) < ?)
                    """, arguments: [account, now - 10 * 60 * 1000]) ?? false
            }
            if unnamed { loadLabels(account) }
        } catch {
            projectionNeedsRepair = true
        }
    }

    private func refreshRefusals() {
        guard let intentStore else { return }
        refusalTask?.cancel()
        refusalTask = Task { [weak self] in
            do {
                let page = try await intentStore.refused()
                guard !Task.isCancelled, let self else { return }
                self.status.value.refused = Array(page.prefix(50))
                self.status.value.refusedHasMore = page.count > 50
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.status.value.store = .unavailable(.unavailable)
            }
        }
    }

    func refusedChanges(after receipt: MailReceipt? = nil) async throws -> [MailRefusedChange] {
        guard let intentStore else { return [] }
        guard (receipt?.sequence ?? 0) <= UInt64(Int64.max) else { throw MailIntentStore.Failure.invalidGroup }
        return try await intentStore.refused(after: Int64(receipt?.sequence ?? 0))
    }

    /// The review sheet waits for local persistence, not network delivery.
    func retryAndWait(_ receipt: MailReceipt) async {
        retry(receipt)
        await actionTask?.value
    }

    func retry(_ receipt: MailReceipt) {
        guard receipt.sequence <= UInt64(Int64.max), let coordinator = actionCoordinator else { return }
        let prior = actionTask
        actionTask = Task { [weak self] in
            await prior?.value
            guard let self else { return }
            do {
                try await coordinator.retry(group: Int64(receipt.sequence))
                self.refreshAfterAction(); self.refreshRefusals(); self.kickDelivery()
            } catch MailActionCoordinator.Failure.projectionAfterCommit {
                self.projectionNeedsRepair = true
                self.status.value.store = .unavailable(.unavailable)
                self.refreshRefusals()
            } catch { self.status.value.store = .cannotSave(.unavailable) }
        }
    }

    private func repairActionProjection() {
        guard projectionNeedsRepair, let coordinator = actionCoordinator else { return }
        let prior = actionTask
        actionTask = Task { [weak self] in
            await prior?.value
            guard let self else { return }
            do {
                try await coordinator.recover(resetDelivery: false)
                self.projectionNeedsRepair = false
                self.actionThrough = self.lastFinishedAction
                self.status.value.store = .ready
                self.refreshAfterAction()
            } catch {
                self.status.value.store = .unavailable(.unavailable)
            }
        }
    }
}

extension MailLiveSource {
    /// In-flight readers can finish out of order. No later error may shorten a
    /// provider deadline already installed by another reader for this account.
    private func recordReadFailure(_ error: Error, account: String, minimumDelay: TimeInterval? = nil) {
        reportReadFailure(Self.failureDetail(error))
        failures.insert(account)
        if error as? GmailError == .unauthorized { access.dropMailAccessToken(accountID: account) }
        let rateLimited: Bool
        if case GmailError.limited = error { rateLimited = true } else { rateLimited = false }
        // An unrelated failed page/label read must not stall a usable reader.
        // Only the sync loop requests transient-error backoff for its own work.
        guard rateLimited || minimumDelay != nil else { return }
        let now = clock.now
        var delay = minimumDelay ?? 5
        var health: MailSyncHealth = .offline
        if case .limited = syncHealth[account], let previous = syncRetryAt[account], previous > now {
            health = .limited(until: previous)
        }
        if let gmail = error as? GmailError {
            switch gmail {
            case .limited(_, let hint):
                delay = max(delay, hint.flatMap { $0.isFinite ? $0 : nil } ?? 30)
                health = .limited(until: now)
            case .apiDisabled: health = .apiDisabled
            case .domainPolicy: health = .notAllowedByAdmin
            default: break
            }
        }
        let retry = max(syncRetryAt[account] ?? .distantPast, now.addingTimeInterval(delay))
        if case .limited = health { health = .limited(until: retry) }
        syncRetryAt[account] = retry
        syncHealth[account] = health
    }

    /// A failure for the log. Never account identifiers, SQL, provider bodies or message content.
    nonisolated static func failureDetail(_ error: Error) -> String {
        if let gmail = error as? GmailError { return String(describing: gmail) }
        if let database = error as? DatabaseError { return "sqlite code=\(database.extendedResultCode.rawValue)" }
        return "\(String(reflecting: type(of: error))); code=\((error as NSError).code)"
    }

    private func stopSync(account: String? = nil) {
        for key in Array(syncTasks.keys) where account == nil || account == key {
            syncTasks[key]?.cancel(); syncTasks[key] = nil; syncOwners[key] = nil
        }
    }

    private func selectSyncSource(cloud: Bool, account: String) {
        let changed = syncUsesCloud[account] != cloud
        syncUsesCloud[account] = cloud
        if cloud {
            pageTasks[account]?.cancel(); pageTasks[account] = nil
            pages[account] = nil
            pagingFailures.remove(account)
        } else if changed, active {
            loadPage(account)
        }
        if changed { for id in subscriptions.keys { refresh(id) } }
    }

    private func acceptSyncProgress(_ progress: GmailMailboxSync.Progress, account: String) {
        syncEnumerationComplete[account] = progress.enumerationComplete ?? !progress.hasMore
        // An empty final feed page can complete enumeration without changing a stored row.
        // Observers must still learn that there is no remote list page left to request.
        for id in subscriptions.keys { refresh(id) }
        refreshSyncProgress()
    }

    private func startSync(_ account: String) {
        guard active, access.mailGrant(accountID: account) == .granted,
              syncTasks[account] == nil, let worker = mailboxSync else { return }
        let owner = UUID()
        syncOwners[account] = owner
        syncTasks[account] = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.syncOwners[account] == owner {
                    self.syncTasks[account] = nil; self.syncOwners[account] = nil
                }
            }
            var attempts = 0
            while !Task.isCancelled, self.active,
                  self.access.mailGrant(accountID: account) == .granted {
                do {
                    while let retry = self.syncRetryAt[account], retry > self.clock.now {
                        try await self.clock.sleep(until: retry)
                    }
                    try Task.checkCancellation()
                    let progress = try await worker.pass(account: account, nowMS: Int64(self.clock.now.timeIntervalSince1970 * 1000))
                    try Task.checkCancellation()
                    self.pushFeedFailures[account] = nil
                    self.acceptSyncProgress(progress, account: account)
                    if let retry = self.syncRetryAt[account], retry > self.clock.now {
                        // A concurrent body request may have been rate-limited
                        // while this pass was in flight. Its deadline still wins.
                        self.syncHealth[account] = .limited(until: retry)
                        self.publishAccounts()
                        continue
                    }
                    self.syncRetryAt[account] = nil
                    let moreFill = try await self.queueSyncFill(account)
                    try Task.checkCancellation()
                    attempts = 0
                    self.failures.remove(account)
                    self.lastSync[account] = self.clock.now
                    let more = progress.hasMore || moreFill
                    if !progress.hasMore { await self.afterCaughtUpPass(account) }
                    self.syncHealth[account] = more ? .catchingUp : .live
                    try await self.loadRemovalStatus()
                    self.publishAccounts()
                    try await self.clock.sleep(until: self.clock.now.addingTimeInterval(more ? 2 : 30))
                } catch GmailMailboxSync.Failure.busy, MailCloudFeedSync.Failure.busy {
                    // A push's catch-up is running this account's pass: it brings the same. Not a
                    // failure: no backoff, the account is not marked offline, its reads go on.
                    guard !Task.isCancelled else { return }
                    try? await Task.sleep(for: .seconds(2))
                } catch {
                    guard !Task.isCancelled else { return }
                    switch error {
                    case GmailHistorySync.Failure.wrongAccount, GmailReconcileSync.Failure.wrongAccount,
                         GmailVerificationSync.Failure.wrongAccount:
                        self.syncHealth[account] = .wrongAccount
                        self.publishAccounts()
                        return
                    default: break
                    }
                    attempts = min(attempts + 1, 6)
                    let delay = min(300, 5 * pow(2, Double(attempts - 1)))
                    self.recordReadFailure(error, account: account, minimumDelay: delay)
                    self.publishAccounts()
                    // The next iteration honors this deadline, including after
                    // hiding/reopening Mail or a manual Check mail request.
                }
            }
        }
    }

    private func queueSyncFill(_ account: String) async throws -> Bool {
        // An account on the cloud mailbox is filled by the cloud and pulled in bulk; the
        // per-message fill below is for a service without it.
        if let pull = cloudPull, try await pull.isCloud(account) { kickCloud(); return false }
        let after = fillAfter[account]
        var rows = try await stores.index.read { try MailSyncFill.page(account: account, after: after, in: $0) }
        if rows.isEmpty, after != nil {
            rows = try await stores.index.read { try MailSyncFill.page(account: account, after: nil, in: $0) }
        }
        try Task.checkCancellation()
        fillAfter[account] = rows.last?.cursor
        for row in rows { enqueue(.body(row.id), priority: false) }
        return !rows.isEmpty
    }

    private func refreshRemovalStatus() {
        removalStatusTask?.cancel()
        removalStatusTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.loadRemovalStatus() }
            catch {
                guard !Task.isCancelled else { return }
                self.status.value.store = .unavailable(.unavailable)
            }
        }
    }

    func loadRemovalStatus() async throws {
        let counts = try await stores.index.read { db -> ([String: Int], [String: Int]) in
            // CROSS JOIN keeps SQLite starting from the few held rows. Left to choose, it walked
            // every message on every start (19 ms at 540,000 messages in the Simulator).
            let rows = try Row.fetchAll(db, sql: """
                SELECT a.email,h.kept,count(*) FROM held_removal h CROSS JOIN message m ON m.msg_pk=h.msg_pk
                CROSS JOIN account a ON a.account_pk=m.account_pk GROUP BY a.email,h.kept
                """)
            var held: [String: Int] = [:], kept: [String: Int] = [:]
            for row in rows {
                let account: String = row[0], isKept: Bool = row[1], count: Int = row[2]
                if isKept { kept[account] = count } else { held[account] = count }
            }
            return (held, kept)
        }
        var held = counts.0
        if let intentStore {
            for id in try await intentStore.pendingRemovalReviews() {
                if let review = try await intentStore.removalReview(id) { held[review.account] = max(held[review.account] ?? 0, review.count) }
            }
        }
        try Task.checkCancellation()
        let other = status.value.questions.filter { if case .removalHeld = $0.kind { return false }; return true }
        let questions = other + held.keys.sorted().map { account in
            MailQuestion(id: .init(raw: "removal:" + account), kind: .removalHeld(account: account, count: held[account]!), choices: [.keepHere, .remove])
        }
        if status.value.questions != questions { status.value.questions = questions }
        if keptCounts != counts.1 { keptCounts = counts.1; publishAccounts() }
    }

    func beginRemovalReview(account: String) async throws -> MailRemovalReview {
        guard let intentStore, let removalCoordinator else { throw MailRemovalCoordinator.Failure.invalidReview }
        for id in try await intentStore.pendingRemovalReviews() {
            if let review = try await intentStore.removalReview(id), review.account == account { return review }
        }
        return try await removalCoordinator.review(account: account, at: Int64(Date().timeIntervalSince1970 * 1000))
    }

    func removalReviewInfo(_ id: String) async throws -> MailRemovalReview? {
        try await intentStore?.removalReview(id)
    }

    func removalReviewPage(_ id: String, after: String?) async throws -> MailRemovalReviewPage {
        guard let intentStore, let review = try await intentStore.removalReview(id) else { throw MailRemovalCoordinator.Failure.invalidReview }
        let ids = try await intentStore.removalReviewMessages(id, after: after, limit: 51)
        let shown = Array(ids.prefix(50))
        guard !shown.isEmpty else { return MailRemovalReviewPage(rows: [], next: nil) }
        let rows = try await stores.index.read { db -> [String: MailRemovalReviewRow] in
            let slots = Array(repeating: "?", count: shown.count).joined(separator: ",")
            let rows = try Row.fetchAll(db, sql: """
                SELECT m.gmail_id,t.gmail_id,coalesce(m.subject,t.subject,''),m.internal_date,coalesce(m.from_addr,'')
                FROM message m JOIN thread t ON t.thread_pk=m.thread_pk JOIN account a ON a.account_pk=m.account_pk
                WHERE a.email=? AND m.gmail_id IN (\(slots))
                """, arguments: StatementArguments([review.account] + shown))
            return Dictionary(uniqueKeysWithValues: rows.map { row in
                let message: String = row[0], thread: String = row[1], milliseconds: Int64 = row[3]
                return (message, MailRemovalReviewRow(id: message, conversation: MailConversationID(account: review.account, thread: thread),
                    subject: row[2], sender: row[4], date: milliseconds > 0 ? Date(timeIntervalSince1970: Double(milliseconds) / 1000) : nil))
            })
        }
        return MailRemovalReviewPage(rows: shown.map { rows[$0] ?? MailRemovalReviewRow(id: $0, conversation: nil,
            subject: "Message no longer cached", sender: "", date: nil) }, next: ids.count > 50 ? shown.last : nil)
    }

    func applyRemovalAnswer(_ id: String, choice: MailChoice) async throws {
        guard let removalCoordinator else { throw MailRemovalCoordinator.Failure.invalidReview }
        removalNeedsRepair = true
        do {
            try await removalCoordinator.answer(id, choice: choice, at: Int64(Date().timeIntervalSince1970 * 1000))
            try await loadRemovalStatus()
            let pending = try await intentStore?.pendingRemovalReviews() ?? []
            removalNeedsRepair = !pending.isEmpty
            if !removalNeedsRepair {
                if !projectionNeedsRepair { status.value.store = .ready }
                kickDelivery()
            }
        } catch {
            status.value.store = .cannotSave(.unavailable)
            if let pending = try? await intentStore?.pendingRemovalReviews() { removalNeedsRepair = !pending.isEmpty }
            try? await loadRemovalStatus()
            if !removalNeedsRepair { kickDelivery() }
            throw error
        }
    }

    func discardRemovalReview(_ id: String) async {
        try? await intentStore?.discardRemovalReview(id)
    }

    func resolveDraftQuestion(_ id: MailDraftID, choice: MailChoice) async throws -> MailDraft? {
        await draftWork?.value
        guard let driver = draftDriver else { throw MailDraftDriver.Failure.notFound }
        switch choice {
        case .keepAsDraft: try await driver.keepLegacyAsDraft(id)
        case .checkAgain: try await driver.flush(id)
        case .keepMine, .useOther: try await driver.resolveConflict(id, keepMine: choice == .keepMine)
        default: throw MailDraftDriver.Failure.notEditable
        }
        guard let record = try await driver.record(id) else { return nil }
        draftCache.removeValue(forKey: id)
        draftChanged(record)
        resumeDraftDelivery()
        return [.sent, .deleted].contains(record.state) ? nil : draftCache[id]
    }

    func answer(_ question: MailQuestion.ID, _ choice: MailChoice) {
        if question.raw.hasPrefix("draft:"), let driver = draftDriver {
            let id = MailDraftID(raw: String(question.raw.dropFirst(6)))
            enqueueDraftWork { [weak self] in
                do {
                    switch choice {
                    case .keepAsDraft: try await driver.keepLegacyAsDraft(id)
                    case .checkAgain: try await driver.flush(id)
                    case .keepMine, .useOther:
                        try await driver.resolveConflict(id, keepMine: choice == .keepMine)
                        self?.resumeDraftDelivery()
                    default: return
                    }
                } catch { self?.emit(.draftNotSaved(id, .unavailable)) }
            }
            return
        }
        // Review handles refer to exact staged ids; an account-level notice is not
        // enough authority to include messages that arrived after it was displayed.
        Task { [weak self] in try? await self?.applyRemovalAnswer(question.raw, choice: choice) }
    }
}

extension MailLiveSource {
    func prepareDrafts(intent: MailIntentStore, scope: String, api: any GmailDraftAPI,
                       contextAllowed: @escaping @Sendable () async -> Bool,
                       compose: @escaping @Sendable (MailDraftRecord.Snapshot) throws -> GmailDraftComposition) async throws {
        guard draftDriver == nil else { return }
        try await intent.importLegacyDrafts(scope: scope, accounts: Set(access.connectedAccountIDs))
        let driver = MailDraftDriver(scope: scope, store: intent, api: api,
            token: { [access] account in try await access.mailAccessToken(accountID: account).value },
            allowed: { [weak self] account in
                guard await contextAllowed() else { return false }
                return await self?.canDeliver(account) ?? false
            }, compose: compose, changed: { [weak self] record, becamePending in
                Task { @MainActor in
                    self?.draftChanged(record)
                    if becamePending { self?.resumeDraftDelivery() }
                }
            })
        draftDriver = driver
        durablePendingDraftSends = try await driver.hasPendingSends()
        // Bounded startup window. Additional records remain in the durable store.
        for record in try await driver.records() { draftChanged(record) }
        refreshDrafts()
        resumeDraftDelivery()
    }
    private func enqueueDraftWork(_ work: @escaping @MainActor () async -> Void) {
        let previous = draftWork
        draftWork = Task { await previous?.value; await work() }
    }
    private static func draftRow(_ record: MailDraftRecord, uniqueDraft: Bool) -> MailRow {
        let draft = record.snapshot, snippet = draft.body.blocks.flatMap(\.runs).map(\.text).joined(separator: " ")
        let id = uniqueDraft ? MailConversationID(account: draft.account, thread: draft.id.rowThread) : draft.conversation
        return MailRow(id: id, key: MailOrderKey(group: 0,
            sortKey: Int64(draft.editedAt.timeIntervalSince1970 * 1000), tie: MailMessageImporter.tie(account: draft.account, thread: draft.id.raw)),
            date: draft.editedAt, people: draft.to, peopleTotal: draft.to.count, messageCount: 1,
            subject: draft.subject, snippet: String(snippet.prefix(300)), isUnread: false, isStarred: false,
            isImportant: false, hasAttachment: !draft.attachments.isEmpty, isInvitation: false,
            inInbox: false, isMuted: false, hasPendingChange: record.needsDelivery, fromGmailSearch: false,
            labels: [], reason: .draft(firstLine: String(snippet.prefix(100))))
    }
    private func draftReceipt() -> MailReceipt {
        let sequence = nextActionSequence; nextActionSequence += 1
        return MailReceipt(sequence: UInt64(sequence), count: 1)
    }
    private func draftChanged(_ record: MailDraftRecord) {
        let id = record.snapshot.id, previous = draftStates[id]
        let previousConversation = draftCache[id]?.conversation
        let previousEditToken = draftCache[id]?.editToken
        if let generation = draftGenerations[id], generation > record.generation { return }
        draftGenerations[id] = record.generation
        draftCacheOrder.removeAll { $0 == id }; draftCacheOrder.append(id)
        while draftCacheOrder.count > 100 {
            guard let victim = draftCacheOrder.first(where: { !draftSaveFailures.contains($0) && $0 != id }) else { break }
            draftCacheOrder.removeAll { $0 == victim }
            draftCache.removeValue(forKey: victim); draftStates.removeValue(forKey: victim); draftGenerations.removeValue(forKey: victim); draftSentMessages.removeValue(forKey: victim); draftRemoteMessages.removeValue(forKey: victim)
        }
        if let driver = draftDriver {
            Task { [weak self] in
                if let pending = try? await driver.hasPendingSends() { self?.durablePendingDraftSends = pending }
            }
        }
        var draft = record.snapshot.value
        if record.state == .editing, record.awaitingFirstEdit != true {
            let saved: MailDraft.SyncState = record.remote != nil && record.revision == record.acknowledgedRevision
                && !record.conflict && record.pending == nil ? .gmail : .local
            draft.syncState = saved
            emit(.draftSaved(id, draft.editedAt, saved))
        }
        switch record.state {
        case .held: draft.delivery = draft.schedule.map { .scheduled($0.at) } ?? .held(until: record.sendAt ?? Date())
        case .sending: draft.delivery = .sending
        case .uncertain: draft.delivery = .checking
        case .failed: draft.delivery = .failed(.other)
        default: break
        }
        if record.deliveryFailed == true, record.state != .uncertain { draft.delivery = .failed(.other) }
        if let cached = draftCache[id], cached.editedAt > draft.editedAt,
           cached.editToken == draft.editToken || record.conflict {
            var newer = cached; newer.delivery = draft.delivery; draftCache[id] = newer
        } else { draftCache[id] = draft }
        if let previousEditToken, previousEditToken != draft.editToken, draft.syncState == .gmail {
            emit(.draftRefreshed(draft))
        }
        draftStates[id] = record.state
        draftSentMessages[id] = record.sentMessage
        draftRemoteMessages[id] = record.remote.map { MailMessageID(account: draft.account, message: $0.message.id) }
        let questionID = MailQuestion.ID(raw: "draft:" + id.raw)
        status.value.questions.removeAll { $0.id == questionID }
        if record.conflict {
            status.value.questions.append(MailQuestion(id: questionID, kind: .draftChangedElsewhere(id), choices: [.keepMine, .useOther]))
        } else if record.state == .uncertain {
            status.value.questions.append(MailQuestion(id: questionID, kind: .sendUnconfirmed(id, draftStillInGmail: nil), choices: record.legacyReview == true ? [.keepAsDraft] : [.checkAgain]))
        }
        if (record.state == .sent || record.state == .deleted), let remoteMessageID = record.remote?.message.id {
            let account = draft.account.lowercased()
            let myAddresses = Set(accounts.filter { $0.id.lowercased() == account }.flatMap {
                [$0.id.lowercased()] + $0.identities.map { $0.address.lowercased() }
            }).union([account])
            let writer = writer
            Task {
                _ = try? await writer.transact { db in
                    try MailIndexWriter.pruneConsumedDraftMessage(account: account, gmailID: remoteMessageID,
                                                                 myAddresses: myAddresses, in: db)
                }
            }
        }
        if record.state == .sent && previous != nil && previous != .sent {
            emit(.sent(id, draft.conversation))
            if record.thenDone { _ = apply(.done, to: .conversations([draft.conversation])) }
        }
        if record.state == .failed && previous != nil && previous != .failed { emit(.sendFailed(id, .other)) }
        for (token, subscription) in conversationSubscriptions where subscription.id == draft.conversation || subscription.id == previousConversation { refreshConversation(token) }
        for token in subscriptions.keys { refresh(token) }
    }
    /// Called only by the opted-in nightly job. The Inbox view's indexed page bounds
    /// both the threads visited and the conversations hydrated during a pass.
    func overnightCandidates(since: Date, limit: Int, accounts enabled: Set<String>, before: MailOrderKey?) async throws
        -> (conversations: [MailConversation], next: MailOrderKey?) {
        guard draftDriver != nil, limit > 0 else { return ([], nil) }
        let requested = Set(enabled.map { $0.lowercased() })
        let allowed = Set(accounts.filter { $0.state == .connected && requested.contains($0.id.lowercased()) && deliveryAllowed($0.id) }.map { $0.id.lowercased() })
        guard !allowed.isEmpty else { return ([], nil) }
        let count = min(limit, 24)
        let page = try await MailIndexReader(stores: stores).page(
            PageRequest(view: .unified(.inbox), account: nil, filters: [], before: before, limit: count + 1, allowedAccounts: allowed))
        let cutoff = Int64(since.timeIntervalSince1970 * 1000)
        let scanned = page.prefix(count)
        let recent = scanned.filter { $0.lastDate >= cutoff }.map { MailConversationID(account: $0.account, thread: $0.thread) }
        var candidates: [MailConversation] = []
        for id in recent {
            try Task.checkCancellation()
            guard let conversation = try await overnightConversation(id) else { continue }
            candidates.append(conversation)
        }
        for candidate in candidates { try checkComposerEvidenceAccess(for: candidate.id) }
        let next = page.count > count && page[count].sortKey >= cutoff ? scanned.last.map { MailOrderKey(group: 0, sortKey: $0.sortKey, tie: $0.tie) } : nil
        return (candidates, next)
    }

    func overnightConversation(_ id: MailConversationID) async throws -> MailConversation? {
        try checkComposerEvidenceAccess(for: id)
        let expected = try await stores.index.read { try MailOvernightDrafts.latestInbound(id, in: $0) }
        guard let expected, let driver = draftDriver,
              try await driver.permitsOvernightDraft(conversation: id, anchor: expected),
              var value = try await MailConversationReader(stores: stores).conversation(id, maximumMessages: 32),
              let latest = value.messages.last, latest.id.message == expected, latest.canReply, !latest.isMine,
              latest.isAutoSubmitted == false, !value.isMuted, value.snoozedUntil == nil, value.system == nil,
              !value.messages.contains(where: { $0.isUnsentDraft }) else { return nil }
        value.messages = Array(value.messages.suffix(6))
        for i in value.messages.indices { value.messages[i].bcc = [] }
        try checkComposerEvidenceAccess(for: id)
        return value
    }

    /// No send, delivery or network operations. The local native editing draft remains
    /// awaiting its first user edit and is visible via the normal Drafts store on restart.
    func saveOvernightDraft(body: String, for id: MailConversationID, anchor: MailMessageID,
                            isEnabled: @escaping @Sendable () -> Bool) async throws -> Bool {
        guard anchor.account == id.account, body.utf8.count <= 16000, isEnabled(),
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let driver = draftDriver,
              deliveryAllowed(id.account),
              let conversation = try await overnightConversation(id), let message = conversation.messages.last,
              message.id == anchor, let account = accounts.first(where: { $0.id == id.account && $0.state == .connected }),
              let from = account.identities.first(where: \.isDefault) else { return false }
        let rfc = try await stores.index.read { db in
            try String.fetchOne(db, sql: """
                SELECT m.rfc_message_id FROM message m JOIN account a USING(account_pk)
                WHERE a.email=? AND m.gmail_id=?
                """, arguments: [id.account,anchor.message])
        }
        let mine = Set(accounts.flatMap { [$0.id.lowercased()] + $0.identities.map { $0.address.lowercased() } })
        let recipients = MailReplyRules.recipients(for: .reply(to: anchor), original: message, myAddresses: mine)
        guard let rfc, !rfc.isEmpty, recipients.to.count == 1,
              MailAddressRules.isValid(recipients.to[0].address) else { return false }
        var draft = MailDraft(id: MailOvernightDrafts.draftID(for: id, anchor: anchor),
            conversation: id, account: id.account, isReply: true, isForward: false, from: from,
            to: recipients.to, cc: [], bcc: [], subject: MailReplyRules.subject(for: .reply(to: anchor), original: conversation.subject),
            body: MailPlainText.text(body), signature: from.hasSignature ? MailBodyHTML.bananaSignature : nil,
            quote: nil, attachments: [], format: .banana, schedule: nil, remindIfNoReply: nil,
            delivery: nil, encodedBytes: body.utf8.count, editedAt: Date())
        draft.replyToMessage = anchor
        var value = MailDraftRecord(scope: driver.scope, snapshot: .init(draft))
        value.snapshot.inReplyTo = rfc
        value.awaitingFirstEdit = true
        try checkComposerEvidenceAccess(for: id)
        let permit = MailOvernightSavePermit(), token = UUID()
        overnightSaves[token] = (id.account, permit)
        defer { overnightSaves[token] = nil }
        let inserted = try await withTaskCancellationHandler {
            try await driver.insertOvernightDraft(value, anchor: anchor, stores: stores, isEnabled: { permit.valid && isEnabled() })
        } onCancel: { permit.invalidate() }
        guard inserted else { return false }
        draftChanged(value)
        return true
    }

    /// Questions, a note or a no-reply reason from the overnight pass, kept for the morning under
    /// the same checks as an overnight draft. No send, delivery or network operations.
    func saveOvernightOutcome(_ payload: Data, for id: MailConversationID, anchor: MailMessageID,
                              isEnabled: @escaping @Sendable () -> Bool) async throws -> Bool {
        guard anchor.account == id.account, payload.count <= 64_000, isEnabled(), let driver = draftDriver,
              let conversation = try await overnightConversation(id), conversation.messages.last?.id == anchor,
              accounts.contains(where: { $0.id == id.account && $0.state == .connected }) else { return false }
        let rfc = try await stores.index.read { db in
            try String.fetchOne(db, sql: """
                SELECT m.rfc_message_id FROM message m JOIN account a USING(account_pk)
                WHERE a.email=? AND m.gmail_id=?
                """, arguments: [id.account,anchor.message])
        }
        guard let rfc, !rfc.isEmpty else { return false }
        try checkComposerEvidenceAccess(for: id)
        let permit = MailOvernightSavePermit(), token = UUID()
        overnightSaves[token] = (id.account, permit)
        defer { overnightSaves[token] = nil }
        return try await withTaskCancellationHandler {
            try await driver.insertOvernightOutcome(payload, conversation: id, anchor: anchor, rfcID: rfc, stores: stores,
                                                    isEnabled: { permit.valid && isEnabled() })
        } onCancel: { permit.invalidate() }
    }

    /// A saved overnight draft's facts, for 👍 / 👎 when the owner opens it.
    func recordOvernightOutcome(_ payload: Data, for id: MailConversationID, anchor: MailMessageID) async throws {
        guard anchor.account == id.account, let driver = draftDriver else { return }
        try await driver.recordOvernightOutcome(payload, conversation: id, anchor: anchor.message)
    }

    /// What the overnight pass left on a conversation, and the message it answers.
    func overnightOutcome(for id: MailConversationID) async -> (anchor: MailMessageID, payload: Data)? {
        guard let driver = draftDriver, accounts.contains(where: { $0.id == id.account && $0.state == .connected }),
              let found = try? await driver.overnightOutcome(conversation: id) else { return nil }
        return (MailMessageID(account: id.account, message: found.anchor), found.payload)
    }

    func clearOvernightOutcome(for id: MailConversationID) async {
        try? await draftDriver?.clearOvernightOutcome(conversation: id)
    }

    func newDraft(_ kind: MailDraftKind) async -> MailDraft {
        let account: String
        switch kind {
        case .new(let selected): account = selected ?? accounts.first(where: { $0.state == .connected && deliveryAllowed($0.id) })?.id ?? ""
        case .reply(let message), .replyAll(let message), .forward(let message): account = message.account
        case .toAddress: account = accounts.first(where: { $0.state == .connected && deliveryAllowed($0.id) })?.id ?? ""
        }
        let id = MailDraftID(raw: UUID().uuidString.lowercased())
        var draft = MailDraft(id: id, conversation: .init(account: account, thread: "local:" + id.raw), account: account,
            isReply: false, isForward: false, from: .init(account: account, address: account, name: nil, isDefault: true, hasSignature: !account.isEmpty),
            to: [], cc: [], bcc: [], subject: "", body: .init(blocks: []), signature: account.isEmpty ? nil : MailBodyHTML.bananaSignature,
            quote: nil, attachments: [],
            format: .banana, schedule: nil, remindIfNoReply: nil, delivery: nil, encodedBytes: 0, editedAt: Date())
        var replyID: String?, forwardMessageID: String?
        do {
            guard let driver = draftDriver, !account.isEmpty else { throw MailDraftDriver.Failure.notFound }
            switch kind {
            case .new: break
            case .toAddress(let addresses, let subject):
                draft.to = addresses.map { MailPerson(name: nil, address: $0, isMe: false, isKnown: false, fromTheirMail: false) }
                draft.subject = subject ?? ""
            case .reply(let message), .replyAll(let message), .forward(let message):
                let identity = try await stores.index.read { db -> (String, String?)? in
                    guard let row = try Row.fetchOne(db, sql: "SELECT t.gmail_id,m.rfc_message_id FROM message m JOIN thread t ON t.thread_pk=m.thread_pk JOIN account a ON a.account_pk=m.account_pk WHERE a.email=? AND m.gmail_id=?", arguments: [account, message.message]) else { return nil }
                    return (row[0], row[1])
                }
                guard let identity, let conversation = await conversation(.init(account: account, thread: identity.0)),
                      var original = conversation.messages.first(where: { $0.id == message }) else { throw MailDraftDriver.Failure.notFound }
                let forward: Bool; if case .forward = kind { forward = true } else { forward = false }
                if forward {
                    try await conversationLoader.body(message)
                    if let hydrated = await self.conversation(conversation.id)?.messages.first(where: { $0.id == message }) { original = hydrated }
                } else {
                    guard original.canReply else { throw MailDraftDriver.Failure.notFound }
                    if let existing = try await driver.editableReply(in: conversation.id, message: message, rfcID: identity.1) {
                        draftChanged(existing)
                        return draftCache[existing.snapshot.id] ?? existing.snapshot.value
                    }
                    draft.replyToMessage = message
                }
                let originalBody = await body(message)
                draft.conversation = conversation.id; draft.isReply = !forward; draft.isForward = forward
                let recipients = MailReplyRules.recipients(for: kind, original: original, myAddresses: Set(accounts.map { $0.id.lowercased() }))
                draft.to = recipients.to; draft.cc = recipients.cc
                draft.subject = MailReplyRules.subject(for: kind, original: conversation.subject)
                if originalBody != .notOnDevice {
                    draft.quote = MailReplyRules.quote(message: original, body: originalBody, subject: conversation.subject, forward: forward)
                }
                replyID = forward ? nil : identity.1
                if forward {
                    forwardMessageID = message.message
                    draft.attachments = original.attachments.map {
                        MailDraftAttachment(id: $0.id.part, name: $0.name, bytes: $0.bytes, file: nil, isExecutable: $0.isExecutable)
                    }
                }
            }
            do {
                try await driver.create(draft, inReplyTo: replyID, forwardMessageID: forwardMessageID, awaitingFirstEdit: true)
            } catch MailDraftDriver.Failure.changed {
                guard let anchor = draft.replyToMessage,
                      let existing = try await driver.editableReply(in: draft.conversation, message: anchor, rfcID: replyID) else {
                    throw MailDraftDriver.Failure.changed
                }
                draftChanged(existing)
                return draftCache[existing.snapshot.id] ?? existing.snapshot.value
            }
            draftCache[id] = draft; draftStates[id] = .editing
        } catch {
            // The composer retains this value and receives an explicit save failure.
            draftCache[id] = draft; status.value.store = .cannotSave(.unavailable); emit(.draftNotSaved(id, .unavailable))
        }
        return draft
    }

    // MARK: - Assistant Triage & Drafting

    struct AssistantTriageTarget: Sendable {
        let conversationID: MailConversationID
        let selectionKey: String
        let subject: String
        let sender: String
        let date: Date
        let oneClickUnsubscribeURL: URL?
    }

    struct AssistantReplyPreview: Sendable {
        let conversationID: MailConversationID
        let messageID: MailMessageID
        let account: String
        let to: [String]
        let cc: [String]
        let subject: String
        let threadSubject: String
        let originalSender: String
    }

    func assistantResolveLabel(named name: String, account: String) async throws -> MailLabelRef {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else {
            throw AssistantFailure(message: "Specify which label to apply or remove.")
        }
        let lowerAccount = account.lowercased()
        let result = try await stores.index.read { db -> (found: MailLabelRef?, available: [String]) in
            let rows = try Row.fetchAll(db, sql: """
                SELECT l.gmail_id, l.name, l.background_color
                FROM label l
                JOIN account a ON a.account_pk = l.account_pk
                WHERE lower(a.email) = ? AND l.kind = 1
                ORDER BY l.name COLLATE NOCASE
                """, arguments: [lowerAccount])
            var found: MailLabelRef? = nil
            var available: [String] = []
            for row in rows {
                let id: String = row["gmail_id"]
                let labelName: String = row["name"]
                let color: String? = row["background_color"]
                if available.count < 8 { available.append(labelName) }
                if labelName.caseInsensitiveCompare(wanted) == .orderedSame || id.caseInsensitiveCompare(wanted) == .orderedSame {
                    found = MailLabelRef(id: id, name: labelName, colorHex: color)
                }
            }
            return (found, available)
        }
        if let found = result.found { return found }
        if result.available.isEmpty {
            throw AssistantFailure(message: "Label “\(wanted)” wasn’t found in Email.")
        }
        throw AssistantFailure(message: "Label “\(wanted)” wasn’t found. Available labels: \(result.available.joined(separator: ", ")).")
    }

    func assistantResolveTriageTargets(
        selectionKeys: [String],
        query: String?,
        sender: String?,
        mailbox: AssistantMailQuery.Mailbox?,
        limit: Int = 10
    ) async throws -> [AssistantTriageTarget] {
        let accounts = readAccounts
        guard !accounts.isEmpty else { throw MailAccessError.notGranted }

        var matched: [(row: IndexRow, key: String)] = []
        var seenConversations = Set<MailConversationID>()
        if !selectionKeys.isEmpty {
            for key in selectionKeys {
                let found = try await resolveThreadCandidates(
                    selectionKey: key,
                    query: nil,
                    sender: nil,
                    mailbox: nil,
                    label: nil,
                    hasAttachment: nil,
                    limit: 1,
                    accounts: accounts
                )
                for entry in found {
                    let cid = MailConversationID(account: entry.row.account, thread: entry.row.thread)
                    if seenConversations.insert(cid).inserted {
                        matched.append(entry)
                    }
                }
            }
        } else {
            let found = try await resolveThreadCandidates(
                selectionKey: nil,
                query: query,
                sender: sender,
                mailbox: mailbox,
                label: nil,
                hasAttachment: nil,
                limit: limit,
                accounts: accounts
            )
            for entry in found {
                let cid = MailConversationID(account: entry.row.account, thread: entry.row.thread)
                if seenConversations.insert(cid).inserted {
                    matched.append(entry)
                }
            }
        }

        var targets: [AssistantTriageTarget] = []
        for entry in matched.prefix(limit) {
            let cid = MailConversationID(account: entry.row.account, thread: entry.row.thread)
            let conv = await conversation(cid)
            let unsubURL: URL?
            if case .oneClick(let url) = conv?.unsubscribe { unsubURL = url }
            else { unsubURL = nil }
            let person = Self.displayPerson(for: entry.row, mailbox: mailbox)
            targets.append(AssistantTriageTarget(
                conversationID: cid,
                selectionKey: entry.key,
                subject: entry.row.subject.isEmpty ? "(No subject)" : String(entry.row.subject.prefix(160)),
                sender: person.isEmpty ? cid.account : person,
                date: Date(timeIntervalSince1970: Double(entry.row.lastDate) / 1000),
                oneClickUnsubscribeURL: unsubURL
            ))
        }
        return targets
    }

    func assistantApply(_ change: MailChange, to conversationIDs: [MailConversationID]) async throws -> MailReceipt {
        let accounts = readAccounts
        guard !accounts.isEmpty, !conversationIDs.isEmpty else { throw MailAccessError.notGranted }
        guard permitsChanges(to: .conversations(conversationIDs)) else {
            throw AssistantFailure(message: "Sending or modifying email isn’t permitted on this account.")
        }
        let readings = try await stores.index.read { db -> [MailActionReading] in
            var result: [MailActionReading] = []
            for cid in conversationIDs {
                guard let row = try Row.fetchOne(db, sql: """
                    SELECT t.last_date, t.arrival_seq
                    FROM thread t
                    JOIN account a ON a.account_pk = t.account_pk
                    WHERE lower(a.email) = ? AND t.gmail_id = ?
                    """, arguments: [cid.account.lowercased(), cid.thread]) else {
                    throw AssistantFailure(message: "One of the selected email threads is no longer on this device.")
                }
                result.append(MailActionReading(
                    id: cid,
                    asOf: row["last_date"],
                    arrivalSequence: row["arrival_seq"]
                ))
            }
            return result
        }
        let receipt = apply(change, to: .reading(readings))
        guard receipt.sequence != 0 else {
            throw AssistantFailure(message: "Could not apply the email change right now.")
        }
        return receipt
    }

    func assistantPrepareReplyPreview(
        selectionKey: String?,
        query: String?,
        sender: String?,
        mode: AssistantMailQuery.MailReplyRequest.ReplyMode,
        overrideTo: [String],
        overrideCc: [String]
    ) async throws -> AssistantReplyPreview {
        let accounts = readAccounts
        guard !accounts.isEmpty else { throw MailAccessError.notGranted }
        let matches = try await resolveThreadCandidates(
            selectionKey: selectionKey,
            query: query,
            sender: sender,
            mailbox: nil,
            label: nil,
            hasAttachment: nil,
            limit: 4,
            accounts: accounts
        )
        guard !matches.isEmpty else {
            throw AssistantFailure(message: "I couldn’t find that email thread on this device.")
        }
        guard matches.count == 1, let match = matches.first else {
            let titles = matches.prefix(3).map(\.row.subject).joined(separator: ", ")
            throw AssistantFailure(message: "Multiple threads matched (\(titles)). Specify which thread to reply to.")
        }
        let cid = MailConversationID(account: match.row.account, thread: match.row.thread)
        guard let conv = await conversation(cid) else {
            throw AssistantFailure(message: "Open the email thread in Email once before replying.")
        }
        let original = MailReplyRules.original(in: conv)
            ?? conv.messages.last(where: { !$0.isUnsentDraft })
        guard let original else {
            throw AssistantFailure(message: "This thread has no message to reply to.")
        }
        let draftKind: MailDraftKind
        switch mode {
        case .reply:
            guard original.canReply else { throw AssistantFailure(message: "This message cannot be replied to.") }
            draftKind = .reply(to: original.id)
        case .replyAll:
            guard original.canReply else { throw AssistantFailure(message: "This message cannot be replied to.") }
            draftKind = .replyAll(to: original.id)
        case .forward:
            draftKind = .forward(original.id)
        }
        let mine = Set(self.accounts.flatMap { [$0.id.lowercased()] + $0.identities.map { $0.address.lowercased() } })
        let derived = MailReplyRules.recipients(for: draftKind, original: original, myAddresses: mine)
        let toList = overrideTo.isEmpty ? derived.to.map(\.address) : overrideTo
        let ccList = overrideCc.isEmpty ? derived.cc.map(\.address) : overrideCc
        guard !toList.isEmpty else {
            throw AssistantFailure(message: "Specify at least one recipient email address.")
        }
        let subject = MailReplyRules.subject(for: draftKind, original: conv.subject)
        let senderLabel: String = {
            let trimmed = original.from.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? original.from.address : trimmed
        }()
        return AssistantReplyPreview(
            conversationID: cid,
            messageID: original.id,
            account: cid.account,
            to: toList,
            cc: ccList,
            subject: subject,
            threadSubject: conv.subject,
            originalSender: senderLabel
        )
    }

    func assistantCreateAndSaveDraft(
        kind: MailDraftKind,
        to: [String],
        cc: [String],
        bcc: [String],
        subject: String,
        body: String
    ) async throws -> MailDraft {
        var draft = await newDraft(kind)
        guard !draft.account.isEmpty, deliveryAllowed(draft.account) else {
            throw AssistantFailure(message: "Connect an Email account that allows composing before saving a draft.")
        }
        func toPeople(_ emails: [String]) -> [MailPerson] {
            emails.map { MailPerson(name: nil, address: $0, isMe: false, isKnown: false, fromTheirMail: false) }
        }
        if !to.isEmpty { draft.to = toPeople(to) }
        if !cc.isEmpty { draft.cc = toPeople(cc) }
        if !bcc.isEmpty { draft.bcc = toPeople(bcc) }
        if !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft.subject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        draft.body = MailPlainText.text(body)
        draft.editedAt = Date()
        save(draft)
        await draftWork?.value
        if draftSaveFailures.contains(draft.id) {
            throw AssistantFailure(message: "Couldn’t save the email draft to Email.")
        }
        return draft
    }

    /// The composer's suggestions: the people in his mail whose name, address or domain begin with
    /// what is typed, those he has written to first (`MailCorrespondents`), read off the main thread.
    func people(matching text: String, limit: Int) async -> [MailPerson] {
        let mine = Set(accounts.map { $0.id.lowercased() } + accounts.flatMap(\.identities).map { $0.address.lowercased() })
        return (try? await stores.index.read { db in
            try MailCorrespondents.search(text, limit: limit, mine: mine, in: db)
        }) ?? []
    }

    /// The account's identity also restores its default signature. Keep any signature already on
    /// the draft, including one imported from Gmail.
    func changeIdentity(of id: MailDraftID, to address: String) async -> MailDraft? {
        guard var value = await draft(id), draftStates[id] == nil || draftStates[id] == .editing,
              let identity = accounts.first(where: { $0.id == value.account })?.identities
                .first(where: { $0.address.lowercased() == address.lowercased() }) else { return nil }
        value.from = identity
        if value.signature == nil, identity.hasSignature {
            value.signature = MailBodyHTML.bananaSignature
        }
        value.editedAt = Date()
        save(value)
        return draftCache[id] ?? value
    }

    func draft(_ id: MailDraftID) async -> MailDraft? {
        if let cached = draftCache[id] { return cached }
        guard let record = try? await draftDriver?.record(id) else { return nil }
        draftChanged(record); return draftCache[id]
    }
    func save(_ draft: MailDraft) {
        draftCache[draft.id] = draft
        guard let driver = draftDriver else { emit(.draftNotSaved(draft.id, .unavailable)); return }
        enqueueDraftWork { [weak self] in
            do { try await driver.save(draft); self?.draftSaveFailures.remove(draft.id) }
            catch { self?.draftCache[draft.id] = draft; self?.draftSaveFailures.insert(draft.id); self?.status.value.store = .cannotSave(.unavailable); self?.emit(.draftNotSaved(draft.id, .unavailable)); return }
            self?.resumeDraftDelivery()
        }
    }
    @discardableResult func send(_ id: MailDraftID, _ options: MailSendOptions) -> MailReceipt {
        guard let driver = draftDriver else { return MailReceipt(sequence: 0, count: 0) }
        let receipt = draftReceipt(), expectedEditToken = draftCache[id]?.editToken
        enqueueDraftWork { [weak self] in
            guard self?.draftSaveFailures.contains(id) == false else { self?.emit(.notSaved(receipt, .unavailable)); return }
            do { try await driver.queueSend(id, options: options, expectedEditToken: expectedEditToken); self?.emit(.applied(receipt, count: 1)) }
            catch { self?.emit(.notSaved(receipt, .unavailable)); return }
            self?.resumeDraftDelivery()
        }
        return receipt
    }
    func cancelSend(_ id: MailDraftID) async -> Bool {
        await draftWork?.value
        return (try? await draftDriver?.cancelSend(id)) ?? false
    }
    func rewriteAsText(_ id: MailDraftID) async -> MailDraft? {
        await draftWork?.value
        do {
            let value = try await draftDriver?.rewriteAsText(id)
            if let value { draftCache[id] = value; resumeDraftDelivery() }
            return value
        } catch { emit(.draftNotSaved(id, .unavailable)); return nil }
    }
    func addAttachment(_ file: URL, to id: MailDraftID) async -> MailDraftAttachment? {
        await addAttachment(file, to: id, basedOn: nil)
    }
    func addAttachment(_ file: URL, to id: MailDraftID, basedOn editToken: String?) async -> MailDraftAttachment? {
        await draftWork?.value
        do { return try await draftDriver?.addAttachment(file, to: id, basedOn: editToken) }
        catch { emit(.draftNotSaved(id, .unavailable)); return nil }
    }
    func removeAttachment(_ attachment: String, from id: MailDraftID) {
        removeAttachment(attachment, from: id, basedOn: nil)
    }
    func removeAttachment(_ attachment: String, from id: MailDraftID, basedOn editToken: String?) {
        guard let driver = draftDriver else { return }
        enqueueDraftWork { [weak self] in
            do { try await driver.removeAttachment(attachment, from: id, basedOn: editToken) }
            catch { self?.emit(.draftNotSaved(id, .unavailable)) }
        }
    }
    func retrySend(_ id: MailDraftID) { guard let driver = draftDriver else { return }; enqueueDraftWork { try? await driver.retry(id) } }
    @discardableResult func discard(_ id: MailDraftID) -> MailReceipt {
        guard let driver = draftDriver else { return MailReceipt(sequence: 0, count: 0) }
        let receipt = draftReceipt(); draftUndo[receipt.sequence] = id
        enqueueDraftWork { [weak self] in
            do { try await driver.discard(id); self?.emit(.applied(receipt, count: 1)); try await driver.flush(id) }
            catch { self?.emit(.notSaved(receipt, .unavailable)) }
        }
        return receipt
    }
    var hasUnfinishedSends: Bool { durablePendingDraftSends || draftStates.values.contains { [.held, .sending, .uncertain].contains($0) } }
    func finishSends(within limit: TimeInterval) async {
        await draftWork?.value
        guard let driver = draftDriver else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                var cursor = ""
                repeat {
                    guard !Task.isCancelled else { return }
                    let records = (try? await driver.pendingRecords(after: cursor)) ?? []
                    guard let last = records.last else { return }
                    for record in records where [.held, .sending, .uncertain].contains(record.state) {
                        guard !Task.isCancelled else { return }
                        try? await driver.flush(record.snapshot.id, now: Date())
                    }
                    cursor = last.snapshot.id.raw
                } while true
            }
            group.addTask { try? await Task.sleep(for: .seconds(max(0, limit))) }
            await group.next(); group.cancelAll()
        }
    }

    private func refreshDrafts() {
        guard active, draftReadTask == nil, let driver = draftDriver else { return }
        let connected = accounts.filter { $0.state == .connected }.map(\.id)
        draftReadTask = Task { [weak self] in
            defer { self?.draftReadTask = nil }
            for account in connected {
                let scan = UUID().uuidString
                var cursor: String?, seen = Set<String>(), complete = true
                repeat {
                    guard !Task.isCancelled, self?.active == true else { return }
                    do { cursor = try await driver.syncPage(account: account, pageToken: cursor, scan: scan) }
                    catch { complete = false; break } // Preserve cached drafts and local intent on incomplete reads.
                    if let cursor, !seen.insert(cursor).inserted { complete = false; break }
                } while cursor != nil
                if complete { try? await driver.finishScan(account: account, scan: scan) }
            }
        }
    }
    /// What the outgoing store says now, for the next launch (`MailOutgoingMirror`).
    private func recordOutgoingWork() async {
        guard let intentStore else { return }
        if let waiting = try? await intentStore.hasOutgoingWork() { MailOutgoingMirror.record(waiting) }
    }
    private func resumeDraftDelivery() {
        guard deliveryRuns, let driver = draftDriver else { return }
        MailOutgoingMirror.record(true)
        if draftDeliveryTask != nil { draftDeliveryDirty = true; return }
        draftWake?.cancel(); draftWake = nil
        draftDeliveryTask = Task { [weak self, clock] in
            let nextWake: Date?
            do { nextWake = try await driver.deliverPending(at: clock.now) }
            catch is CancellationError { nextWake = nil }
            catch { nextWake = clock.now.addingTimeInterval(30) } // A failed read cannot establish that the queue is empty.
            guard let self else { return }
            self.draftDeliveryTask = nil
            if self.draftDeliveryDirty { self.draftDeliveryDirty = false; self.resumeDraftDelivery(); return }
            await self.recordOutgoingWork()
            guard self.deliveryRuns, let nextWake else { return }
            let deadline = max(nextWake, clock.now.addingTimeInterval(0.1))
            self.draftWake = Task { [weak self] in
                do { try await clock.sleep(until: deadline) }
                catch { return }
                self?.resumeDraftDelivery()
            }
        }
    }
}

/// The Inbox's counts as a place's (`MailPlaceCount`): unread conversations and all of them,
/// each capped where the index stops counting, "10,000+".
enum MailInboxCount {
    static let cap = 10_000

    static func place(unread: Int, total: MailCount) -> MailPlaceCount {
        MailPlaceCount(unread: MailCount(value: min(cap, unread), isAtLeast: unread > cap), total: total)
    }
}


extension MailLiveSource {
    private func recordSyncCompleted(account: String, count: Int) {
        guard count > 0 else { return }
        syncCompleted[account, default: 0] += count
        refreshSyncProgress()
    }

    /// Coalesce committed batches. Off-screen headers do no counting and no polling is added.
    private func refreshSyncProgress() {
        progressRevision &+= 1
        guard let progress = syncProgress, progress.observers > 0 else {
            progressReadTask?.cancel(); progressReadTask = nil; progressReadToken = UUID()
            return
        }
        if progressReadTask != nil { progressReadAgain = true; return }
        let token = UUID(); progressReadToken = token
        progressReadTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.progressReadToken == token { self.progressReadTask = nil } }
            repeat {
                self.progressReadAgain = false
                let revision = self.progressRevision
                let accounts = self.accounts.filter { $0.state == .connected }
                let ids = accounts.map(\.id)
                let completed = ids.reduce(0) { $0 + (self.syncCompleted[$1] ?? 0) }
                let known = ids.allSatisfy { self.syncEnumerationComplete[$0] == true }
                do {
                    let remaining = try await self.stores.index.read { try MailSyncProgressReader.pending(accounts: ids, in: $0) }
                    guard !Task.isCancelled, self.progressReadToken == token else { return }
                    // Never combine a stale queue count with newer completion counters.
                    if revision != self.progressRevision { self.progressReadAgain = true; continue }
                    let involved = accounts.filter { (remaining[$0.id]?.count ?? 0) > 0 || self.syncEnumerationComplete[$0.id] != true }
                    let paused = !involved.isEmpty && involved.allSatisfy { Self.syncProgressPaused($0.health) }
                    progress.update(.init(completed: completed, pending: remaining.values.reduce(0) { $0 + $1.count },
                                          totalKnown: known && remaining.values.allSatisfy(\.isExact),
                                          pendingIsAtLeast: remaining.values.contains { !$0.isExact }, checking: !known && !accounts.isEmpty && !paused,
                                          paused: paused))
                } catch {
                    guard !Task.isCancelled, self.progressReadToken == token else { return }
                    progress.update(.init(completed: completed, unavailable: true))
                }
            } while self.progressReadAgain && !Task.isCancelled
        }
    }

    private static func syncProgressPaused(_ health: MailSyncHealth) -> Bool {
        switch health {
        case .offline, .limited, .bytesSpent, .apiDisabled, .notAllowedByAdmin, .wrongAccount: true
        case .live, .firstSync, .catchingUp, .checking: false
        }
    }
}

#endif


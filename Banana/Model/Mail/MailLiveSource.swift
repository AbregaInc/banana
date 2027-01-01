#if !BANANA_PUBLIC
import Foundation
import Combine
import CryptoKit
import GRDB
#if os(iOS)
import UIKit
#endif

enum MailOnDemandLoadResult: Equatable, Sendable {
    case loaded
    case notFound
    case failed
}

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
    var reportPushPull: (String) -> Void = { _ in }
    var reportSlowBlockState: (String) -> Void = { _ in }
    var slowBlockState: Duration = .milliseconds(250)
    private(set) var lastPushPull: PushPull?
    #if DEBUG || MAIL_ENGINE_HARNESS
    var listRefreshScheduled: ((MailScope) -> Void)?
    #endif
    private lazy var writer = MailWriter(stores: stores, sink: Sink { [weak self] change in
        Task { @MainActor in self?.committed(change) }
    })
    private lazy var loader = GmailPageLoader(api: api, writer: writer) { [access] account in
        try await access.mailAccessToken(accountID: account).value
    }
    private lazy var conversationLoader = GmailConversationLoader(stores: stores, writer: writer, api: api) { [access] account in
        try await access.mailAccessToken(accountID: account).value
    }
    private lazy var gmailSearch = MailGmailSearch(
        stores: stores,
        ranked: MailRankedIndex(stores, writer: writer, pace: { [paceGauge] in paceGauge.pace() },
                                pause: { [paceGauge] in paceGauge.pause(afterWorking: $0) }),
        dependencies: .init(
        api: api, token: { [access] account in try await access.mailAccessToken(accountID: account).value },
        store: { [writer, clock] fetched, account in
            let nowMS = Int64(clock.now.timeIntervalSince1970 * 1_000)
            _ = try await writer.transact { db in
                var importBatch = MailMessageImporter.Batch()
                for message in fetched {
                    try importBatch.stage(message, account: account, myAddresses: [account], nowMS: nowMS, in: db)
                }
                return try importBatch.rebuild(myAddresses: [account], in: db)
            }
        },
        accounts: { [weak self] in
            guard let self, self.active else { return [] }
            return self.accounts.filter { $0.state == .connected }.map(\.id)
        },
        changed: { [weak self] in self?.refreshSearches() }))
    private lazy var searchIndexer = MailSearchIndexer(
        stores: stores,
        pace: { [paceGauge] in paceGauge.pace() },
        pause: { [paceGauge] in paceGauge.pause(afterWorking: $0) }
    ) { [writer] messages in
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
    private var fillRefillTasks: [String: Task<Void, Never>] = [:]
    let paceGauge = MailPaceGauge()
    private lazy var cloudPull: MailCloudPull? = cloudFeed.map { [paceGauge] in
        MailCloudPull(stores: stores, loader: conversationLoader, source: $0,
                      pace: { paceGauge.pace() },
                      pause: { paceGauge.pause(afterWorking: $0) })
    }
    private lazy var reprepare: MailReprepare = {
        #if os(iOS)
        let windowMS: Int64? = 30 * 86_400_000
        #else
        let windowMS: Int64? = nil
        #endif
        return MailReprepare(stores: stores, loader: conversationLoader,
                             pace: { [paceGauge] in paceGauge.pace() },
                             pause: { [paceGauge] in paceGauge.pause(afterWorking: $0) },
                             windowMS: windowMS,
                             now: { [clock] in Int64(clock.now.timeIntervalSince1970 * 1_000) })
    }()
    private var reprepareTask: Task<Void, Never>?
    private var reprepareToken = UUID()
    private var receivedDateRepairTask: Task<Void, Never>?
    private var receivedDateRepaired = false
    private var cloudToken = UUID()
    func preparationCounts() async -> (onRequest: Int, ahead: Int) {
        (await conversationLoader.preparedOnRequest, await conversationLoader.preparedAhead)
    }
    private var cloudTask: Task<Void, Never>?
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
    private var inboxCount: MailPlaceCount?
    private var inboxCountTask: Task<Void, Never>?
    private var inboxCountAgain = false
    private var inboxCountReadAt = Date.distantPast
    private var labelCatalog = MailLabelCatalog.Reading()
    private var labelTasks: [String: Task<Void, Never>] = [:]
    private var sendAsIdentities: [String: [MailIdentity]] = [:]
    private var labelReadTask: Task<Void, Never>?
    private var pages: [String: GmailPageCursor] = [:]
    private var pageTasks: [String: Task<Void, Never>] = [:]
    private var completed = Set<String>()
    private var failures = Set<String>()
    private var pagingFailures = Set<String>()
    let overnightReviewChanges = PassthroughSubject<Set<MailConversationID>?, Never>()
    private var overnightSaves: [UUID: (account: String, permit: MailOvernightSavePermit)] = [:]
    private var firstPages: [MailScope: MailListSnapshot] = [:]
    private var firstPageOrder: [MailScope] = []
    private var active = false
    private var delivering = false
    private var deliveryRuns: Bool { active || delivering }
    private var mailboxSync: GmailMailboxSync?
    private var syncTasks: [String: Task<Void, Never>] = [:]
    private var syncSleeping = Set<String>()
    private var syncRecheck = Set<String>()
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
    private var checkingForNewMail = Set<String>()
    private var archiveSync = Set<String>()
    private var cloudArchiveFill: String?
    private var syncEnumerationComplete: [String: Bool] = [:]
    private var syncUsesCloud: [String: Bool] = [:]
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
    private var draftSession = UUID()
    private var unconfirmedDraftChanges: Set<MailReceipt> = []
    private var deletedDrafts: Set<MailDraftID> = []
    var draftContext: String? { draftDriver?.scope }
    private var draftWork: Task<Void, Never>?
    private var localDraftCommit: Task<Void, Never>?
    private var draftPreparation = UUID()
    private var draftWake: Task<Void, Never>?
    private var draftDeliveryTask: Task<Void, Never>?
    private var draftDeliveryDirty = false
    private static let draftViewKey = try? MailIndexReader.viewKey(.unified(.draft))
    private var draftReadTask: Task<Void, Never>?
    private var draftReadAgain = false
    private var draftCache: [MailDraftID: MailDraft] = [:]
    private var draftStates: [MailDraftID: MailDraftRecord.State] = [:]
    private var draftSentMessages: [MailDraftID: MailMessageID] = [:]
    private var draftRemoteMessages: [MailDraftID: MailMessageID] = [:]
    private var draftUndo: [UInt64: (id: MailDraftID, discardID: UUID)] = [:]
    private var sendDoneUndo: [UInt64: (draft: MailDraftID, done: MailReceipt)] = [:]
    private var sendArchivedDrafts = Set<MailDraftID>()
    private var draftSaveFailures = Set<MailDraftID>()
    private var draftGenerations: [MailDraftID: Int] = [:]
    private var draftCacheOrder: [MailDraftID] = []
    private var durablePendingDraftSends = false
    private let deliveryAllowed: @MainActor @Sendable (String) -> Bool

    let cloudFeed: (any MailCloudFeedSource)?
    private let senderPolicyAPI: (any MailSenderPolicyAPI)?
    private var senderPolicyDriver: MailSenderPolicyDriver?
    private final class WeakSenderStatus {
        weak var value: MailSenderPolicyStatus?
        var checkedAt = Date.distantPast
        init(_ value: MailSenderPolicyStatus) { self.value = value }
    }
    private var senderStatuses: [String: WeakSenderStatus] = [:]

    private final class PowerObservers: @unchecked Sendable {
        private var tokens: [NSObjectProtocol] = []
        func add(_ token: NSObjectProtocol) { tokens.append(token) }
        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }
    private let powerObservers = PowerObservers()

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
        paceGauge.startMonitoringPower()
        var names: [Notification.Name] = [
            ProcessInfo.thermalStateDidChangeNotification,
            Notification.Name.NSProcessInfoPowerStateDidChange,
        ]
        #if os(iOS)
        names.append(UIDevice.batteryStateDidChangeNotification)
        #endif
        for name in names {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.resumeWorkForPower() }
            }
            powerObservers.add(token)
        }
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
                lastSyncAt: lastSync[account], identities: sendAsIdentities[account] ?? GmailSendAsList().identities(account: account), keptAfterRemoval: keptCounts[account] ?? 0,
                checkingForNewMail: checkingForNewMail.contains(account),
                downloadingOlderMail: archiveSync.contains(account) || cloudArchiveFill == account)
        }
    }
    func activate() {
        guard !active else { return }; active = true
        for account in Array(syncRetryAt.keys) {
            if case .limited = syncHealth[account] { continue }
            syncRetryAt[account] = nil
        }
        publishAccounts(); checkNow()
        wants(conversationSubscriptions.values.map(\.id))
        Task(priority: .userInitiated) { [weak self] in
            _ = await self?.drainPrefetchedNotifications()
        }
        startDownloads()
        kickCloud()
        kickReprepare(restart: false)
        kickReceivedDateRepairIfNeeded()
        searchIndexer.kick()
        if !readAccounts.isEmpty { gmailSearch.warm() }
        kickDelivery()
    }

    private func kickReceivedDateRepairIfNeeded() {
        guard !receivedDateRepaired, receivedDateRepairTask == nil else { return }
        let stores = self.stores, writer = self.writer, nowMS = Int64(clock.now.timeIntervalSince1970 * 1_000)
        receivedDateRepairTask = Task(priority: .utility) { [weak self] in
            let completed = (try? await MailReceivedDateRepair.runIfNeeded(stores: stores, writer: writer, nowMS: nowMS)) != nil
            await MainActor.run {
                guard let self else { return }
                self.receivedDateRepairTask = nil
                if completed { self.receivedDateRepaired = true }
            }
        }
    }

    private func resumeWorkForPower() {
        guard active, paceGauge.pace() != .stopped else { return }
        kickCloud()
        kickReprepare(restart: false)
        searchIndexer.kick()
        if !readAccounts.isEmpty { gmailSearch.warm() }
    }

    private func kickReprepare(restart: Bool = false) {
        guard reprepareTask == nil, active || pushCatchUp > 0 else { return }
        let pass = reprepare, token = UUID()
        reprepareToken = token
        reprepareTask = Task(priority: .utility) { [weak self] in
            if restart { await pass.restart() } else { try? await pass.resumeOrRecheck() }
            while !Task.isCancelled {
                guard let step = try? await pass.step(), step.more else { break }
            }
            if self?.reprepareToken == token { self?.reprepareTask = nil }
        }
    }

    private func prepareOpened(_ id: MailConversationID) {
        let pass = reprepare
        Task(priority: .userInitiated) { [weak self] in
            let stale = (try? await pass.stale(in: id)) ?? []
            guard let self else { return }
            for message in stale { self.enqueue(.body(message), priority: true) }
        }
    }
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
            if !worksUnseen {
                cloudTask?.cancel(); cloudTask = nil
                cloudWake?.cancel(); cloudWake = nil
            }
            if pushCatchUp == 0 { reprepareTask?.cancel(); reprepareTask = nil }
            for task in followUpTasks.values { task.cancel() }
            followUpTasks.removeAll()
            draftReadAgain = false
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

    func voiceProfile(for conversation: MailConversationID, recipients: [String]) async throws -> MailVoiceProfile? {
        try checkComposerEvidenceAccess(for: conversation)
        let ownerDomains = Set(accounts.flatMap { account in
            ([account.id] + account.identities.map(\.address)).compactMap { address -> String? in
                guard let at = address.lastIndex(of: "@") else { return nil }
                let host = address[address.index(after: at)...].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return host.isEmpty ? nil : host
            }
        })
        let profile = try await MailVoiceReader(stores: stores).profile(
            account: conversation.account.lowercased(),
            recipients: recipients,
            ownerDomains: ownerDomains,
            nowMillis: Int64(Date().timeIntervalSince1970 * 1000)
        )
        try checkComposerEvidenceAccess(for: conversation)
        return profile
    }

    private static let extractableAttachmentMimes: Set<String> = [
        "application/pdf",
        "text/plain",
        "text/csv",
        "text/markdown",
        "text/tab-separated-values",
        "text/calendar",
        "application/ics",
        "application/json",
        "text/xml",
        "application/xml",
        "image/png",
        "image/jpeg",
        "image/heic",
        "image/webp",
        "image/tiff",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation",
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
        var queryMatch: String?
        if let q = request.query {
            guard let match = AssistantMailQuery.ftsMatch(for: q) else { return ([], false, nil) }
            queryMatch = match.contains(" OR ") ? "(" + match + ")" : match
        }
        var senderMatch: String?
        if let s = request.sender {
            let senderFilter = LiveFilter(scope: "mail", terms: [.init(field: "person", op: "contains", value: s)])
            let senderQuery = MailLocalSearchQuery(text: senderFilter.searchExpression, account: nil, limit: request.limit, allowedAccounts: accounts)
            guard let match = senderQuery.senderMatch else { return ([], false, nil) }
            senderMatch = match
        }
        let headerParts = [queryMatch, senderMatch].compactMap { $0 }
        let headerMatch = headerParts.isEmpty ? nil : headerParts.joined(separator: " AND ")
        let dateInterval: DateInterval?
        if let p = request.period {
            let periodFilter = LiveFilter(scope: "mail", terms: [.init(field: "date", op: "in", value: p)])
            dateInterval = periodFilter.interval(now: clock.now, calendar: .current)
        } else {
            dateInterval = nil
        }
        let targetViewKey = try MailIndexReader.viewKey(Self.viewKey(for: request.mailbox ?? .all))
        var bodyThreads: [Int64] = []
        if let queryMatch {
            bodyThreads = try await stores.searchReader.read { db in
                try MailLocalSearch.threads(matching: queryMatch, senderMatch: senderMatch, viewKey: targetViewKey,
                                            accounts: accounts, interval: dateInterval, in: db)
            }
        }
        return try await stores.index.read { db in
            guard let viewPK = try Int64.fetchOne(db, sql: "SELECT view_pk FROM view WHERE key=?", arguments: [targetViewKey]) else {
                return ([], false, nil)
            }
            let statement = Self.assistantListStatement(request, viewPK: viewPK, accounts: accounts, headerMatch: headerMatch,
                                                        bodyThreads: bodyThreads, dateInterval: dateInterval)
            let fetched = try Row.fetchAll(db, sql: statement.sql, arguments: statement.arguments).map(MailIndexReader.decode)
            let hasMore = fetched.count > request.limit
            var slice = Array(fetched.prefix(request.limit))
            if !hasMore && request.before == nil, request.query != nil {
                slice = Self.rankRowsBySubject(slice, query: request.query)
            }
            let nextCursor = hasMore ? slice.last.map { AssistantMailQuery.encodeKeysetCursor(sortKey: $0.sortKey, tie: $0.tie) } : nil
            return (slice, hasMore, nextCursor)
        }
    }

    nonisolated static func assistantListStatement(
        _ request: AssistantMailQuery.ListRequest, viewPK: Int64, accounts: Set<String>,
        headerMatch: String?, bodyThreads: [Int64], dateInterval: DateInterval?
    ) -> (sql: String, arguments: StatementArguments) {
        var predicates = ["v.view_pk = ?", "v.sort_key > 0"]
        var arguments: [(any DatabaseValueConvertible)?] = [viewPK]
        MailIndexReader.constrainAccounts(accounts, predicates: &predicates, arguments: &arguments)
        if let headerMatch {
            let header = """
                t.thread_pk IN (
                    SELECT DISTINCT m_fts.thread_pk
                    FROM mail_header_search
                    JOIN message m_fts ON m_fts.msg_pk = mail_header_search.rowid
                    WHERE mail_header_search MATCH ? AND m_fts.vis = 0
                )
                """
            arguments.append(headerMatch)
            if bodyThreads.isEmpty {
                predicates.append(header)
            } else {
                predicates.append("(" + header + " OR t.thread_pk IN (" + sqlSlots(bodyThreads.count) + "))")
                arguments += bodyThreads.map { $0 as (any DatabaseValueConvertible)? }
            }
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
        return ("""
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
            """, StatementArguments(arguments))
    }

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
        if let query, !query.isEmpty,
           let expr = AssistantMailQuery.gmailQueryExpression(for: query, sanitizeWord: MailGmailQuery.word) {
            parts.append(expr.contains(" OR ") ? "(" + expr + ")" : expr)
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
                        let nowMS = Int64(self.clock.now.timeIntervalSince1970 * 1_000)
                        _ = try await writer.transact { db in
                            var importBatch = MailMessageImporter.Batch()
                            for message in fetched {
                                try importBatch.stage(message, account: account, myAddresses: [account], nowMS: nowMS, in: db)
                            }
                            return try importBatch.rebuild(myAddresses: [account], in: db)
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

    func briefingUnreadThreads(limit: Int = 10) async -> [(account: String, thread: String, sender: String, subject: String, snippet: String, receivedAt: Date)] {
        let accounts = readAccounts
        guard !accounts.isEmpty else { return [] }
        let req = AssistantMailQuery.ListRequest(
            mailbox: .inbox,
            query: nil,
            sender: nil,
            period: nil,
            unread: true,
            hasAttachment: nil,
            label: nil,
            limit: max(1, min(limit, 15)),
            before: nil
        )
        guard let result = try? await matchingThreads(req, accounts: accounts) else { return [] }
        return result.rows.map { row in
            (
                account: row.account,
                thread: row.thread,
                sender: Self.displayPerson(for: row, mailbox: .inbox),
                subject: String(row.subject.prefix(160)),
                snippet: String(row.snippet.prefix(200)),
                receivedAt: Date(timeIntervalSince1970: Double(row.lastDate) / 1_000)
            )
        }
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
        let resolved = MailComposerEvidenceReader.effectiveAttachmentMime(filename: filename, mime: mimeType)
        guard extractableAttachmentMimes.contains(resolved) else { return false }
        let kind = MailAttachmentKind.of(name: filename, mimeType: resolved)
        return !kind.isProgram && kind.nameSays == nil
    }

    private struct ThreadAttachmentRecord: Sendable {
        let messageID: String
        let partID: String
        let filename: String
        let declaredMime: String
        let sniffedMime: String
        let state: Int64
        let path: String
        let bytes: Int64?
        let declaredSize: Int64?

        var effectiveMime: String {
            let raw = sniffedMime.isEmpty ? declaredMime : sniffedMime
            return MailComposerEvidenceReader.effectiveAttachmentMime(filename: filename, mime: raw)
        }
    }

    private func loadThreadAttachments(account: String, messageIDs: [String]) async throws -> [ThreadAttachmentRecord] {
        guard !messageIDs.isEmpty else { return [] }
        let slots = Self.sqlSlots(messageIDs.count)
        let args = StatementArguments([account] + messageIDs)
        return try await stores.blobs.read { db in
            let blobRows = try Row.fetchAll(db, sql: """
                SELECT gmail_id, part_id, filename, declared_mime, sniffed_mime, state, path, bytes, size
                FROM attachment
                WHERE account=? AND gmail_id IN (\(slots)) AND inline=0
                ORDER BY gmail_id, part_id
                """, arguments: args)
            var blobByKey: [String: Row] = [:]
            var orderedBlobKeys: [String] = []
            for row in blobRows {
                let messageID: String = row["gmail_id"]
                let partID: String = row["part_id"]
                let key = "\(messageID)\u{0}\(partID)"
                blobByKey[key] = row
                orderedBlobKeys.append(key)
            }

            let structureRows = try Row.fetchAll(db, sql: """
                SELECT gmail_id, structure
                FROM content
                WHERE account=? AND gmail_id IN (\(slots)) AND structure IS NOT NULL
                """, arguments: args)
            var structuresByMessage: [String: MIMEStructure] = [:]
            for row in structureRows {
                guard let messageID: String = row["gmail_id"],
                      let blob: Data = row["structure"],
                      let decoded = try? MailBlobCodec.decode(blob),
                      let structure = try? JSONDecoder().decode(MIMEStructure.self, from: decoded) else { continue }
                structuresByMessage[messageID] = structure
            }

            var records: [ThreadAttachmentRecord] = []
            var seenKeys = Set<String>()
            for messageID in messageIDs {
                guard let structure = structuresByMessage[messageID] else { continue }
                for attachment in structure.documents where !attachment.isInline {
                    let key = "\(messageID)\u{0}\(attachment.partID)"
                    seenKeys.insert(key)
                    let cached = blobByKey[key]
                    let cachedName = (cached?["filename"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let structName = attachment.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let filename = (cachedName?.isEmpty == false ? cachedName : nil) ?? (structName.isEmpty ? "attachment" : structName)
                    let sniffed = (cached?["sniffed_mime"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let declaredCached = (cached?["declared_mime"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let declared = declaredCached.isEmpty ? attachment.mimeType.trimmingCharacters(in: .whitespacesAndNewlines) : declaredCached
                    let state = cached?["state"] as Int64? ?? 0
                    let path = cached?["path"] as String? ?? ""
                    let bytes = cached?["bytes"] as Int64?
                    let declaredSize = (cached?["size"] as Int64?) ?? attachment.size.map { Int64($0) }
                    records.append(ThreadAttachmentRecord(
                        messageID: messageID,
                        partID: attachment.partID,
                        filename: filename,
                        declaredMime: declared,
                        sniffedMime: sniffed,
                        state: state,
                        path: path,
                        bytes: bytes,
                        declaredSize: declaredSize
                    ))
                }
            }

            for key in orderedBlobKeys where !seenKeys.contains(key) {
                guard let row = blobByKey[key] else { continue }
                let messageID: String = row["gmail_id"]
                let partID: String = row["part_id"]
                let filename = ((row["filename"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "attachment"
                let sniffed = (row["sniffed_mime"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let declared = (row["declared_mime"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                records.append(ThreadAttachmentRecord(
                    messageID: messageID,
                    partID: partID,
                    filename: filename,
                    declaredMime: declared,
                    sniffedMime: sniffed,
                    state: row["state"] as Int64? ?? 0,
                    path: row["path"] as String? ?? "",
                    bytes: row["bytes"] as Int64?,
                    declaredSize: row["size"] as Int64?
                ))
            }
            return records
        }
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
                let records = try await loadThreadAttachments(account: match.account, messageIDs: allMessageIDs)
                for record in records.prefix(20) {
                    let filename = record.filename.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !filename.isEmpty else { continue }
                    let mime = record.effectiveMime
                    let cached = record.state == 1 && !record.path.isEmpty
                    let sizeBytes = (record.bytes ?? record.declaredSize).map { Int($0) }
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
            var selectionKey: String? = nil
            var sizeBytes: Int? = nil
        }
        let matches: [String]
        let choices: [AssistantThreadEvidence.Choice]
        let attachments: [ExtractedFile]
    }

    struct StagedMailAttachment: Encodable, Sendable, Equatable {
        let stagedName: String
        let originalFilename: String
        let mimeType: String
        let bytes: Int
        let subject: String
        let sender: String
        let sent: String
        let selectionKey: String
    }

    private func findMessagesMatchingFilename(_ filename: String, accounts: Set<String>) async throws -> [(account: String, gmailID: String)] {
        let needle = filename.lowercased()
        let escaped = needle
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        let sortedAccounts = accounts.sorted()
        let accountSlots = Self.sqlSlots(sortedAccounts.count)
        var hits: [(account: String, gmailID: String)] = try await stores.blobs.read { db in
            try Row.fetchAll(db, sql: """
                SELECT DISTINCT account, gmail_id
                FROM attachment
                WHERE account IN (\(accountSlots)) AND inline = 0
                  AND filename IS NOT NULL AND lower(filename) LIKE ? ESCAPE '\\'
                LIMIT 60
                """, arguments: StatementArguments(sortedAccounts + ["%\(escaped)%"])).map {
                    (account: $0["account"] as String, gmailID: $0["gmail_id"] as String)
                }
        }
        var seen = Set(hits.map { "\($0.account)\u{0}\($0.gmailID)" })
        if hits.count < 60 {
            let hasAttachmentBit = MailMessageFlags.hasAttachment.rawValue
            let candidateMessages: [(account: String, gmailID: String)] = try await stores.index.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT a.email, m.gmail_id
                    FROM message m
                    JOIN account a ON a.account_pk = m.account_pk
                    WHERE lower(a.email) IN (\(accountSlots)) AND m.vis = 0
                      AND (m.flags & ?) != 0
                    ORDER BY m.internal_date DESC
                    LIMIT 200
                    """, arguments: StatementArguments(sortedAccounts + [hasAttachmentBit])).map {
                        (account: ($0["email"] as String).lowercased(), gmailID: $0["gmail_id"] as String)
                    }
            }
            if !candidateMessages.isEmpty {
                let ids = Array(Set(candidateMessages.map(\.gmailID)))
                let idSlots = Self.sqlSlots(ids.count)
                let candidateSet = Set(candidateMessages.map { "\($0.account)\u{0}\($0.gmailID)" })
                let existingSeen = seen
                let structureMatches: [(account: String, gmailID: String)] = try await stores.blobs.read { db in
                    let rows = try Row.fetchAll(db, sql: """
                        SELECT account, gmail_id, structure
                        FROM content
                        WHERE account IN (\(accountSlots)) AND gmail_id IN (\(idSlots)) AND structure IS NOT NULL
                        """, arguments: StatementArguments(sortedAccounts + ids))
                    var matched: [(account: String, gmailID: String)] = []
                    for row in rows {
                        let account = (row["account"] as String).lowercased()
                        let gmailID = row["gmail_id"] as String
                        let key = "\(account)\u{0}\(gmailID)"
                        guard candidateSet.contains(key), !existingSeen.contains(key),
                              let blob: Data = row["structure"],
                              let decoded = try? MailBlobCodec.decode(blob),
                              let structure = try? JSONDecoder().decode(MIMEStructure.self, from: decoded) else { continue }
                        if structure.documents.contains(where: { !$0.isInline && $0.name.lowercased().contains(needle) }) {
                            matched.append((account: account, gmailID: gmailID))
                            if matched.count >= 60 { break }
                        }
                    }
                    return matched
                }
                for item in structureMatches {
                    let key = "\(item.account)\u{0}\(item.gmailID)"
                    if seen.insert(key).inserted {
                        hits.append(item)
                    }
                }
            }
        }
        return Array(hits.prefix(60))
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
            let blobHits = try await findMessagesMatchingFilename(filename, accounts: accounts)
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
                        args.append(hit.account)
                        args.append(hit.gmailID)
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
        guard resolvedMatches.count == 1, let resolved = resolvedMatches.first else {
            return .init(matches: titles, choices: choices, attachments: [])
        }
        let match = resolved.row
        let threadSelectionKey = resolved.key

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
        var records = try await loadThreadAttachments(account: match.account, messageIDs: msgIDs)
        if records.isEmpty, request.download, access.mailGrant(accountID: match.account.lowercased()) == .granted {
            let msgSlots = Self.sqlSlots(msgIDs.count)
            let structuredIDs: Set<String> = try await stores.blobs.read { db in
                Set(try String.fetchAll(db, sql: """
                    SELECT gmail_id FROM content
                    WHERE account=? AND gmail_id IN (\(msgSlots)) AND structure IS NOT NULL
                    """, arguments: StatementArguments([match.account] + msgIDs)))
            }
            for messageID in msgIDs.prefix(4) where !structuredIDs.contains(messageID) {
                let mailMsgID = MailMessageID(account: match.account, message: messageID)
                let loader = self.conversationLoader
                _ = try? await Self.withTimeout(seconds: 6) {
                    try await loader.body(mailMsgID)
                    return true
                }
            }
            records = try await loadThreadAttachments(account: match.account, messageIDs: msgIDs)
        }

        var extractedFiles: [AssistantAttachmentEvidence.ExtractedFile] = []
        let subject = String(match.subject.prefix(160))
        let downloadLimitMB = max(1, request.maxDownloadBytes / 1_048_576)
        for record in records {
            guard extractedFiles.count < request.maxFiles else { break }
            let messageID = record.messageID
            let partID = record.partID
            guard let msgHeader = headerByID[messageID] else { continue }
            let filename = record.filename
            if let needle = request.filename, !filename.localizedCaseInsensitiveContains(needle) { continue }
            var effectiveMime = record.effectiveMime
            var state = record.state
            var path = record.path
            var bytes = record.bytes
            let declaredSize = record.declaredSize
            let sent = Date(timeIntervalSince1970: Double(msgHeader.date) / 1000).ISO8601Format()
            let sender = String(msgHeader.sender.prefix(100))
            var downloadedNow: Bool? = nil

            if state != 1 || path.isEmpty {
                if !request.download {
                    extractedFiles.append(.init(
                        filename: filename, mimeType: effectiveMime, status: "not_downloaded", text: nil,
                        coverage: "Not downloaded locally yet. Call read_mail_attachments with download: true to fetch it on demand.",
                        sender: sender, sent: sent, subject: subject, downloadedNow: nil,
                        selectionKey: threadSelectionKey, sizeBytes: (bytes ?? declaredSize).map { Int($0) }
                    ))
                    continue
                }
                guard access.mailGrant(accountID: match.account.lowercased()) == .granted else {
                    extractedFiles.append(.init(
                        filename: filename, mimeType: effectiveMime, status: "download_failed", text: nil,
                        coverage: "Email permission is required to download this attachment.",
                        sender: sender, sent: sent, subject: subject, downloadedNow: nil,
                        selectionKey: threadSelectionKey, sizeBytes: (bytes ?? declaredSize).map { Int($0) }
                    ))
                    continue
                }
                if let size = bytes ?? declaredSize, size > Int64(request.maxDownloadBytes) {
                    extractedFiles.append(.init(
                        filename: filename, mimeType: effectiveMime, status: "too_large", text: nil,
                        coverage: "Attachment exceeds the \(downloadLimitMB) MB on-demand download limit.",
                        sender: sender, sent: sent, subject: subject, downloadedNow: nil,
                        selectionKey: threadSelectionKey, sizeBytes: Int(size)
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
                    _ = try await attachmentFetcher.file(for: MailAttachmentID(message: mailMsgID, part: partID), deadline: 20)
                    downloadedNow = true
                } catch MailAttachmentFetcher.Failure.tooLarge {
                    extractedFiles.append(.init(
                        filename: filename, mimeType: effectiveMime, status: "too_large", text: nil,
                        coverage: "Attachment exceeds the on-demand download size limit.",
                        sender: sender, sent: sent, subject: subject, downloadedNow: nil,
                        selectionKey: threadSelectionKey, sizeBytes: (bytes ?? declaredSize).map { Int($0) }
                    ))
                    continue
                } catch {
                    extractedFiles.append(.init(
                        filename: filename, mimeType: effectiveMime, status: "download_failed", text: nil,
                        coverage: "Couldn’t download this attachment right now; try again when online or open the email in Email.",
                        sender: sender, sent: sent, subject: subject, downloadedNow: nil,
                        selectionKey: threadSelectionKey, sizeBytes: (bytes ?? declaredSize).map { Int($0) }
                    ))
                    continue
                }
                if let refreshed = try await stores.blobs.read({ db in
                    try Row.fetchOne(db, sql: """
                        SELECT declared_mime, sniffed_mime, state, path, bytes
                        FROM attachment WHERE account=? AND gmail_id=? AND part_id=?
                        """, arguments: [match.account, messageID, partID])
                }) {
                    let sniffed = (refreshed["sniffed_mime"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let declared = (refreshed["declared_mime"] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    effectiveMime = MailComposerEvidenceReader.effectiveAttachmentMime(
                        filename: filename,
                        mime: sniffed.isEmpty ? (declared.isEmpty ? effectiveMime : declared) : sniffed
                    )
                    state = refreshed["state"] as Int64? ?? state
                    path = refreshed["path"] as String? ?? path
                    bytes = refreshed["bytes"] as Int64? ?? bytes
                }
            }
            if state != 1 || path.isEmpty {
                extractedFiles.append(.init(
                    filename: filename, mimeType: effectiveMime, status: "download_failed", text: nil,
                    coverage: "Attachment download did not complete; try opening the email in Email.",
                    sender: sender, sent: sent, subject: subject, downloadedNow: downloadedNow,
                    selectionKey: threadSelectionKey, sizeBytes: (bytes ?? declaredSize).map { Int($0) }
                ))
                continue
            }
            if let bytes, bytes <= 0 || bytes > Int64(request.maxExtractBytes) {
                let limitLabel = request.maxExtractBytes >= 1_048_576
                    ? "\(request.maxExtractBytes / 1_048_576) MB"
                    : "\(request.maxExtractBytes / 1024) KB"
                extractedFiles.append(.init(
                    filename: filename, mimeType: effectiveMime, status: "too_large", text: nil,
                    coverage: downloadedNow == true
                        ? "Attachment was downloaded but exceeds the \(limitLabel) text extraction limit."
                        : "Attachment exceeds the \(limitLabel) text extraction limit.",
                    sender: sender, sent: sent, subject: subject, downloadedNow: downloadedNow,
                    selectionKey: threadSelectionKey, sizeBytes: Int(bytes)
                ))
                continue
            }
            if bytes == nil {
                extractedFiles.append(.init(
                    filename: filename, mimeType: effectiveMime, status: "unreadable", text: nil,
                    coverage: "The cached attachment size is unknown and couldn’t be read.",
                    sender: sender, sent: sent, subject: subject, downloadedNow: downloadedNow,
                    selectionKey: threadSelectionKey, sizeBytes: nil
                ))
                continue
            }
            guard Self.extractableAttachmentMimes.contains(effectiveMime.lowercased()) else {
                extractedFiles.append(.init(
                    filename: filename, mimeType: effectiveMime, status: "unsupported", text: nil,
                    coverage: "This attachment type cannot be directly read as text; use run_sandbox if available to inspect it.",
                    sender: sender, sent: sent, subject: subject, downloadedNow: downloadedNow,
                    selectionKey: threadSelectionKey, sizeBytes: bytes.map { Int($0) }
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
                maxPages: request.maxPages,
                maxBytes: request.maxExtractBytes
            ) {
                extractedFiles.append(.init(
                    filename: filename, mimeType: effectiveMime, status: "extracted", text: text,
                    coverage: downloadedNow == true ? "downloaded and extracted attachment excerpt" : "cached attachment excerpt",
                    sender: sender, sent: sent, subject: subject, downloadedNow: downloadedNow,
                    selectionKey: threadSelectionKey, sizeBytes: bytes.map { Int($0) }
                ))
            } else {
                extractedFiles.append(.init(
                    filename: filename, mimeType: effectiveMime, status: "unreadable", text: nil,
                    coverage: "The cached attachment could not be read as text on this device.",
                    sender: sender, sent: sent, subject: subject, downloadedNow: downloadedNow,
                    selectionKey: threadSelectionKey, sizeBytes: bytes.map { Int($0) }
                ))
            }
        }
        try Task.checkCancellation()
        guard accounts == readAccounts else { throw MailAccessError.notGranted }
        return .init(matches: titles, choices: choices, attachments: extractedFiles)
    }

    func stageMailAttachments(
        selectionKey: String?,
        query: String?,
        sender: String?,
        filename: String?,
        into directory: URL,
        maxFiles: Int = 6
    ) async throws -> [StagedMailAttachment] {
        let accounts = readAccounts
        guard !accounts.isEmpty else { throw MailAccessError.notGranted }
        let matches: [(row: IndexRow, key: String)]
        if selectionKey != nil || query != nil || sender != nil {
            matches = try await resolveThreadCandidates(
                selectionKey: selectionKey,
                query: query,
                sender: sender,
                mailbox: nil,
                label: nil,
                hasAttachment: nil,
                limit: 4,
                accounts: accounts
            )
        } else if let filename {
            let hits = try await findMessagesMatchingFilename(filename, accounts: accounts)
            guard !hits.isEmpty else { return [] }
            let allViewKey = try MailIndexReader.viewKey(.allMail(account: nil))
            let rows = try await stores.index.read { db -> [IndexRow] in
                guard let viewPK = try Int64.fetchOne(db, sql: "SELECT view_pk FROM view WHERE key=?", arguments: [allViewKey]) else {
                    return []
                }
                let msgPreds = Array(repeating: "(a.email = ? AND m.gmail_id = ?)", count: hits.count).joined(separator: " OR ")
                var args: [(any DatabaseValueConvertible)?] = [viewPK]
                for hit in hits {
                    args.append(hit.account)
                    args.append(hit.gmailID)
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
                      AND (\(msgPreds))
                    ORDER BY v.sort_key DESC, v.tie DESC
                    LIMIT 4
                    """, arguments: StatementArguments(args)).map(MailIndexReader.decode)
            }
            matches = rows.map { (row: $0, key: Self.selectionKey(account: $0.account, thread: $0.thread)) }
        } else {
            return []
        }
        guard matches.count == 1, let resolved = matches.first else {
            throw AssistantFailure(message: matches.isEmpty
                ? "Couldn’t find a matching email thread to stage attachments from."
                : "Multiple email threads matched; specify selectionKey or a more specific subject.")
        }
        let match = resolved.row
        guard access.mailGrant(accountID: match.account.lowercased()) == .granted else {
            throw MailAccessError.notGranted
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
        let headerByID = Dictionary(uniqueKeysWithValues: messageRows.map { ($0.id, $0) })
        let msgIDs = messageRows.map(\.id)
        var records = try await loadThreadAttachments(account: match.account, messageIDs: msgIDs)
        if records.isEmpty {
            for messageID in msgIDs.prefix(4) {
                let mailMsgID = MailMessageID(account: match.account, message: messageID)
                let loader = self.conversationLoader
                _ = try? await Self.withTimeout(seconds: 6) {
                    try await loader.body(mailMsgID)
                    return true
                }
            }
            records = try await loadThreadAttachments(account: match.account, messageIDs: msgIDs)
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var usedNames = Set<String>()
        var staged: [StagedMailAttachment] = []
        let subject = String(match.subject.prefix(160))
        for record in records {
            guard staged.count < maxFiles else { break }
            if let needle = filename, !record.filename.localizedCaseInsensitiveContains(needle) { continue }
            guard let msgHeader = headerByID[record.messageID] else { continue }
            let kind = MailAttachmentKind.of(name: record.filename, mimeType: record.effectiveMime)
            guard !kind.isProgram else { continue }
            let mailMsgID = MailMessageID(account: match.account, message: record.messageID)
            let localURL: URL
            if record.state == 1, !record.path.isEmpty, MailInlinePictures.isSafe(record.path) {
                let candidate = stores.directories.attachments.appending(path: record.path)
                if FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
                    localURL = candidate
                } else {
                    localURL = try await attachmentFetcher.file(for: MailAttachmentID(message: mailMsgID, part: record.partID), deadline: 25)
                }
            } else {
                localURL = try await attachmentFetcher.file(for: MailAttachmentID(message: mailMsgID, part: record.partID), deadline: 25)
            }
            let baseSafe = MailFileName.safe(record.filename)
            let safeName = uniqueStagedFilename(baseSafe, used: &usedNames)
            let destination = directory.appending(path: safeName)
            if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: localURL, to: destination)
            let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path(percentEncoded: false))
            let byteCount = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            staged.append(StagedMailAttachment(
                stagedName: safeName,
                originalFilename: record.filename,
                mimeType: record.effectiveMime,
                bytes: byteCount,
                subject: subject,
                sender: String(msgHeader.sender.prefix(100)),
                sent: Date(timeIntervalSince1970: Double(msgHeader.date) / 1000).ISO8601Format(),
                selectionKey: resolved.key
            ))
        }
        guard accounts == readAccounts else { throw MailAccessError.notGranted }
        return staged
    }

    private func uniqueStagedFilename(_ candidate: String, used: inout Set<String>) -> String {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "attachment" : trimmed
        if used.insert(base.lowercased()).inserted { return base }
        let ns = base as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? base : ns.deletingPathExtension
        for index in 2...100 {
            let next = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            if used.insert(next.lowercased()).inserted { return next }
        }
        let fallback = "\(UUID().uuidString)\(ext.isEmpty ? "" : ".\(ext)")"
        used.insert(fallback.lowercased())
        return fallback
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
    func cachedConversation(_ id: MailConversationID) async -> MailConversation? {
        let through = actionThrough
        var value = try? await MailConversationReader(stores: stores).conversation(id)
        value?.appliedThrough = through
        return value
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
                let needsCounterUpgrade = value?.invite?.method == .counter && value?.invite?.proposedStart == nil
                let needsDetails = value?.invite?.method == .request && value?.invite?.detailsRead == false
                let minimum = (value?.invite == nil || needsCounterUpgrade || needsDetails) ? 1 : 2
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
            if let driver = draftDriver, let record = try await driver.forConversation(id), draftDriver === driver {
                let draft = record.presentedDraft
                if value == nil {
                    value = MailConversation(id: id, subject: draft.subject, labels: [], inInbox: false,
                        isStarred: false, isImportant: false, isMuted: false, snoozedUntil: nil, system: nil,
                        messages: [], invite: nil, unsubscribe: nil, draft: draft.id, newestIsMine: true, appliedThrough: through)
                } else { value?.draft = [.editing, .failed].contains(record.state) ? draft.id : nil }
                if ![.editing, .failed].contains(record.state) || record.wantsDelete { value?.draft = nil }
                if value?.draft == draft.id, !record.conflict, record.state == .editing {
                    var preview = draft
                    preview.draftContext = record.scope
                    value?.draftPreview = preview
                }
            }
            if active, value?.draft == nil, value?.messages.contains(where: { $0.isUnsentDraft }) == true {
                refreshDrafts()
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
        let made: ContinuousClock.Instant?
        if let existing = senderStatuses[key], let hit = existing.value {
            value = hit; entry = existing; made = nil
            guard Date().timeIntervalSince(entry.checkedAt) >= 15 else { return value }
        } else {
            if senderStatuses.count > 128 { senderStatuses = senderStatuses.filter { $0.value.value != nil } }
            value = MailSenderPolicyStatus(); entry = WeakSenderStatus(value); senderStatuses[key] = entry
            made = .now
        }
        entry.checkedAt = Date()
        Task { [weak self, weak value] in
            guard let self, let value else { return }
            var shown = false
            do {
                let cached = try await intentStore?.senderPolicy(account: account, sender: sender)
                value.update(cached)
                shown = true
                if let made { noteBlockStateReady(sender: sender, since: made) }
                if cached?.pending != true, let senderPolicyAPI {
                    let remote = try await senderPolicyAPI.read(account: account, sender: sender)
                    try await intentStore?.observeSenderPolicy(account: account.lowercased(), sender: sender.lowercased(),
                        remote: remote, expectedOperation: cached?.operation)
                    await refreshSenderStatus(account: account, sender: sender)
                }
            } catch {
                value.loading = false
                if !shown, let made { noteBlockStateReady(sender: sender, since: made) }
            }
        }
        return value
    }
    private func noteBlockStateReady(sender: String, since made: ContinuousClock.Instant) {
        let waited = ContinuousClock.now - made
        guard waited >= slowBlockState else { return }
        let target = sender.hasPrefix("@") ? "domain" : "address"
        reportSlowBlockState("\(target) block state ready after \(Int(waited / .milliseconds(1))) ms")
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
    func attachmentProgress(_ id: MailAttachmentID) -> MailProgress {
        if let existing = attachmentProgressByID[id] { return existing }
        let created = MailProgress()
        attachmentProgressByID[id] = created
        return created
    }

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
                for token in self.conversationSubscriptions.keys { self.refreshConversation(token) }
            }
        }
    }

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
        await readBody(id, onOpening: nil)
    }
    func body(_ id: MailMessageID, onOpening: @escaping MailBodyOpening) async -> MailBody {
        await readBody(id, onOpening: onOpening)
    }
    private func readBody(_ id: MailMessageID, onOpening: MailBodyOpening?) async -> MailBody {
        if let draft = outgoingDraft(for: id) { return MailOutgoingDraft.body(draft) }
        do { return try await MailBlobStore(stores: stores).forDisplay(account: id.account, messageID: id.message, at: Int64(Date().timeIntervalSince1970 * 1000), onOpening: onOpening)?.value.body ?? .notOnDevice }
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

    private func draftPageDriver(for scope: MailScope) -> MailDraftDriver? {
        (scope.place == .mailbox(.drafts) || scope.place == .mailbox(.outbox)) ? draftDriver : nil
    }

    private func enumerationPending(_ account: String) -> Bool {
        syncUsesCloud[account] == true ? syncEnumerationComplete[account] != true : !completed.contains(account)
    }

    private func refresh(_ id: UUID) {
        guard let subscription = subscriptions[id] else { return }
        #if DEBUG || MAIL_ENGINE_HARNESS
        listRefreshScheduled?(subscription.scope)
        #endif
        subscriptions[id]?.task?.cancel()
        let reader = MailIndexReader(stores: stores)
        subscriptions[id]?.task = Task { [weak self] in
            guard let self else { return }
            let scope = subscription.scope
            let allowedAccounts = self.readAccounts
            let through = self.actionThrough
            if let driver = self.draftPageDriver(for: scope) {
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
                            } else if states?.active.contains(rowID) == true {
                                let isAI = states?.aiActive.contains(rowID) == true
                                if snapshot.rows[index].reason == nil {
                                    snapshot.rows[index].reason = .draft(firstLine: "", isAI: isAI)
                                } else if isAI, case .draft(let firstLine, false)? = snapshot.rows[index].reason {
                                    snapshot.rows[index].reason = .draft(firstLine: firstLine, isAI: true)
                                }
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
                    let aiActive = draftStates?.aiActive ?? []
                    for index in mapped.indices where active.contains(mapped[index].id) {
                        let isAI = aiActive.contains(mapped[index].id)
                        if mapped[index].reason == nil {
                            mapped[index].reason = .draft(firstLine: "", isAI: isAI)
                        } else if isAI, case .draft(let firstLine, false)? = mapped[index].reason {
                            mapped[index].reason = .draft(firstLine: firstLine, isAI: true)
                        }
                    }
                }
                guard !Task.isCancelled, allowedAccounts == self.readAccounts else { return }
                let connected = self.accounts.filter { $0.state == .connected && (Self.account(for: scope) == nil || Self.account(for: scope) == $0.id) }
                let pending = connected.contains { self.pageTasks[$0.id] != nil }
                let more = connected.contains { self.enumerationPending($0.id) }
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
        if !change.conversations.isEmpty { overnightReviewChanges.send(change.conversations) }
        if change.labelsChanged { refreshLabelCatalog() }
        if active, !change.conversations.isEmpty { searchIndexer.kick() }
        guard !change.viewKeys.isEmpty || !change.conversations.isEmpty else { return }
        refreshInboxCount()
        if active, let draftKey = Self.draftViewKey, change.viewKeys.contains(draftKey) { refreshDrafts() }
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
            if active, (syncRetryAt[account.id] ?? .distantPast) <= clock.now {
                if syncSleeping.contains(account.id) {
                    stopSync(account: account.id)
                } else if syncTasks[account.id] != nil {
                    syncRecheck.insert(account.id)
                }
            }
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
                if let aliases = try? await self.api.sendAs(token: token), !Task.isCancelled {
                    let identities = GmailSendAsList(sendAs: aliases).identities(account: account)
                    if self.sendAsIdentities[account] != identities {
                        self.sendAsIdentities[account] = identities
                        self.publishAccounts()
                    }
                }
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
                let cloud = (try? await pull.isCloud(id.account)) ?? false
                let holds = cloud ? ((try? await pull.holds(id)) ?? false) : false
                guard let self else { return }
                guard cloud, holds else { self.enqueue(.thread(id), priority: true); return }
                let fallback = (try? await pull.open(id)) ?? []
                for item in fallback { self.enqueue(.body(item.id), priority: true) }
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
                guard let self else { return }
                let newest = (try? await self.stores.index.read { db in try Self.newestMissing(ids, in: db) }) ?? []
                guard !Task.isCancelled else { return }
                for id in newest.prefix(16) { self.enqueue(.body(id), priority: false) }
            }
        }
    }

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

    private var worksUnseen: Bool { active || pushCatchUp > 0 || paceGauge.pace() != .stopped }

    private func kickCloud() {
        guard let pull = cloudPull, cloudTask == nil, worksUnseen else { return }
        let token = UUID()
        cloudToken = token
        cloudTask = Task(priority: active ? .userInitiated : .utility) { [weak self] in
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
                let filling = step.tier == .fill ? step.stored.first?.account : nil
                if self.cloudArchiveFill != filling {
                    self.cloudArchiveFill = filling
                    self.publishAccountStatus()
                }
            }
            guard let self, self.cloudToken == token else { return }
            self.cloudTask = nil
            if self.cloudArchiveFill != nil {
                self.cloudArchiveFill = nil
                self.publishAccountStatus()
            }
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
    private func reportPullProblems(_ step: MailCloudPull.Step) {
        guard !step.problems.isEmpty else { return }
        let kinds = Dictionary(grouping: step.problems, by: { $0 }).map { "\($0.key)×\($0.value.count)" }.sorted()
        reportReadFailure("cloud pull " + kinds.joined(separator: ", "))
    }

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

            if let hint {
                _ = await self.drainPrefetchedNotifications()
                if await self.hasMessagePrepared(MailMessageID(account: account, message: hint)) {
                    await self.refreshOpenConversation(targetID)
                    if scheduleFollowUp { self.scheduleFollowUpAfterOnDemandLoad(targetID) }
                    return .loaded
                }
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
                } catch {
                }
            }
            guard !Task.isCancelled else { return }
            if self.conversationSubscriptions.values.contains(where: { $0.id == id }) {
                self.wants([id])
            }
            if self.active { self.kickCloud() }
        }
    }

    struct PushPull: Equatable, Sendable {
        enum Stop: String, Sendable { case finished, budget, cancelled, failed }
        var reached = false
        var feeds = 0
        var steps = 0
        var stored = 0
        var stop = Stop.finished
        var journal: String {
            "push pull \(reached ? "reached" : "not reached"): feeds \(feeds), steps \(steps), stored \(stored), stopped \(stop.rawValue)"
        }
    }

    private struct PrefetchedContentAnswer: Decodable {
        struct Item: Decodable {
            var id: String
            var message: GmailMessage?
            var attachmentText: [MailCloudText.Part]?
        }
        var messages: [Item]
    }

    @discardableResult
    func drainPrefetchedNotifications(dropBox: MailNotificationBridge.PrefetchDropBox? = nil) async -> Int {
        guard let box = dropBox ?? MailNotificationBridge.PrefetchDropBox.fromBundle() else { return 0 }
        let pending = box.pendingEntries()
        guard !pending.isEmpty else { return 0 }
        var ingestedCount = 0
        var touchedConversations = Set<MailConversationID>()
        for (url, entry) in pending {
            let account = entry.account.lowercased()
            guard let answer = try? JSONDecoder().decode(PrefetchedContentAnswer.self, from: entry.contentResponseData) else {
                box.remove(url)
                continue
            }
            var consumed = false
            for item in answer.messages {
                guard var wire = item.message else { continue }
                if wire.id == nil { wire.id = item.id }
                if wire.threadId == nil, let thread = entry.thread { wire.threadId = thread }
                do {
                    if try await conversationLoader.ingestCloudMessage(wire, text: item.attachmentText, account: account) {
                        ingestedCount += 1
                        consumed = true
                        if let thread = wire.threadId, !thread.isEmpty {
                            touchedConversations.insert(MailConversationID(account: account, thread: thread))
                        }
                    }
                } catch is CancellationError {
                    return ingestedCount
                } catch {
                }
            }
            if consumed || answer.messages.allSatisfy({ $0.message == nil }) {
                box.remove(url)
            }
        }
        if ingestedCount > 0 {
            refreshInboxCount()
            for id in touchedConversations {
                await refreshOpenConversation(id)
            }
        }
        return ingestedCount
    }

    func refreshNow() async -> Bool {
        await catchUpFromPush(budget: MailTuning.refreshCap)
    }

    func catchUpFromPush(budget: Duration = .seconds(15), includeContent: Bool = true,
                         includeArchiveFill: Bool = true,
                         account targetAccount: String? = nil,
                         thread targetThread: String? = nil,
                         message targetMessage: String? = nil) async -> Bool {
        guard budget > .zero, !Task.isCancelled, let sync = mailboxSync else { return false }
        let deadline = ContinuousClock.now + budget
        var pull = await withTaskGroup(of: PushPull?.self) { group in
            group.addTask { @MainActor in
                await self.pullFromPush(sync, until: deadline, includeContent: includeContent,
                                        includeArchiveFill: includeArchiveFill,
                                        targetAccount: targetAccount, targetThread: targetThread, targetMessage: targetMessage)
            }
            group.addTask {
                try? await Task.sleep(until: deadline, clock: .continuous)
                return nil
            }
            var pulled = await group.next() ?? nil
            group.cancelAll()
            for await rest in group { pulled = pulled ?? rest }
            return pulled ?? PushPull(stop: .budget)
        }
        if Task.isCancelled, pull.stop != .finished { pull.stop = .cancelled }
        lastPushPull = pull
        reportPushPull(pull.journal)
        return pull.reached
    }

    private enum PushFeedOutcome: Sendable {
        case progress(String, GmailMailboxSync.Progress)
        case busy(String)
        case failed(String, Error)
    }

    private nonisolated static func runPushFeedPass(sync: GmailMailboxSync, accountID: String, nowMS: Int64) async -> PushFeedOutcome {
        do {
            let progress = try await sync.pass(account: accountID, nowMS: nowMS)
            return .progress(accountID, progress)
        } catch GmailMailboxSync.Failure.busy, MailCloudFeedSync.Failure.busy {
            return .busy(accountID)
        } catch {
            return .failed(accountID, error)
        }
    }

    private func applyPushFeedOutcome(_ outcome: PushFeedOutcome, result: inout PushPull) -> Bool {
        switch outcome {
        case .progress(let accountID, let progress):
            lastPushAccount = accountID
            pushFeedFailures[accountID] = nil
            acceptSyncProgress(progress, account: accountID)
            let finished = clock.now
            lastSync[accountID] = finished
            if (syncRetryAt[accountID] ?? .distantPast) <= finished {
                syncRetryAt[accountID] = nil
                failures.remove(accountID)
                syncHealth[accountID] = progress.hasMore ? .catchingUp : .live
            }
            result.reached = true
            result.feeds += 1
            return true
        case .busy(let accountID):
            lastPushAccount = accountID
            result.reached = true
            return true
        case .failed(let accountID, let error):
            guard !Task.isCancelled else {
                result.stop = .budget
                return false
            }
            lastPushAccount = accountID
            let attempts = min((pushFeedFailures[accountID] ?? 0) + 1, 7)
            pushFeedFailures[accountID] = attempts
            recordReadFailure(error, account: accountID, minimumDelay: min(300, 5 * pow(2, Double(attempts - 1))))
            return true
        }
    }

    private func pullFromPush(_ sync: GmailMailboxSync, until deadline: ContinuousClock.Instant,
                              includeContent: Bool,
                              includeArchiveFill: Bool = true,
                              targetAccount: String? = nil,
                              targetThread: String? = nil,
                              targetMessage: String? = nil) async -> PushPull {
        let normalizedTarget = targetAccount?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let fillArchive = includeContent && includeArchiveFill && (normalizedTarget?.isEmpty ?? true)
        let work = PowerTrace.begin("mailPushPull")
        defer { PowerTrace.end(work) }
        pushCatchUp += 1
        paceGauge.enterWindow()
        defer {
            pushCatchUp -= 1
            paceGauge.leaveWindow()
            publishAccounts()
            if active && !Task.isCancelled { kickCloud() }
        }
        var result = PushPull()
        if await drainPrefetchedNotifications() > 0 {
            result.reached = true
        }
        if includeContent, let account = normalizedTarget, !account.isEmpty,
           let thread = targetThread, !thread.isEmpty {
            let loaded = await loadConversationOnDemand(
                MailConversationID(account: account, thread: thread),
                hintMessageID: targetMessage,
                scheduleFollowUp: false
            )
            if loaded == .loaded { result.reached = true }
        }
        let connected = accounts.filter { $0.state == .connected }
        let split = lastPushAccount.flatMap { last in connected.firstIndex { $0.id == last } }.map { $0 + 1 } ?? 0
        let rotated = connected[split...] + connected[..<split]
        let ordered: [MailAccount]
        if let normalizedTarget, !normalizedTarget.isEmpty {
            ordered = rotated.filter { $0.id.lowercased() == normalizedTarget }
                + rotated.filter { $0.id.lowercased() != normalizedTarget }
        } else {
            ordered = Array(rotated)
        }
        let eligible = ordered.filter { (syncRetryAt[$0.id] ?? .distantPast) <= clock.now }
        if let first = eligible.first {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { result.stop = .budget; return result }
            lastPushAccount = first.id
            let firstNowMS = Int64(clock.now.timeIntervalSince1970 * 1000)
            let firstOutcome = await Self.runPushFeedPass(sync: sync, accountID: first.id, nowMS: firstNowMS)
            if !applyPushFeedOutcome(firstOutcome, result: &result) {
                return result
            }
            let remaining = Array(eligible.dropFirst())
            if !remaining.isEmpty {
                guard !Task.isCancelled, ContinuousClock.now < deadline else { result.stop = .budget; return result }
                let restNowMS = Int64(clock.now.timeIntervalSince1970 * 1000)
                let outcomes = await withTaskGroup(of: PushFeedOutcome.self) { group in
                    for account in remaining {
                        let accountID = account.id
                        group.addTask {
                            await Self.runPushFeedPass(sync: sync, accountID: accountID, nowMS: restNowMS)
                        }
                    }
                    var collected: [PushFeedOutcome] = []
                    for await outcome in group {
                        collected.append(outcome)
                    }
                    return collected
                }
                for outcome in outcomes {
                    if !applyPushFeedOutcome(outcome, result: &result) {
                        return result
                    }
                }
            }
        }
        guard includeContent, let pull = cloudPull else { return result }
        var longestStep = Duration.zero
        while true {
            let started = ContinuousClock.now
            guard !Task.isCancelled, started + longestStep < deadline else { result.stop = .budget; break }
            let step: MailCloudPull.Step
            do { step = try await pull.step(fill: fillArchive) }
            catch {
                if Task.isCancelled { result.stop = .budget }
                else { reportReadFailure("cloud pull " + Self.failureDetail(error)); result.stop = .failed }
                break
            }
            reportPullProblems(step)
            for item in step.fallback where item.urgent { enqueue(.body(item.id), priority: true) }
            if step.worked {
                result.steps += 1
                result.stored += step.stored.count
                longestStep = max(longestStep, started.duration(to: .now))
                continue
            }
            guard let at = await pull.nextRetry() else { break }
            let wait = Duration.milliseconds(max(0, at - Int64(Date().timeIntervalSince1970 * 1000)))
            guard ContinuousClock.now + wait < deadline else { result.stop = .budget; break }
            try? await Task.sleep(for: wait)
        }
        return result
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
                let work = PowerTrace.begin("mailDownload")
                defer { PowerTrace.end(work) }
                do {
                    switch item {
                    case .thread(let id):
                        let messages = try await loader.thread(id)
                        guard !Task.isCancelled, let self else { return }
                        if let pull = self.cloudPull, (try? await pull.isCloud(id.account)) == true {
                            let fallback = (try? await pull.open(id)) ?? []
                            for item in fallback { self.enqueue(.body(item.id), priority: true) }
                            self.kickCloud()
                        } else {
                            for message in messages.suffix(8) { self.enqueue(.body(message), priority: false) }
                        }
                    case .body(let id):
                        try await loader.body(id)
                    case .calendarCopies(let id):
                        try? await loader.verifyCalendarCopies(id)
                    }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    self.failures.insert(item.account)
                    if error as? GmailError == .unauthorized { self.access.dropMailAccessToken(accountID: item.account) }
                    if case GmailError.limited(_, let hint) = error {
                        self.recordReadFailure(error, account: item.account,
                                               minimumDelay: hint.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 30)
                    }
                }
                guard !Task.isCancelled, let self else { return }
                self.downloads[item] = nil
                for token in self.conversationSubscriptions.keys { self.refreshConversation(token) }
                self.publishAccounts(); self.startDownloads()
                if self.active, self.downloads.isEmpty, self.downloadQueue.isEmpty,
                   self.archiveSync.contains(item.account) {
                    self.refillSyncDownloads(item.account)
                }
            }
        }
    }
    private func refillSyncDownloads(_ account: String) {
        guard fillRefillTasks[account] == nil, active else { return }
        fillRefillTasks[account] = Task(priority: .utility) { [weak self] in
            defer { self?.fillRefillTasks[account] = nil }
            guard let self else { return }
            let more = (try? await self.queueSyncFill(account)) ?? false
            guard !Task.isCancelled else { return }
            if !more {
                self.archiveSync.remove(account)
                if !self.syncTasks.keys.contains(account) || self.syncHealth[account] == .catchingUp {
                    self.syncHealth[account] = .live
                }
                self.publishAccounts()
            }
        }
    }
    private func cancelDownloads(account: String? = nil) {
        let keys = downloads.keys.filter { account == nil || $0.account == account }
        for key in keys { downloads[key]?.cancel(); downloads[key] = nil }
        for key in Array(fillRefillTasks.keys) where account == nil || key == account {
            fillRefillTasks[key]?.cancel(); fillRefillTasks[key] = nil
        }
        downloadQueue.removeAll { account == nil || $0.account == account }
    }

    func suspendForBackground() async {
        setVisible(false)
        cloudTask?.cancel(); cloudTask = nil
        cloudWake?.cancel(); cloudWake = nil
        reprepareTask?.cancel(); reprepareTask = nil
        receivedDateRepairTask?.cancel(); receivedDateRepairTask = nil
        deliveryTask?.cancel(); deliveryTask = nil
        deliveryWake?.cancel(); deliveryWake = nil
        draftDeliveryTask?.cancel(); draftDeliveryTask = nil
        draftWake?.cancel(); draftWake = nil
        inboxCountTask?.cancel(); inboxCountTask = nil
        refusalTask?.cancel(); refusalTask = nil
        removalStatusTask?.cancel(); removalStatusTask = nil
        await gmailSearch.releaseForBackground()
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
        publishAccountStatus()
    }

    private func publishAccountStatus() {
        guard !accountObservers.isEmpty else { return }
        let value = accounts
        for callback in accountObservers.values { callback(value) }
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
        let writer = self.writer, clock = self.clock
        delivery = GmailIntentDelivery(store: intent, api: api, token: { [access] account in
            try await access.mailAccessToken(accountID: account).value
        }, allowed: { [weak self] account in
            await self?.canDeliver(account) ?? false
        }, accept: { account, value in
            guard let message = value.id, let history = value.historyId else { throw GmailIntentDelivery.Failure.malformedConfirmation }
            let nowMS = Int64(clock.now.timeIntervalSince1970 * 1_000)
            _ = try await writer.transact { db in
                let previous = try String.fetchOne(db, sql: "SELECT m.history_id FROM message m JOIN account a ON a.account_pk=m.account_pk WHERE a.email=? AND m.gmail_id=?", arguments: [account, message]).flatMap(GmailNumber.unsigned)
                if let previous, previous > history { throw GmailIntentDelivery.Failure.staleConfirmation }
                let change = try MailMessageImporter.apply(FetchedMessage(wire: value, floor: history, headers: MessageHeaders(payload: value.payload), structure: nil), account: account, myAddresses: [account], nowMS: nowMS, in: db)
                guard !change.conversations.isEmpty else { throw GmailIntentDelivery.Failure.staleConfirmation }
                return change
            }
        }, settled: { [weak self] account, message, keys, outcome in
            await self?.deliverySettled(account: account, message: message, keys: keys, outcome: outcome)
        }, relabeled: { [weak self] account, name, id, messages in
            await self?.labelResolved(account: account, name: name, id: id, messages: messages)
        })
        for account in access.connectedAccountIDs {
            if let purged = try? await intent.discardUndeliveredRuleAssertions(account: account), !purged.isEmpty {
                try? await coordinator.refresh(account: account, messages: purged)
            }
        }
        refreshRefusals()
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
        enqueue(change, to: target, accepted: nil)
    }

    func applyFromNotification(_ change: MailChange, to target: MailTarget) async -> Bool {
        guard permitsChanges(to: target) else { return false }
        return await withCheckedContinuation { result in
            _ = enqueue(change, to: target) { result.resume(returning: $0) }
        }
    }

    nonisolated static let latestConversationReadingSQL = """
        SELECT m.internal_date, m.arrival_seq
        FROM account a
        JOIN thread t ON t.account_pk=a.account_pk
        JOIN message m ON m.thread_pk=t.thread_pk
        WHERE a.email=? AND t.gmail_id=?
        ORDER BY m.internal_date DESC
        LIMIT 1
        """

    private func enqueue(_ change: MailChange, to target: MailTarget, accepted: ((Bool) -> Void)?) -> MailReceipt {
        guard nextActionSequence > 0, nextActionSequence < Int64.max else {
            status.value.store = .cannotSave(.unavailable)
            accepted?(false)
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
            var persisted = false
            defer { accepted?(persisted) }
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
                    persisted = result.sequence != nil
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
                } else if case .conversations(let conversations) = target, !conversations.isEmpty {
                    resolved = try await self.stores.index.read { db in
                        try conversations.map { id in
                            guard let row = try Row.fetchOne(db, sql: Self.latestConversationReadingSQL,
                                arguments: [id.account.lowercased(), id.thread]) else {
                                throw MailActionCoordinator.Failure.missingConversation
                            }
                            return MailActionReading(id: id, asOf: row["internal_date"], arrivalSequence: row["arrival_seq"])
                        }
                    }
                } else { throw MailIntentStore.Failure.invalidGroup }
                let targets = resolved.map {
                    MailActionCoordinator.Target(id: $0.id, asOf: $0.asOf, messageArrivalCeiling: $0.arrivalSequence)
                }
                let result = try await coordinator.apply(change, to: targets, sequence: sequence,
                    at: Int64(Date().timeIntervalSince1970 * 1000))
                self.finishedAction(result, receipt: receipt, remember: change)
                persisted = result.sequence != nil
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
        if let deletion = draftUndo[original.sequence], let driver = draftDriver {
            let receipt = MailReceipt(sequence: draftReceipt().sequence, count: nil)
            unconfirmedDraftChanges.insert(receipt)
            enqueueDraftWork { [weak self] in
                guard let self, self.draftDriver === driver else { return }
                await self.commitDraftChange(receipt) {
                    try await driver.restore(deletion.id, discardID: deletion.discardID)
                    self.deletedDrafts.remove(deletion.id)
                    self.draftUndo[original.sequence] = nil
                }
            }
            return receipt
        }
        if let archived = sendDoneUndo.removeValue(forKey: original.sequence) {
            sendArchivedDrafts.remove(archived.draft)
            return undo(archived.done)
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

    static let snoozeFallbackGrace: Int64 = 2 * 60 * 1000

    private func afterCaughtUpPass(_ account: String) async {
        guard let coordinator = actionCoordinator, nextActionSequence > 0, nextActionSequence < Int64.max else { return }
        let sequence = nextActionSequence
        nextActionSequence += 1
        let now = Int64(Date().timeIntervalSince1970 * 1000)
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
    private func recordReadFailure(_ error: Error, account: String, minimumDelay: TimeInterval? = nil) {
        reportReadFailure(Self.failureDetail(error))
        failures.insert(account)
        if error as? GmailError == .unauthorized { access.dropMailAccessToken(accountID: account) }
        let rateLimited: Bool
        if case GmailError.limited = error { rateLimited = true } else { rateLimited = false }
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

    nonisolated static func failureDetail(_ error: Error) -> String {
        if let gmail = error as? GmailError { return String(describing: gmail) }
        if let database = error as? DatabaseError { return "sqlite code=\(database.extendedResultCode.rawValue)" }
        return "\(String(reflecting: type(of: error))); code=\((error as NSError).code)"
    }

    private func stopSync(account: String? = nil) {
        let wasChecking = checkingForNewMail
        for key in Array(syncTasks.keys) where account == nil || account == key {
            syncTasks[key]?.cancel(); syncTasks[key] = nil; syncOwners[key] = nil
            syncSleeping.remove(key); syncRecheck.remove(key)
            checkingForNewMail.remove(key)
        }
        if wasChecking != checkingForNewMail { publishAccountStatus() }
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
        let wasPending = enumerationPending(account)
        syncEnumerationComplete[account] = progress.enumerationComplete ?? !progress.hasMore
        if progress.downloadingOlderMail { archiveSync.insert(account) }
        else { archiveSync.remove(account) }
        guard wasPending != enumerationPending(account) else { return }
        let connected = accounts.filter { $0.state == .connected }
        guard connected.contains(where: { $0.id == account }) else { return }
        let affectsUnified = !connected.contains { $0.id != account && enumerationPending($0.id) }
        func affected(_ scope: MailScope) -> Bool {
            guard draftPageDriver(for: scope) == nil, Self.view(for: scope) != nil else { return false }
            if let selected = Self.account(for: scope) { return selected == account }
            return affectsUnified
        }
        firstPageOrder.removeAll { scope in
            guard affected(scope) else { return false }
            firstPages[scope] = nil
            return true
        }
        for (id, subscription) in subscriptions where affected(subscription.scope) { refresh(id) }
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
                    self.syncSleeping.remove(account); self.syncRecheck.remove(account)
                    if self.checkingForNewMail.remove(account) != nil { self.publishAccountStatus() }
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
                    let now = self.clock.now
                    let lastCheck = self.lastSync[account] ?? .distantPast
                    let showCheck = now.timeIntervalSince(lastCheck) >= 60
                    if showCheck, self.checkingForNewMail.insert(account).inserted { self.publishAccountStatus() }
                    let progress = try await worker.pass(account: account, nowMS: Int64(now.timeIntervalSince1970 * 1000))
                    try Task.checkCancellation()
                    self.checkingForNewMail.remove(account)
                    self.pushFeedFailures[account] = nil
                    self.acceptSyncProgress(progress, account: account)
                    if let retry = self.syncRetryAt[account], retry > self.clock.now {
                        self.syncHealth[account] = .limited(until: retry)
                        self.publishAccounts()
                        continue
                    }
                    self.syncRetryAt[account] = nil
                    let moreFill = try await self.queueSyncFill(account)
                    try Task.checkCancellation()
                    if moreFill { self.archiveSync.insert(account) }
                    attempts = 0
                    self.failures.remove(account)
                    self.lastSync[account] = self.clock.now
                    let more = progress.hasMore
                    if !progress.hasMore { await self.afterCaughtUpPass(account) }
                    self.syncHealth[account] = (more || moreFill) ? .catchingUp : .live
                    try await self.loadRemovalStatus()
                    self.publishAccounts()
                    if self.syncRecheck.remove(account) != nil { continue }
                    let idleDelay: TimeInterval = self.syncUsesCloud[account] == true ? 10 : 30
                    let pollQuickly = more && !progress.waitingOnCloud
                    let wakeAt = self.clock.now.addingTimeInterval(pollQuickly ? 2 : idleDelay)
                    self.syncSleeping.insert(account)
                    do {
                        try await self.clock.sleep(until: wakeAt)
                        self.syncSleeping.remove(account)
                    } catch {
                        self.syncSleeping.remove(account)
                        throw error
                    }
                } catch GmailMailboxSync.Failure.busy, MailCloudFeedSync.Failure.busy {
                    guard !Task.isCancelled else { return }
                    if self.checkingForNewMail.remove(account) != nil { self.publishAccountStatus() }
                    try? await Task.sleep(for: .seconds(2))
                } catch {
                    guard !Task.isCancelled else { return }
                    self.checkingForNewMail.remove(account)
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
                }
            }
        }
    }

    private func queueSyncFill(_ account: String) async throws -> Bool {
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
        guard let driver = await currentDraftDriver() else { throw MailDraftDriver.Failure.notFound }
        switch choice {
        case .keepAsDraft: try await driver.keepLegacyAsDraft(id)
        case .checkAgain: try await driver.flush(id)
        case .keepMine, .useOther: try await driver.resolveConflict(id, keepMine: choice == .keepMine)
        default: throw MailDraftDriver.Failure.notEditable
        }
        guard let record = try await driver.record(id), draftDriver === driver else { return nil }
        draftCache.removeValue(forKey: id)
        draftChanged(record)
        resumeDraftDelivery()
        return [.sent, .deleted].contains(record.state) ? nil : draftCache[id]
    }

    func answer(_ question: MailQuestion.ID, _ choice: MailChoice) {
        if question.raw.hasPrefix("draft:") {
            let id = MailDraftID(raw: String(question.raw.dropFirst(6)))
            let session = draftSession
            Task { [weak self] in
                guard self?.draftSession == session else { return }
                do { _ = try await self?.resolveDraftQuestion(id, choice: choice) }
                catch { self?.emit(.draftNotSaved(id, .unavailable)) }
            }
            return
        }
        Task { [weak self] in try? await self?.applyRemovalAnswer(question.raw, choice: choice) }
    }
}

struct MailReviewedDraft: Sendable {
    let to: [String]
    let cc: [String]
    let bcc: [String]
    let subject: String
    let body: String

    func apply(to draft: inout MailDraft) {
        func people(_ addresses: [String]) -> [MailPerson] {
            addresses.map { MailPerson(name: nil, address: $0, isMe: false, isKnown: false, fromTheirMail: false) }
        }
        draft.to = people(to)
        draft.cc = people(cc)
        draft.bcc = people(bcc)
        draft.subject = subject
        draft.body = MailPlainText.text(body)
        draft.encodedBytes = body.utf8.count
    }
}

extension MailLiveSource {
    private func resetDrafts() {
        let hadDriver = draftDriver != nil
        let interrupted = unconfirmedDraftChanges
        unconfirmedDraftChanges.removeAll()
        deletedDrafts.removeAll()
        draftSession = UUID()
        draftDriver = nil
        draftReadTask?.cancel(); draftReadTask = nil; draftReadAgain = false
        draftWake?.cancel(); draftWake = nil
        draftDeliveryTask?.cancel(); draftDeliveryTask = nil; draftDeliveryDirty = false
        draftWork = nil
        for (_, permit) in overnightSaves.values { permit.invalidate() }
        draftCache.removeAll(); draftCacheOrder.removeAll()
        draftStates.removeAll(); draftGenerations.removeAll()
        draftSentMessages.removeAll(); draftRemoteMessages.removeAll()
        draftUndo.removeAll(); sendDoneUndo.removeAll(); sendArchivedDrafts.removeAll()
        draftSaveFailures.removeAll()
        durablePendingDraftSends = false
        status.value.questions.removeAll { $0.id.raw.hasPrefix("draft:") }
        for receipt in interrupted { emit(.notSaved(receipt, .unavailable)) }
        if hadDriver {
            overnightReviewChanges.send(nil)
            refreshDraftSubscriptions()
        }
    }

    private func refreshDraftSubscriptions() {
        refreshAfterAction()
        publishAccountStatus()
    }

    func prepareDrafts(intent: MailIntentStore, scope: String?, api: any GmailDraftAPI,
                       contextAllowed: @escaping @Sendable () async -> Bool,
                       compose: @escaping @Sendable (MailDraftRecord.Snapshot) throws -> GmailDraftComposition) async throws {
        let preparation = UUID()
        draftPreparation = preparation
        if let scope, draftContext == scope { return }
        while let commit = localDraftCommit {
            await commit.value
            guard draftPreparation == preparation else { return }
        }
        resetDrafts()
        guard let scope else { return }
        let session = draftSession
        try await intent.importLegacyDrafts(scope: scope, accounts: Set(access.connectedAccountIDs))
        guard draftSession == session else { return }
        let driver = MailDraftDriver(scope: scope, store: intent, api: api,
            token: { [access] account in try await access.mailAccessToken(accountID: account).value },
            allowed: { [weak self] account in
                guard await contextAllowed() else { return false }
                return await self?.canDeliverDraft(account, session: session) ?? false
            }, compose: compose, sendAs: { [weak self] account in
                await self?.aliasAddresses(account) ?? []
            }, changed: { [weak self] record, becamePending in
                Task { @MainActor in
                    guard let self, self.draftSession == session else { return }
                    self.draftChanged(record)
                    if becamePending { self.resumeDraftDelivery() }
                }
            })
        let pending = try await driver.hasPendingSends()
        let records = try await driver.records()
        guard draftSession == session else { return }
        draftDriver = driver
        overnightReviewChanges.send(nil)
        durablePendingDraftSends = pending
        for record in records { draftChanged(record, initial: true) }
        refreshDraftSubscriptions()
        refreshDrafts()
        resumeDraftDelivery()
    }
    private func canDeliverDraft(_ account: String, session: UUID) -> Bool {
        draftSession == session && canDeliver(account)
    }
    private func currentDraftDriver() async -> MailDraftDriver? {
        guard let driver = draftDriver else { return nil }
        await draftWork?.value
        return draftDriver === driver ? driver : nil
    }
    private func commitDraftChange(_ receipt: MailReceipt, _ write: @escaping @MainActor () async throws -> Void) async {
        let commit = Task { @MainActor in
            defer {
                unconfirmedDraftChanges.remove(receipt)
                localDraftCommit = nil
            }
            do {
                try await write()
                emit(.applied(receipt, count: 1))
                resumeDraftDelivery()
            } catch {
                emit(.notSaved(receipt, .unavailable))
            }
        }
        localDraftCommit = commit
        await commit.value
    }
    private func enqueueDraftWork(persistLocalEdit: Bool = false, _ work: @escaping @MainActor () async -> Void) {
        let previous = draftWork, session = draftSession
        draftWork = Task { [weak self] in
            await previous?.value
            guard persistLocalEdit || self?.draftSession == session else { return }
            await work()
        }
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
            labels: [], reason: .draft(firstLine: String(snippet.prefix(100)), isAI: record.hasOvernightAttribution))
    }
    private func draftReceipt() -> MailReceipt {
        let sequence = nextActionSequence; nextActionSequence += 1
        return MailReceipt(sequence: UInt64(sequence), count: 1)
    }
    private func draftChanged(_ record: MailDraftRecord, initial: Bool = false) {
        guard draftContext == record.scope else { return }
        let id = record.snapshot.id, previous = draftStates[id]
        let previousConversation = draftCache[id]?.conversation
        let previousDraft = draftCache[id]
        if let generation = draftGenerations[id], generation > record.generation { return }
        if !initial, previous != record.state || record.snapshot.isReply {
            overnightReviewChanges.send([record.snapshot.conversation])
        }
        draftGenerations[id] = record.generation
        draftCacheOrder.removeAll { $0 == id }; draftCacheOrder.append(id)
        while draftCacheOrder.count > 100 {
            guard let victim = draftCacheOrder.first(where: { !draftSaveFailures.contains($0) && $0 != id }) else { break }
            draftCacheOrder.removeAll { $0 == victim }
            deletedDrafts.remove(victim)
            draftCache.removeValue(forKey: victim); draftStates.removeValue(forKey: victim); draftGenerations.removeValue(forKey: victim); draftSentMessages.removeValue(forKey: victim); draftRemoteMessages.removeValue(forKey: victim)
        }
        if !initial, let driver = draftDriver {
            Task { [weak self] in
                if let pending = try? await driver.hasPendingSends(), self?.draftDriver === driver {
                    self?.durablePendingDraftSends = pending
                }
            }
        }
        var draft = record.presentedDraft
        draft.draftContext = record.scope
        if record.state == .editing, record.awaitingFirstEdit != true {
            let saved: MailDraft.SyncState = record.remote != nil && record.revision == record.acknowledgedRevision
                && !record.conflict && record.pending == nil ? .gmail : .local
            draft.syncState = saved
            if !initial { emit(.draftSaved(id, draft.editedAt, saved)) }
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
            var newer = cached
            newer.delivery = draft.delivery
            if draft.receivedOvernight == false { newer.receivedOvernight = false }
            draftCache[id] = newer
        } else { draftCache[id] = draft }
        if let previousDraft, let updated = draftCache[id],
           (previousDraft.editToken != updated.editToken && updated.syncState == .gmail) ||
            previousDraft.receivedOvernight != updated.receivedOvernight {
            emit(.draftRefreshed(updated))
        }
        if record.wantsDelete || record.state == .deleted { deletedDrafts.insert(id) }
        else { deletedDrafts.remove(id) }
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
        guard !initial else { return }
        if record.state == .sent && previous != nil && previous != .sent {
            emit(.sent(id, draft.conversation))
            if record.thenDone, sendArchivedDrafts.remove(id) == nil {
                _ = apply(.done, to: .conversations([draft.conversation]))
            }
        }
        if record.state == .failed && previous != nil && previous != .failed {
            if record.pending?.action == .delete {
                emit(.draftNotSaved(id, .unavailable))
            } else if record.pending == nil && record.deliveryFailed == true {
                if let sequence = sendDoneUndo.first(where: { $0.value.draft == id })?.key {
                    rollbackSendDone(for: sequence)
                }
                emit(.draftRejected(id))
            } else {
                emit(.sendFailed(id, .other))
            }
        }
        for (token, subscription) in conversationSubscriptions where subscription.id == draft.conversation || subscription.id == previousConversation { refreshConversation(token) }
        for token in subscriptions.keys { refresh(token) }
    }
    func overnightCandidates(since: Date, limit: Int, accounts enabled: Set<String>, before: MailOrderKey?) async throws
        -> (conversations: [MailConversation], next: MailOrderKey?) {
        guard draftDriver != nil, limit > 0 else { return ([], nil) }
        let requested = Set(enabled.map { $0.lowercased() })
        let allowed = Set(accounts.filter { $0.state == .connected && requested.contains($0.id.lowercased()) && deliveryAllowed($0.id) }.map { $0.id.lowercased() })
        guard !allowed.isEmpty else { return ([], nil) }
        let count = min(limit, 24)
        let page = try await MailIndexReader(stores: stores).page(
            PageRequest(view: .allMail(account: nil), account: nil, filters: [], before: before, limit: count + 1, allowedAccounts: allowed))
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
        let recipients = MailOvernightDrafts.replyRecipients(to: message, myAddresses: mine)
        guard let rfc, !rfc.isEmpty, !recipients.to.isEmpty,
              (recipients.to + recipients.cc).allSatisfy({ MailAddressRules.isValid($0.address) }) else { return false }
        var draft = MailDraft(id: MailOvernightDrafts.draftID(for: id, anchor: anchor),
            conversation: id, account: id.account, isReply: true, isForward: false, from: from,
            to: recipients.to, cc: recipients.cc, bcc: [], subject: MailReplyRules.subject(for: .reply(to: anchor), original: conversation.subject),
            body: MailPlainText.text(body), signature: from.hasSignature ? MailBodyHTML.bananaSignature : nil,
            quote: nil, attachments: [], format: .banana, schedule: nil, remindIfNoReply: nil,
            delivery: nil, encodedBytes: body.utf8.count, editedAt: Date())
        draft.replyToMessage = anchor
        var value = MailDraftRecord(scope: driver.scope, snapshot: .init(draft))
        value.snapshot.inReplyTo = rfc
        try checkComposerEvidenceAccess(for: id)
        let permit = MailOvernightSavePermit(), token = UUID()
        overnightSaves[token] = (id.account, permit)
        defer { overnightSaves[token] = nil }
        let inserted = try await withTaskCancellationHandler {
            try await driver.insertOvernightDraft(value, anchor: anchor, stores: stores, isEnabled: { permit.valid && isEnabled() })
        } onCancel: { permit.invalidate() }
        guard inserted, draftDriver === driver else { return false }
        draftChanged(value)
        if value.needsDelivery { resumeDraftDelivery() }
        return true
    }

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
        let saved = try await withTaskCancellationHandler {
            try await driver.insertOvernightOutcome(payload, conversation: id, anchor: anchor, rfcID: rfc, stores: stores,
                                                    isEnabled: { permit.valid && isEnabled() })
        } onCancel: { permit.invalidate() }
        if saved { overnightReviewChanges.send(nil) }
        return saved
    }

    func recordOvernightOutcome(_ payload: Data, for id: MailConversationID, anchor: MailMessageID) async throws {
        guard anchor.account == id.account, let driver = draftDriver else { return }
        try await driver.recordOvernightOutcome(payload, conversation: id, anchor: anchor.message)
        overnightReviewChanges.send(nil)
    }

    func overnightOutcome(for id: MailConversationID) async -> (anchor: MailMessageID, payload: Data)? {
        guard let driver = draftDriver, accounts.contains(where: { $0.id == id.account && $0.state == .connected }),
              let found = try? await driver.overnightOutcome(conversation: id) else { return nil }
        return (MailMessageID(account: id.account, message: found.anchor), found.payload)
    }

    func canReviewOvernight(account: String, scope: String) -> Bool {
        draftContext == scope && deliveryAllowed(account) && accounts.contains { $0.id == account && $0.state == .connected }
    }

    func overnightReviewPage(account: String, scope: String, after: String, limit: Int) async throws -> [MailOvernightRecord] {
        guard let driver = draftDriver, canReviewOvernight(account: account, scope: scope) else { return [] }
        let records = try await driver.overnightReviewPage(account: account, after: after, limit: limit)
        guard draftDriver === driver, canReviewOvernight(account: account, scope: scope) else { return [] }
        return records
    }

    func isCurrentOvernightReview(_ record: MailOvernightRecord) async throws -> Bool {
        let id = record.conversation
        guard let driver = draftDriver, record.anchor.account == id.account,
              canReviewOvernight(account: id.account, scope: record.scope),
              try await driver.isCurrentOvernightReview(record),
              try await stores.index.read({ try MailOvernightDrafts.latestInbound(id, in: $0) }) == record.anchor.message
        else { return false }
        try checkComposerEvidenceAccess(for: id)
        return draftDriver === driver && canReviewOvernight(account: id.account, scope: record.scope)
    }

    func clearOvernightOutcome(matching record: MailOvernightRecord) async throws -> Bool {
        guard let driver = draftDriver, canReviewOvernight(account: record.conversation.account, scope: record.scope) else {
            return false
        }
        let removed = try await driver.clearOvernightOutcome(matching: record)
        overnightReviewChanges.send(nil)
        return removed
    }

    func freshDraft(_ kind: MailDraftKind) async -> MailDraft? {
        var draft = emptyDraft(kind)
        return try? await createDraft(kind, draft: &draft, reviewed: nil, requiringNew: true)
    }

    func newDraft(_ kind: MailDraftKind) async -> MailDraft {
        var draft = emptyDraft(kind)
        do { return try await createDraft(kind, draft: &draft, reviewed: nil) }
        catch {
            if draft.draftContext == draftDriver?.scope {
                draftCache[draft.id] = draft
                status.value.store = .cannotSave(.unavailable)
                emit(.draftNotSaved(draft.id, .unavailable))
            }
            return draft
        }
    }

    private func emptyDraft(_ kind: MailDraftKind) -> MailDraft {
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
        draft.draftContext = draftDriver?.scope
        return draft
    }

    private func createDraft(_ kind: MailDraftKind, draft: inout MailDraft, reviewed: MailReviewedDraft?, requiringNew: Bool = false) async throws -> MailDraft {
        let account = draft.account
        var replyID: String?, forwardMessageID: String?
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
                if reviewed == nil, !requiringNew, let existing = try await driver.editableReply(in: conversation.id, message: message, rfcID: identity.1) {
                    guard draftDriver === driver else { throw MailDraftDriver.Failure.changed }
                    draftChanged(existing)
                    return draftCache[existing.snapshot.id] ?? existing.presentedDraft
                }
                draft.replyToMessage = message
            }
            let originalBody = await body(message)
            draft.conversation = conversation.id; draft.isReply = !forward; draft.isForward = forward
            if reviewed == nil {
                let recipients = MailReplyRules.recipients(for: kind, original: original, myAddresses: Set(accounts.map { $0.id.lowercased() }))
                draft.to = recipients.to; draft.cc = recipients.cc
                draft.subject = MailReplyRules.subject(for: kind, original: conversation.subject)
            }
            if originalBody != .notOnDevice {
                draft.quote = MailReplyRules.quote(message: original, body: originalBody, subject: conversation.subject, forward: forward)
            }
            replyID = forward ? nil : identity.1
            if forward {
                forwardMessageID = message.message
                draft.replyToMessage = message
                draft.attachments = original.attachments.map {
                    MailDraftAttachment(id: $0.id.part, name: $0.name, bytes: $0.bytes, file: nil, isExecutable: $0.isExecutable)
                }
            }
        }
        guard draftDriver === driver else { throw MailDraftDriver.Failure.changed }
        reviewed?.apply(to: &draft)
        do {
            try await driver.create(draft, inReplyTo: replyID, forwardMessageID: forwardMessageID,
                                    awaitingFirstEdit: reviewed == nil, requireNewReply: requiringNew || reviewed != nil)
        } catch MailDraftDriver.Failure.changed {
            guard reviewed == nil, !requiringNew, let anchor = draft.replyToMessage,
                  let existing = try await driver.editableReply(in: draft.conversation, message: anchor, rfcID: replyID) else {
                throw MailDraftDriver.Failure.changed
            }
            guard draftDriver === driver else { throw MailDraftDriver.Failure.changed }
            draftChanged(existing)
            return draftCache[existing.snapshot.id] ?? existing.presentedDraft
        }
        guard draftDriver === driver else { throw MailDraftDriver.Failure.changed }
        draftCache[draft.id] = draft
        draftStates[draft.id] = .editing
        return draft
    }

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
        let originalParticipants: [String]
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
        let threadWide = MailReplyRules.recipients(for: .replyAll(to: original.id), original: original, myAddresses: mine)
        let originalParticipants = Array(Set(
            ([original.from.address] + threadWide.to.map(\.address) + threadWide.cc.map(\.address))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )).sorted()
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
            originalParticipants: originalParticipants,
            subject: subject,
            threadSubject: conv.subject,
            originalSender: senderLabel
        )
    }

    func assistantCreateAndSaveDraft(kind: MailDraftKind, reviewed: MailReviewedDraft, scope: String) async throws -> MailDraft {
        var draft = emptyDraft(kind)
        guard draft.draftContext == scope, !draft.account.isEmpty, deliveryAllowed(draft.account),
              accounts.contains(where: { $0.id == draft.account && $0.state == .connected }) else {
            throw AssistantFailure(message: "Connect an Email account that allows composing before saving a draft.")
        }
        do {
            return try await createDraft(kind, draft: &draft, reviewed: reviewed)
        } catch MailDraftDriver.Failure.changed where draftDriver?.scope == scope {
            throw AssistantFailure(message: "A reply draft already exists. Open it in Email to continue editing.")
        } catch {
            throw AssistantFailure(message: "Couldn’t save the email draft to Email.")
        }
    }

    func people(matching text: String, limit: Int) async -> [MailPerson] {
        let mine = Set(accounts.map { $0.id.lowercased() } + accounts.flatMap(\.identities).map { $0.address.lowercased() })
        return (try? await stores.index.read { db in
            try MailCorrespondents.search(text, limit: limit, mine: mine, in: db)
        }) ?? []
    }

    func aliasAddresses(_ account: String) -> Set<String> {
        Set((sendAsIdentities[account] ?? []).map { $0.address.lowercased() }).subtracting([account.lowercased()])
    }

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
        if let cached = draftCache[id] { return deletedDrafts.contains(id) ? nil : cached }
        guard let driver = draftDriver, let record = try? await driver.record(id), draftDriver === driver,
              !record.wantsDelete, record.state != .deleted else { return nil }
        draftChanged(record)
        return draftCache[id]
    }
    func save(_ draft: MailDraft) {
        guard let driver = draftDriver, draft.draftContext == driver.scope else {
            emit(.draftNotSaved(draft.id, .unavailable))
            return
        }
        draftCache[draft.id] = draft
        enqueueDraftWork(persistLocalEdit: true) { [weak self] in
            do { try await driver.save(draft) }
            catch {
                guard let self, self.draftDriver === driver else { return }
                self.draftCache[draft.id] = draft
                self.draftSaveFailures.insert(draft.id)
                self.status.value.store = .cannotSave(.unavailable)
                self.emit(.draftNotSaved(draft.id, .unavailable))
                return
            }
            guard let self, self.draftDriver === driver else { return }
            self.draftSaveFailures.remove(draft.id)
            self.resumeDraftDelivery()
        }
    }
    @discardableResult func send(_ id: MailDraftID, _ options: MailSendOptions) -> MailReceipt {
        guard let driver = draftDriver else { return MailReceipt(sequence: 0, count: 0) }
        let receipt = draftReceipt(), expectedEditToken = draftCache[id]?.editToken
        if options.thenDone, let conversation = draftCache[id]?.conversation,
           subscriptions.values.contains(where: { ($0.last?.rows ?? []).contains(where: { $0.id == conversation }) }) {
            let doneReceipt = apply(.done, to: .conversations([conversation]))
            if doneReceipt.sequence != 0 {
                sendDoneUndo[receipt.sequence] = (id, doneReceipt)
                sendArchivedDrafts.insert(id)
            }
        }
        enqueueDraftWork { [weak self] in
            guard self?.draftSaveFailures.contains(id) == false else {
                self?.rollbackSendDone(for: receipt.sequence)
                self?.emit(.notSaved(receipt, .unavailable))
                return
            }
            do {
                try await driver.queueSend(id, options: options, expectedEditToken: expectedEditToken)
                guard self?.draftDriver === driver else { return }
                self?.emit(.applied(receipt, count: 1))
            }
            catch {
                guard self?.draftDriver === driver else { return }
                self?.rollbackSendDone(for: receipt.sequence)
                self?.emit(.notSaved(receipt, .unavailable))
                return
            }
            self?.resumeDraftDelivery()
        }
        return receipt
    }

    private func rollbackSendDone(for sendSequence: UInt64) {
        guard let archived = sendDoneUndo.removeValue(forKey: sendSequence) else { return }
        sendArchivedDrafts.remove(archived.draft)
        _ = undo(archived.done)
    }
    func cancelSend(_ id: MailDraftID) async -> Bool {
        guard let driver = await currentDraftDriver() else { return false }
        return (try? await driver.cancelSend(id)) ?? false
    }
    func makeEditable(_ id: MailDraftID) async -> MailDraft? {
        do {
            guard let driver = await currentDraftDriver() else { return nil }
            var value = try await driver.makeEditable(id)
            guard draftDriver === driver else { return nil }
            value.draftContext = driver.scope
            draftCache[id] = value
            resumeDraftDelivery()
            return value
        } catch {
            return nil
        }
    }
    func addAttachment(_ file: URL, to id: MailDraftID) async -> MailDraftAttachment? {
        await addAttachment(file, to: id, basedOn: nil)
    }
    func addAttachment(_ file: URL, to id: MailDraftID, basedOn editToken: String?) async -> MailDraftAttachment? {
        guard let driver = await currentDraftDriver() else { return nil }
        do {
            let file = try await driver.addAttachment(file, to: id, basedOn: editToken)
            return draftDriver === driver ? file : nil
        }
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
    @discardableResult func discard(_ request: MailDraftDiscard) -> MailReceipt {
        let id = request.viewed.id
        guard let driver = draftDriver, request.viewed.draftContext == driver.scope,
              !draftSaveFailures.contains(id) else { return MailReceipt(sequence: 0, count: 0) }
        let receipt = MailReceipt(sequence: draftReceipt().sequence, count: nil)
        unconfirmedDraftChanges.insert(receipt)
        enqueueDraftWork { [weak self] in
            guard let self, self.draftDriver === driver else { return }
            defer { self.unconfirmedDraftChanges.remove(receipt) }
            do {
                guard !self.draftSaveFailures.contains(id) else { throw MailDraftDriver.Failure.changed }
                try await driver.prepareDiscard(request)
            } catch {
                if self.draftDriver === driver { self.emit(.notSaved(receipt, .unavailable)) }
                return
            }
            guard self.draftDriver === driver else { return }
            await self.commitDraftChange(receipt) {
                guard !self.draftSaveFailures.contains(id) else { throw MailDraftDriver.Failure.changed }
                let discardID = try await driver.commitDiscard(request)
                self.deletedDrafts.insert(id)
                self.draftUndo[receipt.sequence] = (id, discardID)
                if self.draftUndo.count > 100, let oldest = self.draftUndo.keys.min() {
                    self.draftUndo[oldest] = nil
                }
            }
        }
        return receipt
    }
    var hasUnfinishedSends: Bool { durablePendingDraftSends || draftStates.values.contains { [.held, .sending, .uncertain].contains($0) } }
    func finishSends(within limit: TimeInterval) async {
        guard let driver = await currentDraftDriver() else { return }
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
        guard active, let driver = draftDriver else { return }
        if draftReadTask != nil { draftReadAgain = true; return }
        draftReadAgain = false
        let connected = accounts.filter { $0.state == .connected }.map(\.id)
        draftReadTask = Task { [weak self] in
            defer {
                if let self, self.draftDriver === driver {
                    self.draftReadTask = nil
                    if self.draftReadAgain {
                        self.draftReadAgain = false
                        if !Task.isCancelled && self.active { self.refreshDrafts() }
                    }
                }
            }
            for account in connected {
                let scan = UUID().uuidString
                var cursor: String?, seen = Set<String>(), complete = true
                repeat {
                    guard !Task.isCancelled, self?.active == true else { return }
                    do { cursor = try await driver.syncPage(account: account, pageToken: cursor, scan: scan) }
                    catch { complete = false; break }
                    if let cursor, !seen.insert(cursor).inserted { complete = false; break }
                } while cursor != nil
                if complete { try? await driver.finishScan(account: account, scan: scan) }
            }
        }
    }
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
            catch { nextWake = clock.now.addingTimeInterval(30) }
            guard let self, self.draftDriver === driver else { return }
            self.draftDeliveryTask = nil
            if self.draftDeliveryDirty { self.draftDeliveryDirty = false; self.resumeDraftDelivery(); return }
            await self.recordOutgoingWork()
            guard self.draftDriver === driver, self.deliveryRuns, let nextWake else { return }
            let deadline = max(nextWake, clock.now.addingTimeInterval(0.1))
            self.draftWake = Task { [weak self] in
                do { try await clock.sleep(until: deadline) }
                catch { return }
                self?.resumeDraftDelivery()
            }
        }
    }
}

enum MailInboxCount {
    static let cap = 10_000

    static func place(unread: Int, total: MailCount) -> MailPlaceCount {
        MailPlaceCount(unread: MailCount(value: min(cap, unread), isAtLeast: unread > cap), total: total)
    }
}

#endif

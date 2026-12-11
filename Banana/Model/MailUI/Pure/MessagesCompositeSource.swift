#if !BANANA_PUBLIC
import Combine
import Foundation

extension MailConversationID {
    var messagesConversationKey: MessagesConversationKey {
        if isWhatsApp {
            return .whatsApp(account: whatsAppOwner ?? "", chat: thread)
        }
        return .mail(account: account, thread: thread)
    }
}

struct MessagesChatSummary: Equatable, Sendable {
    let jid: String
    let title: String
    let preview: String
    let lastDate: Date
    let isUnread: Bool
    let isArchived: Bool
    let isGroup: Bool
    let isDraft: Bool
}

@MainActor
protocol MessagesChatFeed: AnyObject {
    var isLinked: Bool { get }
    var ownerAccount: String? { get }
    var supportsUnarchive: Bool { get }
    var chatSummaries: [MessagesChatSummary] { get }
    var unreadChatSummaries: [MessagesChatSummary]? { get }
    var draftChatSummaries: [MessagesChatSummary] { get }
    var chatsChanged: AnyPublisher<Void, Never> { get }
    func setArchived(_ archived: Bool, chatJID: String) async throws
    func setRead(_ isRead: Bool, chatJID: String) async throws
    func searchChats(query: String, limit: Int) async -> [MessagesChatSummary]
}

@MainActor
final class MessagesInboxController: ObservableObject {
    static let shared = MessagesInboxController()

    private static let laneKey = "messagesInboxLane"
    private static let routingKey = "messages.inbox.routing"
    private static let legacyMobileRoutingKey = "messagesMobileRouting"
    private static let filterKey = "messages.inbox.filter"

    private let defaults: UserDefaults?
    private let changeSubject = PassthroughSubject<Void, Never>()
    private var wakeTask: Task<Void, Never>?

    @Published var lane: MessagesInboxLane {
        didSet {
            guard lane != oldValue else { return }
            defaults?.set(lane.rawValue, forKey: Self.laneKey)
            changeSubject.send()
        }
    }

    @Published var accountScope: MessagesAccountScope = .all {
        didSet {
            guard accountScope != oldValue else { return }
            if accountScope != .email { emailAccount = nil }
            changeSubject.send()
        }
    }

    @Published var emailAccount: String? = nil {
        didSet {
            guard emailAccount != oldValue else { return }
            changeSubject.send()
        }
    }

    @Published var inboxFilter: MessagesInboxFilter {
        didSet {
            guard inboxFilter != oldValue else { return }
            if let defaults, let data = try? JSONEncoder().encode(inboxFilter) {
                defaults.set(data, forKey: Self.filterKey)
            }
            changeSubject.send()
        }
    }

    @Published private(set) var routing: MessagesInboxRouting {
        didSet {
            guard routing != oldValue else { return }
            if let defaults, let data = try? JSONEncoder().encode(routing) {
                defaults.set(data, forKey: Self.routingKey)
            }
            scheduleWake()
            changeSubject.send()
        }
    }

    var changes: AnyPublisher<Void, Never> { changeSubject.eraseToAnyPublisher() }

    init(defaults: UserDefaults? = .standard, lane: MessagesInboxLane? = nil, routing: MessagesInboxRouting? = nil, inboxFilter: MessagesInboxFilter? = nil) {
        self.defaults = defaults
        let initialLane = lane
            ?? defaults?.string(forKey: Self.laneKey).flatMap(MessagesInboxLane.init(rawValue:))
            ?? .main
        let loadedRouting: MessagesInboxRouting
        if let routing {
            loadedRouting = routing
        } else if let data = defaults?.data(forKey: Self.routingKey) ?? defaults?.data(forKey: Self.legacyMobileRoutingKey),
                  let decoded = try? JSONDecoder().decode(MessagesInboxRouting.self, from: data) {
            loadedRouting = decoded
        } else {
            loadedRouting = MessagesInboxRouting()
        }
        let loadedFilter: MessagesInboxFilter
        if let inboxFilter {
            loadedFilter = inboxFilter
        } else if let data = defaults?.data(forKey: Self.filterKey),
                  let decoded = try? JSONDecoder().decode(MessagesInboxFilter.self, from: data) {
            loadedFilter = decoded
        } else {
            loadedFilter = MessagesInboxFilter()
        }
        self.lane = initialLane
        self.routing = loadedRouting
        self.inboxFilter = loadedFilter
        scheduleWake()
    }

    deinit {
        wakeTask?.cancel()
    }

    func lane(for id: MailConversationID) -> MessagesInboxLane {
        routing.secondary.contains(id.messagesConversationKey) ? .secondary : .main
    }

    func includes(_ id: MailConversationID, in lane: MessagesInboxLane, now: Date = Date()) -> Bool {
        routing.includes(id.messagesConversationKey, in: lane, now: now)
    }

    func snoozedUntil(_ id: MailConversationID, now: Date = Date()) -> Date? {
        guard let date = routing.snoozed?[id.messagesConversationKey], date > now else { return nil }
        return date
    }

    func move(_ id: MailConversationID, to target: MessagesInboxLane) {
        var next = routing
        next.move(id.messagesConversationKey, to: target)
        routing = next
    }

    func setFilterEnabled(_ enabled: Bool) {
        var next = inboxFilter
        if enabled {
            if !next.hasRules {
                if accountScope == .email { next.unreadMail = true }
                else { next.unreadWhatsApp = true }
            }
            if accountScope == .email && !next.unreadMail { next.unreadMail = true }
            if accountScope == .whatsApp && !next.unreadWhatsApp { next.unreadWhatsApp = true }
            next.isEnabled = true
        } else {
            next.isEnabled = false
        }
        inboxFilter = next
    }

    func toggleFilter(scopeHasUnread: Bool) {
        setFilterEnabled(!inboxFilter.isActive(for: accountScope, scopeHasUnread: scopeHasUnread))
    }

    func setFilterUnreadMail(_ unreadOnly: Bool) {
        var next = inboxFilter
        next.unreadMail = unreadOnly
        if unreadOnly { next.isEnabled = true }
        else if !next.hasRules { next.isEnabled = false }
        inboxFilter = next
    }

    func setFilterUnreadWhatsApp(_ unreadOnly: Bool) {
        var next = inboxFilter
        next.unreadWhatsApp = unreadOnly
        if unreadOnly { next.isEnabled = true }
        else if !next.hasRules { next.isEnabled = false }
        inboxFilter = next
    }

    func snooze(_ id: MailConversationID, until date: Date) {
        var next = routing
        next.snooze(id.messagesConversationKey, until: date)
        routing = next
    }

    func unsnooze(_ id: MailConversationID) {
        var next = routing
        let key = id.messagesConversationKey
        var dates = next.snoozed ?? [:]
        dates.removeValue(forKey: key)
        var rebuilt = MessagesInboxRouting()
        for secondaryKey in next.secondary { rebuilt.move(secondaryKey, to: .secondary) }
        for (snoozedKey, until) in dates { rebuilt.snooze(snoozedKey, until: until) }
        next = rebuilt
        routing = next
    }

    func wakeExpiredSnoozes(now: Date = Date()) {
        var next = routing
        next.wake(at: now)
        if next != routing { routing = next }
    }

    private func scheduleWake() {
        wakeTask?.cancel()
        wakeTask = nil
        guard let nextWake = routing.nextWake else { return }
        let seconds = max(0, nextWake.timeIntervalSinceNow)
        wakeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.wakeExpiredSnoozes(now: Date())
        }
    }
}

@MainActor
final class MessagesCompositeSource: MailSource {
    private enum UndoRecord {
        case archived(String)
        case readState(String, previousUnread: Bool)
        case snoozed(MailConversationID, previousUntil: Date?)
        case unsnoozed(MailConversationID, previousUntil: Date)
    }

    private final class ListSubscription {
        var scope: MailScope
        var upstreamScope: MailScope
        var limit: Int
        var lastEmail: MailListSnapshot?
        var needsStructureMerge = false
        let deliver: @MainActor (MailListSnapshot) -> Void
        var upstream: MailObservation?

        init(scope: MailScope, upstreamScope: MailScope, limit: Int,
             deliver: @escaping @MainActor (MailListSnapshot) -> Void) {
            self.scope = scope
            self.upstreamScope = upstreamScope
            self.limit = limit
            self.deliver = deliver
        }
    }

    let email: MailSource
    let controller: MessagesInboxController
    let whatsApp: MessagesChatFeed?
    let whatsAppEnabled: () -> Bool
    let sortKeyScale: Int64
    let clock: () -> Date

    private var listSubscriptions: [UUID: ListSubscription] = [:]
    private var placesSubscriptions: [UUID: (last: MailPlaces?, deliver: @MainActor (MailPlaces) -> Void, upstream: MailObservation?)] = [:]
    private var eventObservers: [UUID: @MainActor (MailEvent) -> Void] = [:]
    private var emailEventsObservation: MailObservation?
    private var cancellables: Set<AnyCancellable> = []

    private var nextSeq: UInt64 = 1
    private var highestSettledSeq: UInt64 = 0
    private var emailToComposite: [UInt64: UInt64] = [:]
    private var compositeToEmail: [UInt64: MailReceipt] = [:]
    private var batchEmailLinks: [UInt64: UInt64] = [:]
    private var pendingEmailSeqs: [UInt64: UInt64] = [:]
    private var localUndo: [UInt64: [UndoRecord]] = [:]
    private var localOnlyReceipts: Set<UInt64> = []

    private var localArchived: Set<String> = []
    private var localUnarchived: Set<String> = []
    private var localUnread: [String: Bool] = [:]
    private var cachedSearchQuery: String?
    private var cachedSearchChats: [MessagesChatSummary] = []
    private var searchTask: Task<Void, Never>?

    init(email: MailSource,
         controller: MessagesInboxController,
         whatsApp: MessagesChatFeed? = nil,
         whatsAppEnabled: @escaping () -> Bool = { true },
         sortKeyScale: Int64 = 1_000,
         now: @escaping () -> Date = { Date() }) {
        self.email = email
        self.controller = controller
        self.whatsApp = whatsApp
        self.whatsAppEnabled = whatsAppEnabled
        self.sortKeyScale = sortKeyScale
        self.clock = now

        emailEventsObservation = email.observeEvents { [weak self] event in
            self?.forwardEmailEvent(event)
        }
        controller.changes.sink { [weak self] in
            self?.republishAll(forcesStructureMerge: true)
        }.store(in: &cancellables)
        whatsApp?.chatsChanged.sink { [weak self] in
            self?.reconcileLocalOverrides()
            self?.republishAll(forcesStructureMerge: false)
        }.store(in: &cancellables)
    }

    var liveMailSource: MailLiveSource? { email.liveMailSource }

    func activate() { email.activate() }
    func setVisible(_ visible: Bool) { email.setVisible(visible) }

    var accounts: [MailAccount] { email.accounts }
    var canCompose: Bool { email.canCompose }
    var supportsScheduledSend: Bool { email.supportsScheduledSend }
    var supportsAccountSwitching: Bool { email.supportsAccountSwitching }
    var supportsSenderBlocking: Bool { email.supportsSenderBlocking }
    func senderPolicyStatus(account: String, sender: String) -> MailSenderPolicyStatus {
        email.senderPolicyStatus(account: account, sender: sender)
    }
    func setSenderBlocked(_ blocked: Bool, account: String, sender: String) async throws {
        try await email.setSenderBlocked(blocked, account: account, sender: sender)
    }
    var syncLimit: MailSyncLimit { email.syncLimit }
    func setSyncLimit(_ limit: MailSyncLimit) { email.setSyncLimit(limit) }
    func conversationsBeyond(_ limit: MailSyncLimit) async -> Int {
        await email.conversationsBeyond(limit)
    }

    func observeAccounts(_ onChange: @escaping @MainActor ([MailAccount]) -> Void) -> MailObservation {
        email.observeAccounts(onChange)
    }

    func observePlaces(_ onChange: @escaping @MainActor (MailPlaces) -> Void) -> MailObservation {
        let token = UUID()
        var initialPlaces: MailPlaces?
        let upstream = email.observePlaces { [weak self] places in
            initialPlaces = places
            guard let self else { return }
            self.placesSubscriptions[token]?.last = places
            onChange(self.mergedPlaces(places))
        }
        placesSubscriptions[token] = (initialPlaces, onChange, upstream)
        return MailObservation { [weak self] in
            guard let self else { return }
            self.placesSubscriptions.removeValue(forKey: token)?.upstream?.cancel()
        }
    }

    func cachedFirstPage(_ scope: MailScope) -> MailListSnapshot? {
        guard let base = email.cachedFirstPage(emailScope(for: scope)) else { return nil }
        return mergedSnapshot(base, requestedScope: scope, limit: base.rows.count)
    }

    func observeList(_ scope: MailScope, limit: Int,
                     _ onChange: @escaping @MainActor (MailListSnapshot) -> Void) -> MailObservation {
        let token = UUID()
        let entry = ListSubscription(scope: scope, upstreamScope: emailScope(for: scope), limit: limit, deliver: onChange)
        listSubscriptions[token] = entry
        if case .search(let query) = scope.place {
            triggerWhatsAppSearch(query: query, limit: limit)
        }
        subscribeUpstream(for: entry)
        return MailObservation { [weak self] in
            guard let self else { return }
            self.listSubscriptions.removeValue(forKey: token)?.upstream?.cancel()
        }
    }

    func observeConversation(_ id: MailConversationID,
                             _ onChange: @escaping @MainActor (MailConversation?) -> Void) -> MailObservation {
        if id.isWhatsApp {
            onChange(nil)
            return MailObservation {}
        }
        return email.observeConversation(id, onChange)
    }

    func conversation(_ id: MailConversationID) async -> MailConversation? {
        guard !id.isWhatsApp else { return nil }
        return await email.conversation(id)
    }

    func cachedConversation(_ id: MailConversationID) async -> MailConversation? {
        guard !id.isWhatsApp else { return nil }
        return await email.cachedConversation(id)
    }

    func body(_ id: MailMessageID) async -> MailBody {
        guard !id.account.hasPrefix(MailConversationID.whatsAppAccountPrefix) else { return .notOnDevice }
        return await email.body(id)
    }

    func body(_ id: MailMessageID, onOpening: @escaping MailBodyOpening) async -> MailBody {
        guard !id.account.hasPrefix(MailConversationID.whatsAppAccountPrefix) else { return .notOnDevice }
        return await email.body(id, onOpening: onOpening)
    }

    func originalHTML(_ id: MailMessageID) async throws -> String? {
        guard !id.account.hasPrefix(MailConversationID.whatsAppAccountPrefix) else { return nil }
        return try await email.originalHTML(id)
    }

    func reportHTML(_ id: MailMessageID) async throws -> String? {
        guard !id.account.hasPrefix(MailConversationID.whatsAppAccountPrefix) else { return nil }
        return try await email.reportHTML(id)
    }

    func resource(_ url: URL, for message: MailMessageID, presentation: MailPresentation) async -> MailResource? {
        guard !message.account.hasPrefix(MailConversationID.whatsAppAccountPrefix) else { return nil }
        return await email.resource(url, for: message, presentation: presentation)
    }

    func suggestions(for text: String) async -> [MailSuggestion] { await email.suggestions(for: text) }
    func people(matching text: String, limit: Int) async -> [MailPerson] { await email.people(matching: text, limit: limit) }
    func queryTokens(_ text: String) -> [MailQueryToken] { email.queryTokens(text) }
    func decideLink(_ url: URL, in message: MailMessageID) async -> MailLinkDecision { await email.decideLink(url, in: message) }
    func draft(_ id: MailDraftID) async -> MailDraft? { await email.draft(id) }
    var status: MailStatus { email.status }
    var badges: MailBadges { email.badges }
    func attachmentProgress(_ id: MailAttachmentID) -> MailProgress { email.attachmentProgress(id) }
    func storageUsed() async -> MailStorage { await email.storageUsed() }

    @discardableResult
    func apply(_ change: MailChange, to target: MailTarget) -> MailReceipt {
        let split = splitTargets(target)
        if !split.whatsApp.isEmpty && split.email == nil {
            return applyWhatsAppOnly(change, ids: split.whatsApp)
        }
        if split.whatsApp.isEmpty, let emailTarget = split.email {
            let raw = email.apply(change, to: emailTarget)
            return mapOutgoingEmailReceipt(raw)
        }
        var totalCount = 0
        var lastSeq: UInt64 = 0
        if let emailTarget = split.email {
            let emailReceipt = mapOutgoingEmailReceipt(email.apply(change, to: emailTarget))
            lastSeq = emailReceipt.sequence
            totalCount += emailReceipt.count ?? 0
        }
        if !split.whatsApp.isEmpty {
            let waReceipt = applyWhatsAppOnly(change, ids: split.whatsApp)
            if lastSeq > 0, waReceipt.sequence > 0 {
                batchEmailLinks[waReceipt.sequence] = lastSeq
            }
            lastSeq = waReceipt.sequence
            totalCount += waReceipt.count ?? 0
        }
        return MailReceipt(sequence: lastSeq, count: totalCount == 0 ? nil : totalCount)
    }

    @discardableResult
    func undo(_ receipt: MailReceipt) -> MailReceipt {
        var lastUndo = MailReceipt(sequence: 0, count: 0)
        if let linkedEmailSeq = batchEmailLinks.removeValue(forKey: receipt.sequence),
           let targetReceipt = compositeToEmail.removeValue(forKey: linkedEmailSeq) {
            lastUndo = mapOutgoingEmailReceipt(email.undo(targetReceipt))
        }
        let isLocal = localOnlyReceipts.remove(receipt.sequence) != nil
        if let records = localUndo.removeValue(forKey: receipt.sequence) {
            let waUndo = undoWhatsApp(records)
            if waUndo.sequence > 0 { lastUndo = waUndo }
            return lastUndo
        }
        if isLocal {
            return lastUndo
        }
        if let targetReceipt = compositeToEmail.removeValue(forKey: receipt.sequence) {
            return mapOutgoingEmailReceipt(email.undo(targetReceipt))
        }
        let raw = email.undo(receipt)
        return mapOutgoingEmailReceipt(raw)
    }

    func retry(_ receipt: MailReceipt) {
        let targetReceipt = compositeToEmail[receipt.sequence] ?? receipt
        email.retry(targetReceipt)
    }

    func discard(_ receipt: MailReceipt) {
        let targetReceipt = compositeToEmail.removeValue(forKey: receipt.sequence) ?? receipt
        email.discard(targetReceipt)
    }

    func newDraft(_ kind: MailDraftKind) async -> MailDraft { await email.newDraft(kind) }
    func save(_ draft: MailDraft) { email.save(draft) }
    func addAttachment(_ file: URL, to draft: MailDraftID) async -> MailDraftAttachment? {
        await email.addAttachment(file, to: draft)
    }
    func removeAttachment(_ id: String, from draft: MailDraftID) { email.removeAttachment(id, from: draft) }
    func addAttachment(_ file: URL, to draft: MailDraftID, basedOn editToken: String?) async -> MailDraftAttachment? {
        await email.addAttachment(file, to: draft, basedOn: editToken)
    }
    func removeAttachment(_ id: String, from draft: MailDraftID, basedOn editToken: String?) {
        email.removeAttachment(id, from: draft, basedOn: editToken)
    }
    func rewriteAsText(_ draft: MailDraftID) async -> MailDraft? { await email.rewriteAsText(draft) }
    func quoteAsText(in draft: MailDraftID) async -> MailDraft? { await email.quoteAsText(in: draft) }
    func changeIdentity(of draft: MailDraftID, to address: String) async -> MailDraft? {
        await email.changeIdentity(of: draft, to: address)
    }
    func resource(_ url: URL, forDraft draft: MailDraftID, presentation: MailPresentation) async -> MailResource? {
        await email.resource(url, forDraft: draft, presentation: presentation)
    }
    @discardableResult func discard(_ draft: MailDraftID) -> MailReceipt {
        mapOutgoingEmailReceipt(email.discard(draft))
    }
    @discardableResult func send(_ draft: MailDraftID, _ options: MailSendOptions) -> MailReceipt {
        mapOutgoingEmailReceipt(email.send(draft, options))
    }
    func cancelSend(_ draft: MailDraftID) async -> Bool { await email.cancelSend(draft) }
    func retrySend(_ draft: MailDraftID) { email.retrySend(draft) }
    func resolveDraftQuestion(_ draft: MailDraftID, choice: MailChoice) async throws -> MailDraft? {
        try await email.resolveDraftQuestion(draft, choice: choice)
    }
    var hasUnfinishedSends: Bool { email.hasUnfinishedSends }
    func finishSends(within limit: TimeInterval) async { await email.finishSends(within: limit) }
    func answer(_ question: MailQuestion.ID, _ choice: MailChoice) { email.answer(question, choice) }
    func checkNow() { email.checkNow() }
    func askGmail(_ scope: MailScope) { email.askGmail(emailScope(for: scope)) }
    func wants(_ ids: [MailConversationID]) {
        let filtered = ids.filter { !$0.isWhatsApp }
        if !filtered.isEmpty { email.wants(filtered) }
    }
    func onScreen(_ ids: [MailConversationID]) {
        let filtered = ids.filter { !$0.isWhatsApp }
        if !filtered.isEmpty { email.onScreen(filtered) }
    }
    func fetchBody(_ id: MailMessageID) {
        guard !id.account.hasPrefix(MailConversationID.whatsAppAccountPrefix) else { return }
        email.fetchBody(id)
    }
    func fetchAttachment(_ id: MailAttachmentID) {
        guard !id.message.account.hasPrefix(MailConversationID.whatsAppAccountPrefix) else { return }
        email.fetchAttachment(id)
    }
    func showPictures(in id: MailMessageID, always grant: MailPictureGrant?) { email.showPictures(in: id, always: grant) }
    func pictureRules() async -> [MailPictureRule] { await email.pictureRules() }
    func removePictureRule(_ rule: MailPictureRule) { email.removePictureRule(rule) }
    func requestPermission(account: String) async -> MailPermissionResult { await email.requestPermission(account: account) }
    @discardableResult func saveSplits(_ splits: [MailSplit]) -> [String] { email.saveSplits(splits) }
    func createLabel(named name: String, account: String) -> MailLabelRef { email.createLabel(named: name, account: account) }
    func unsubscribe(_ id: MailConversationID, expected: URL) async -> MailUnsubscribeResult {
        guard !id.isWhatsApp else { return .unavailable }
        return await email.unsubscribe(id, expected: expected)
    }
    func removeDownloadedMail(account: String?) async { await email.removeDownloadedMail(account: account) }
    func reconsiderKeptMail(account: String) { email.reconsiderKeptMail(account: account) }

    func observeEvents(_ onEvent: @escaping @MainActor (MailEvent) -> Void) -> MailObservation {
        let id = UUID()
        eventObservers[id] = onEvent
        return MailObservation { [weak self] in
            self?.eventObservers.removeValue(forKey: id)
        }
    }

    private func allocateSequence() -> UInt64 {
        let current = nextSeq
        nextSeq += 1
        return current
    }

    private func mapOutgoingEmailReceipt(_ raw: MailReceipt) -> MailReceipt {
        guard raw.sequence > 0 else { return raw }
        let composite = allocateSequence()
        emailToComposite[raw.sequence] = composite
        compositeToEmail[composite] = raw
        pendingEmailSeqs[raw.sequence] = composite
        return MailReceipt(sequence: composite, count: raw.count)
    }

    private func mapIncomingEmailReceipt(_ raw: MailReceipt) -> MailReceipt {
        if let mapped = emailToComposite[raw.sequence] {
            return MailReceipt(sequence: mapped, count: raw.count)
        }
        return raw
    }

    private func forwardEmailEvent(_ event: MailEvent) {
        let translated: MailEvent
        switch event {
        case .applied(let receipt, let count):
            let mapped = mapIncomingEmailReceipt(receipt)
            pendingEmailSeqs.removeValue(forKey: receipt.sequence)
            highestSettledSeq = max(highestSettledSeq, mapped.sequence)
            translated = .applied(mapped, count: count)
        case .notSaved(let receipt, let problem):
            let mapped = mapIncomingEmailReceipt(receipt)
            pendingEmailSeqs.removeValue(forKey: receipt.sequence)
            highestSettledSeq = max(highestSettledSeq, mapped.sequence)
            translated = .notSaved(mapped, problem)
        case .refused(let receipt, let failure):
            let mapped = mapIncomingEmailReceipt(receipt)
            pendingEmailSeqs.removeValue(forKey: receipt.sequence)
            highestSettledSeq = max(highestSettledSeq, mapped.sequence)
            translated = .refused(mapped, failure)
        case .sendGone(let receipt):
            translated = .sendGone(mapIncomingEmailReceipt(receipt))
        default:
            translated = event
        }
        emit(translated)
    }

    private func emit(_ event: MailEvent) {
        for observer in eventObservers.values { observer(event) }
    }

    private func splitTargets(_ target: MailTarget) -> (email: MailTarget?, whatsApp: [MailConversationID]) {
        switch target {
        case .reading(let readings):
            let wa = readings.filter { $0.id.isWhatsApp }.map(\.id)
            let mail = readings.filter { !$0.id.isWhatsApp }
            return (mail.isEmpty ? nil : .reading(mail), wa)
        case .conversations(let ids):
            let wa = ids.filter { $0.isWhatsApp }
            let mail = ids.filter { !$0.isWhatsApp }
            return (mail.isEmpty ? nil : .conversations(mail), wa)
        case .message(let msg):
            if msg.account.hasPrefix(MailConversationID.whatsAppAccountPrefix) {
                return (nil, [])
            }
            return (.message(msg), [])
        case .scope:
            return (target, [])
        }
    }

    func noteAccessChanged() {
        if !isWhatsAppEnabled {
            searchTask?.cancel()
            searchTask = nil
            cachedSearchChats = []
            cachedSearchQuery = nil
        }
        republishAll(forcesStructureMerge: true)
    }

    private var isWhatsAppEnabled: Bool {
        whatsAppEnabled()
    }

    private var effectiveAccountScope: MessagesAccountScope {
        guard isWhatsAppEnabled else {
            return controller.accountScope == .whatsApp ? .all : controller.accountScope
        }
        return controller.accountScope
    }

    private var effectiveLane: MessagesInboxLane {
        isWhatsAppEnabled ? controller.lane : .main
    }

    private func applyWhatsAppOnly(_ change: MailChange, ids: [MailConversationID]) -> MailReceipt {
        let seq = allocateSequence()
        localOnlyReceipts.insert(seq)
        let receipt = MailReceipt(sequence: seq, count: ids.count)
        guard isWhatsAppEnabled else {
            highestSettledSeq = max(highestSettledSeq, seq)
            emit(.refused(receipt, .other))
            return receipt
        }
        let currentNow = clock()
        switch change {
        case .done:
            let records: [UndoRecord] = ids.compactMap { id in
                guard let jid = id.whatsAppChatJID else { return nil }
                localUnarchived.remove(jid)
                localArchived.insert(jid)
                return .archived(jid)
            }
            if whatsApp?.supportsUnarchive == true { localUndo[seq] = records }
            highestSettledSeq = max(highestSettledSeq, seq)
            republishAll(forcesStructureMerge: true)
            runWhatsAppMutations(receipt: receipt, rollback: { [weak self] in
                for jid in ids.compactMap(\.whatsAppChatJID) { self?.localArchived.remove(jid) }
                self?.localUndo.removeValue(forKey: seq)
            }) { feed in
                for jid in ids.compactMap(\.whatsAppChatJID) {
                    try await feed.setArchived(true, chatJID: jid)
                }
            }
            return receipt

        case .notDone:
            guard whatsApp?.supportsUnarchive != false else {
                highestSettledSeq = max(highestSettledSeq, seq)
                emit(.refused(receipt, .other))
                return receipt
            }
            for jid in ids.compactMap(\.whatsAppChatJID) {
                localArchived.remove(jid)
                localUnarchived.insert(jid)
            }
            highestSettledSeq = max(highestSettledSeq, seq)
            republishAll(forcesStructureMerge: true)
            runWhatsAppMutations(receipt: receipt, rollback: { [weak self] in
                for jid in ids.compactMap(\.whatsAppChatJID) { self?.localUnarchived.remove(jid) }
            }) { feed in
                for jid in ids.compactMap(\.whatsAppChatJID) {
                    try await feed.setArchived(false, chatJID: jid)
                }
            }
            return receipt

        case .read(let isRead):
            var records: [UndoRecord] = []
            var previousStates: [String: Bool] = [:]
            for id in ids {
                guard let jid = id.whatsAppChatJID else { continue }
                let prior = currentIsUnread(jid: jid)
                previousStates[jid] = prior
                localUnread[jid] = !isRead
                records.append(.readState(jid, previousUnread: prior))
            }
            localUndo[seq] = records
            highestSettledSeq = max(highestSettledSeq, seq)
            republishAll(forcesStructureMerge: true)
            runWhatsAppMutations(receipt: receipt, rollback: { [weak self] in
                for (jid, prior) in previousStates { self?.localUnread[jid] = prior }
                self?.localUndo.removeValue(forKey: seq)
            }) { feed in
                for jid in ids.compactMap(\.whatsAppChatJID) {
                    try await feed.setRead(isRead, chatJID: jid)
                }
            }
            return receipt

        case .snooze(let until, _):
            var records: [UndoRecord] = []
            for id in ids {
                let prior = controller.snoozedUntil(id, now: currentNow)
                records.append(.snoozed(id, previousUntil: prior))
                controller.snooze(id, until: until)
            }
            localUndo[seq] = records
            highestSettledSeq = max(highestSettledSeq, seq)
            emit(.applied(receipt, count: ids.count))
            return receipt

        case .unsnooze:
            var records: [UndoRecord] = []
            for id in ids {
                if let prior = controller.snoozedUntil(id, now: currentNow) {
                    records.append(.unsnoozed(id, previousUntil: prior))
                }
                controller.unsnooze(id)
            }
            localUndo[seq] = records
            highestSettledSeq = max(highestSettledSeq, seq)
            emit(.applied(receipt, count: ids.count))
            return receipt

        default:
            highestSettledSeq = max(highestSettledSeq, seq)
            emit(.refused(receipt, .other))
            return receipt
        }
    }

    private func runWhatsAppMutations(receipt: MailReceipt,
                                      rollback: @escaping @MainActor () -> Void,
                                      work: @escaping @MainActor (MessagesChatFeed) async throws -> Void) {
        guard let whatsApp else {
            emit(.applied(receipt, count: receipt.count ?? 1))
            return
        }
        Task { @MainActor [weak self] in
            do {
                try await work(whatsApp)
                self?.emit(.applied(receipt, count: receipt.count ?? 1))
            } catch {
                rollback()
                self?.republishAll()
                self?.emit(.notSaved(receipt, .unavailable))
            }
        }
    }

    private func undoWhatsApp(_ records: [UndoRecord]) -> MailReceipt {
        let seq = allocateSequence()
        let receipt = MailReceipt(sequence: seq, count: records.count)
        let currentNow = clock()
        var needsArchivedRevert: [(String, Bool)] = []
        var needsReadRevert: [(String, Bool)] = []

        for record in records {
            switch record {
            case .archived(let jid):
                guard whatsApp?.supportsUnarchive == true else {
                    return MailReceipt(sequence: 0, count: 0)
                }
                localArchived.remove(jid)
                localUnarchived.insert(jid)
                needsArchivedRevert.append((jid, false))
            case .readState(let jid, let previousUnread):
                localUnread[jid] = previousUnread
                needsReadRevert.append((jid, !previousUnread))
            case .snoozed(let id, let previousUntil):
                if let previousUntil, previousUntil > currentNow {
                    controller.snooze(id, until: previousUntil)
                } else {
                    controller.unsnooze(id)
                }
            case .unsnoozed(let id, let previousUntil):
                controller.snooze(id, until: previousUntil)
            }
        }

        highestSettledSeq = max(highestSettledSeq, seq)
        republishAll(forcesStructureMerge: true)

        if !needsArchivedRevert.isEmpty || !needsReadRevert.isEmpty, let whatsApp {
            Task { @MainActor [weak self] in
                do {
                    for (jid, archived) in needsArchivedRevert {
                        try await whatsApp.setArchived(archived, chatJID: jid)
                    }
                    for (jid, read) in needsReadRevert {
                        try await whatsApp.setRead(read, chatJID: jid)
                    }
                    self?.emit(.applied(receipt, count: records.count))
                } catch {
                    self?.emit(.notSaved(receipt, .unavailable))
                }
            }
        } else {
            emit(.applied(receipt, count: records.count))
        }
        return receipt
    }

    private func currentIsUnread(jid: String) -> Bool {
        if let override = localUnread[jid] { return override }
        return whatsApp?.chatSummaries.first(where: { $0.jid == jid })?.isUnread ?? false
    }

    private func reconcileLocalOverrides() {
        guard let whatsApp else { return }
        let byJID = Dictionary(whatsApp.chatSummaries.map { ($0.jid, $0) }, uniquingKeysWith: { first, _ in first })
        for jid in Array(localArchived) where byJID[jid]?.isArchived == true || byJID[jid] == nil {
            if byJID[jid]?.isArchived == true { localArchived.remove(jid) }
        }
        for jid in Array(localUnarchived) where byJID[jid]?.isArchived == false {
            localUnarchived.remove(jid)
        }
        for (jid, desiredUnread) in Array(localUnread) where byJID[jid]?.isUnread == desiredUnread {
            localUnread.removeValue(forKey: jid)
        }
    }

    private func isInboxPlace(_ place: MailPlace) -> Bool {
        switch place {
        case .mailbox(.inbox), .split: true
        default: false
        }
    }

    private func emailScope(for scope: MailScope) -> MailScope {
        guard isWhatsAppEnabled,
              isInboxPlace(scope.place),
              controller.inboxFilter.hidesReadMail(scopeHasUnread: scope.filters.contains(.unread)),
              !scope.filters.contains(.unread) else { return scope }
        var updated = scope
        updated.filters.insert(.unread)
        return updated
    }

    private func subscribeUpstream(for entry: ListSubscription) {
        entry.upstream?.cancel()
        entry.upstream = email.observeList(entry.upstreamScope, limit: entry.limit) { [weak self] snapshot in
            guard let self else { return }
            entry.lastEmail = snapshot
            let force = entry.needsStructureMerge
            entry.needsStructureMerge = false
            let merged = self.mergedSnapshot(snapshot, requestedScope: entry.scope, limit: entry.limit,
                                             forcesStructureMerge: force)
            entry.deliver(merged)
        }
    }

    private func republishAll(forcesStructureMerge: Bool = false) {
        for entry in Array(listSubscriptions.values) {
            let desired = emailScope(for: entry.scope)
            if desired != entry.upstreamScope {
                entry.upstreamScope = desired
                entry.lastEmail = nil
                entry.needsStructureMerge = true
                subscribeUpstream(for: entry)
            } else if let base = entry.lastEmail {
                entry.deliver(mergedSnapshot(base, requestedScope: entry.scope, limit: entry.limit,
                                             forcesStructureMerge: forcesStructureMerge))
            }
        }
        for entry in placesSubscriptions.values {
            guard let last = entry.last else { continue }
            entry.deliver(mergedPlaces(last))
        }
    }

    private func viewKey(for scope: MailScope) -> String {
        let sourceTag: String
        switch effectiveAccountScope {
        case .all:
            sourceTag = "all"
        case .email:
            sourceTag = "email:" + (controller.emailAccount?.lowercased() ?? "*")
        case .whatsApp:
            sourceTag = "wa"
        }
        switch scope.place {
        case .mailbox(.inbox), .split:
            guard isWhatsAppEnabled else {
                return effectiveLane.rawValue + "|" + sourceTag
            }
            let scopeUnread = scope.filters.contains(.unread)
            let um = controller.inboxFilter.hidesReadMail(scopeHasUnread: scopeUnread)
            let uw = controller.inboxFilter.hidesReadWhatsApp(scopeHasUnread: scopeUnread)
            let suffix = um && uw ? "|um+uw" : um ? "|um" : uw ? "|uw" : ""
            return effectiveLane.rawValue + "|" + sourceTag + suffix
        default:
            return sourceTag
        }
    }

    private func triggerWhatsAppSearch(query: String, limit: Int) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isWhatsAppEnabled, !trimmed.isEmpty, let whatsApp else {
            cachedSearchQuery = trimmed
            cachedSearchChats = []
            searchTask?.cancel()
            searchTask = nil
            return
        }
        if cachedSearchQuery == trimmed && searchTask != nil { return }
        cachedSearchQuery = trimmed
        searchTask?.cancel()
        searchTask = Task { @MainActor [weak self] in
            let hits = await whatsApp.searchChats(query: trimmed, limit: limit)
            guard !Task.isCancelled, let self, self.cachedSearchQuery == trimmed else { return }
            self.cachedSearchChats = hits
            self.republishAll()
        }
    }

    private func mergedPlaces(_ places: MailPlaces) -> MailPlaces {
        guard isWhatsAppEnabled, let whatsApp, whatsApp.isLinked, !whatsApp.chatSummaries.isEmpty else { return places }
        let currentNow = clock()
        let owner = whatsApp.ownerAccount ?? "mobile"
        let activeChats = whatsApp.chatSummaries.filter { summary in
            let id = MailConversationID.whatsApp(account: owner, chat: summary.jid)
            let isArchived = localArchived.contains(summary.jid) || (summary.isArchived && !localUnarchived.contains(summary.jid))
            return !isArchived && controller.snoozedUntil(id, now: currentNow) == nil
        }
        let unreadWA = activeChats.filter { effectiveUnread($0) }.count
        var next = places
        if var inboxCount = next.mailboxCounts[.inbox] {
            inboxCount.unread.value += unreadWA
            inboxCount.total.value += activeChats.count
            next.mailboxCounts[.inbox] = inboxCount
        }
        return next
    }

    private func mergedSnapshot(_ base: MailListSnapshot, requestedScope: MailScope, limit: Int,
                                forcesStructureMerge: Bool = false) -> MailListSnapshot {
        for (emailSeq, compositeSeq) in Array(pendingEmailSeqs) where emailSeq <= base.appliedThrough {
            pendingEmailSeqs.removeValue(forKey: emailSeq)
            highestSettledSeq = max(highestSettledSeq, compositeSeq)
        }
        var snapshot = base
        snapshot.scope = requestedScope
        snapshot.appliedThrough = max(base.appliedThrough, highestSettledSeq)
        snapshot.viewKey = viewKey(for: requestedScope)
        snapshot.forcesStructureMerge = forcesStructureMerge ? true : nil

        let currentNow = clock()
        let lane = effectiveLane
        let accountScope = effectiveAccountScope
        let scope = requestedScope

        switch scope.place {
        case .mailbox(.inbox), .split:
            let emailRows: [MailRow]
            if accountScope == .whatsApp {
                emailRows = []
            } else {
                emailRows = base.rows.filter { row in
                    if let specific = controller.emailAccount,
                       row.id.account.lowercased() != specific.lowercased() {
                        return false
                    }
                    return controller.includes(row.id, in: lane, now: currentNow)
                }
            }
            let waRows = activeWhatsAppRows(for: scope, lane: lane, now: currentNow)
            if accountScope == .email && controller.emailAccount == nil && lane == .main && waRows.isEmpty && base.rows.count == emailRows.count {
                snapshot.rows = emailRows
                return snapshot
            }
            var combined = (emailRows + waRows).sorted {
                if $0.key != $1.key { return $0.key > $1.key }
                return $0.id.text < $1.id.text
            }
            let targetLimit = max(limit, combined.count == 0 ? 0 : limit)
            let truncated = targetLimit > 0 && combined.count > targetLimit
            if truncated { combined = Array(combined.prefix(targetLimit)) }
            snapshot.rows = combined
            snapshot.hasMore = base.hasMore || truncated
            if accountScope == .whatsApp {
                snapshot.total = MailCount(value: waRows.count, isAtLeast: false)
            } else if lane == .secondary || controller.emailAccount != nil {
                snapshot.total = MailCount(value: emailRows.count + waRows.count, isAtLeast: base.hasMore)
            } else {
                snapshot.total = MailCount(value: base.total.value + waRows.count, isAtLeast: base.total.isAtLeast)
            }
            return snapshot

        case .mailbox(.snoozed):
            let emailRows = accountScope == .whatsApp ? [] : filterEmailAccount(base.rows)
            let waRows = snoozedWhatsAppRows(now: currentNow)
            let combined = (emailRows + waRows).sorted {
                if $0.key != $1.key { return $0.key > $1.key }
                return $0.id.text < $1.id.text
            }
            snapshot.rows = targetSlice(combined, limit: limit)
            snapshot.total = MailCount(value: combined.count, isAtLeast: false)
            return snapshot

        case .mailbox(.drafts):
            let emailRows = accountScope == .whatsApp ? [] : filterEmailAccount(base.rows)
            let waRows = draftWhatsAppRows()
            let combined = (emailRows + waRows).sorted {
                if $0.key != $1.key { return $0.key > $1.key }
                return $0.id.text < $1.id.text
            }
            snapshot.rows = targetSlice(combined, limit: limit)
            snapshot.total = MailCount(value: combined.count, isAtLeast: false)
            return snapshot

        case .search(let query):
            let emailRows = accountScope == .whatsApp ? [] : filterEmailAccount(base.rows)
            let waRows = searchWhatsAppRows(query: query)
            let combined = (emailRows + waRows).sorted {
                if $0.key != $1.key { return $0.key > $1.key }
                return $0.id.text < $1.id.text
            }
            snapshot.rows = targetSlice(combined, limit: limit)
            snapshot.total = MailCount(value: combined.count, isAtLeast: base.total.isAtLeast)
            return snapshot

        default:
            if accountScope == .whatsApp {
                snapshot.rows = []
                snapshot.total = MailCount(value: 0, isAtLeast: false)
                snapshot.hasMore = false
            } else if controller.emailAccount != nil {
                let filtered = filterEmailAccount(base.rows)
                snapshot.rows = filtered
                snapshot.total = MailCount(value: filtered.count, isAtLeast: base.total.isAtLeast)
            }
            return snapshot
        }
    }

    private func filterEmailAccount(_ rows: [MailRow]) -> [MailRow] {
        guard let specific = controller.emailAccount else { return rows }
        return rows.filter { $0.id.account.lowercased() == specific.lowercased() }
    }

    private func targetSlice(_ rows: [MailRow], limit: Int) -> [MailRow] {
        guard limit > 0, rows.count > limit else { return rows }
        return Array(rows.prefix(limit))
    }

    private func effectiveUnread(_ chat: MessagesChatSummary) -> Bool {
        localUnread[chat.jid] ?? chat.isUnread
    }

    private func effectiveArchived(_ chat: MessagesChatSummary) -> Bool {
        if localArchived.contains(chat.jid) { return true }
        if localUnarchived.contains(chat.jid) { return false }
        return chat.isArchived
    }

    private func activeWhatsAppRows(for scope: MailScope, lane: MessagesInboxLane, now: Date) -> [MailRow] {
        guard isWhatsAppEnabled,
              effectiveAccountScope != .email,
              let whatsApp,
              !scope.filters.contains(.starred),
              !scope.filters.contains(.important),
              !scope.filters.contains(.noReply) else { return [] }
        let owner = whatsApp.ownerAccount ?? "mobile"
        let unreadOnly = controller.inboxFilter.hidesReadWhatsApp(scopeHasUnread: scope.filters.contains(.unread))
        let pool: [MessagesChatSummary]
        if unreadOnly, let explicitUnread = whatsApp.unreadChatSummaries {
            let baseByJID = Dictionary(whatsApp.chatSummaries.map { ($0.jid, $0) }, uniquingKeysWith: { first, _ in first })
            var merged: [String: MessagesChatSummary] = [:]
            for chat in explicitUnread { merged[chat.jid] = chat }
            for (jid, overrideUnread) in localUnread where overrideUnread {
                if let existing = baseByJID[jid] { merged[jid] = existing }
            }
            pool = Array(merged.values)
        } else {
            pool = whatsApp.chatSummaries
        }
        return pool.compactMap { chat in
            guard !effectiveArchived(chat) else { return nil }
            let unread = effectiveUnread(chat)
            if unreadOnly && !unread { return nil }
            let id = MailConversationID.whatsApp(account: owner, chat: chat.jid)
            guard controller.includes(id, in: lane, now: now) else { return nil }
            return makeRow(from: chat, owner: owner, isUnread: unread, reason: nil)
        }
    }

    private func snoozedWhatsAppRows(now: Date) -> [MailRow] {
        guard isWhatsAppEnabled, effectiveAccountScope != .email, let whatsApp else { return [] }
        let owner = whatsApp.ownerAccount ?? "mobile"
        let chatsByJID = Dictionary(whatsApp.chatSummaries.map { ($0.jid, $0) }, uniquingKeysWith: { first, _ in first })
        guard let snoozed = controller.routing.snoozed else { return [] }
        return snoozed.compactMap { key, until in
            guard until > now, case .whatsApp(let account, let jid) = key else { return nil }
            let resolvedOwner = account.isEmpty ? owner : account
            guard resolvedOwner == owner else { return nil }
            if let chat = chatsByJID[jid] {
                return makeRow(from: chat, owner: resolvedOwner, isUnread: effectiveUnread(chat),
                               reason: .snoozed(until: until, ifNoReply: false))
            }
            let placeholder = MessagesChatSummary(jid: jid, title: jid, preview: "", lastDate: until,
                                                  isUnread: false, isArchived: false, isGroup: jid.hasSuffix("@g.us"), isDraft: false)
            return makeRow(from: placeholder, owner: resolvedOwner, isUnread: false,
                           reason: .snoozed(until: until, ifNoReply: false))
        }
    }

    private func draftWhatsAppRows() -> [MailRow] {
        guard isWhatsAppEnabled, effectiveAccountScope != .email, let whatsApp else { return [] }
        let owner = whatsApp.ownerAccount ?? "mobile"
        return whatsApp.draftChatSummaries.map { chat in
            makeRow(from: chat, owner: owner, isUnread: false, reason: .draft(firstLine: chat.preview))
        }
    }

    private func searchWhatsAppRows(query: String) -> [MailRow] {
        guard isWhatsAppEnabled, effectiveAccountScope != .email, let whatsApp else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let owner = whatsApp.ownerAccount ?? "mobile"
        var combined: [String: MessagesChatSummary] = [:]
        for chat in whatsApp.chatSummaries where chat.title.localizedCaseInsensitiveContains(trimmed)
            || chat.preview.localizedCaseInsensitiveContains(trimmed) {
            combined[chat.jid] = chat
        }
        if cachedSearchQuery == trimmed {
            for chat in cachedSearchChats {
                combined[chat.jid] = chat
            }
        }
        return combined.values.map { chat in
            makeRow(from: chat, owner: owner, isUnread: effectiveUnread(chat), reason: nil)
        }
    }

    private func makeRow(from chat: MessagesChatSummary, owner: String, isUnread: Bool, reason: MailRowReason?) -> MailRow {
        let id = MailConversationID.whatsApp(account: owner, chat: chat.jid)
        let scaled = Int64((chat.lastDate.timeIntervalSince1970 * Double(sortKeyScale)).rounded())
        let key = MailOrderKey(group: 0, sortKey: scaled, tie: Self.stableTie(chat.jid))
        let person = MailPerson(name: chat.title, address: chat.jid, isMe: false, isKnown: true, fromTheirMail: false)
        return MailRow(
            id: id,
            key: key,
            date: chat.lastDate,
            people: [person],
            peopleTotal: 1,
            messageCount: 1,
            subject: chat.title,
            snippet: chat.preview,
            isUnread: isUnread,
            isStarred: false,
            isImportant: false,
            hasAttachment: false,
            isInvitation: false,
            inInbox: !effectiveArchived(chat),
            isMuted: false,
            hasPendingChange: false,
            fromGmailSearch: false,
            labels: [],
            reason: reason,
            isOnDevice: true,
            actionBoundary: nil
        )
    }

    private static func stableTie(_ value: String) -> Int64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return Int64(bitPattern: hash)
    }
}

extension MailTarget {
    var containsWhatsApp: Bool {
        switch self {
        case .conversations(let ids):
            return ids.contains(where: \.isWhatsApp)
        case .reading(let rows):
            return rows.contains(where: \.id.isWhatsApp)
        case .message(let id):
            return id.account.hasPrefix(MailConversationID.whatsAppAccountPrefix)
        case .scope:
            return false
        }
    }
}
#endif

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
    var unreadCount: Int? = nil
    var draftPreview: String? = nil
}

@MainActor
protocol MessagesChatFeed: AnyObject {
    var isLinked: Bool { get }
    var ownerAccount: String? { get }
    var supportsUnarchive: Bool { get }
    var hasMoreChats: Bool { get }
    var hasMoreUnreadChats: Bool { get }
    func requestMoreChats(limit: Int, unreadOnly: Bool)
    var chatSummaries: [MessagesChatSummary] { get }
    var unreadChatSummaries: [MessagesChatSummary]? { get }
    var draftChatSummaries: [MessagesChatSummary] { get }
    var chatsChanged: AnyPublisher<Void, Never> { get }
    func setArchived(_ archived: Bool, chatJID: String) async throws
    func setRead(_ isRead: Bool, chatJID: String) async throws
    func searchChats(query: String, limit: Int) async -> [MessagesChatSummary]
}

extension MessagesChatFeed {
    var hasMoreChats: Bool { false }
    var hasMoreUnreadChats: Bool { false }
    func requestMoreChats(limit: Int, unreadOnly: Bool) {}
}

struct MessagesAccountSelection: Equatable {
    let scope: MessagesAccountScope
    let account: String?

    init(_ scope: MessagesAccountScope, account: String? = nil) {
        self.scope = scope
        self.account = scope == .email ? account : nil
    }

    func localMailSearch(_ expression: String) -> MailScope? {
        guard scope != .whatsApp else { return nil }
        return MailScope(place: .search(expression), account: account, localSearchOnly: true)
    }

    @MainActor var folders: [MessagesFolder] {
        MailPlacesModel.all.flatMap { place -> [MessagesFolder] in
            switch place.mailbox {
            case .inbox: return [.mailbox(.inbox), .secondary]
            case .drafts, .snoozed: return [.mailbox(place.mailbox)]
            case .all:
                switch scope {
                case .all: return [.history, .mailbox(.all)]
                case .email: return [.mailbox(.all)]
                case .whatsApp: return [.history]
                }
            default: return scope == .whatsApp ? [] : [.mailbox(place.mailbox)]
            }
        }
    }

    var symbol: String {
        switch scope {
        case .all: "tray.2"
        case .email: account == nil ? "envelope" : "person.crop.circle"
        case .whatsApp: "bubble.left.and.bubble.right"
        }
    }

    @MainActor func destination(from current: MailScope) -> MailScope {
        if case .search(let query) = current.place { return MailScope(place: .search(query)) }
        guard let folder = MessagesFolder(current, lane: .main), folders.contains(folder) else {
            return MailScope(place: .mailbox(.inbox))
        }
        var destination = folder.destination
        if destination.mailbox == .inbox { destination.filters = current.filters }
        return destination
    }
}

enum MessagesFolder: Hashable {
    case mailbox(MailMailbox), secondary, history

    init?(_ scope: MailScope, lane: MessagesInboxLane) {
        guard let mailbox = scope.mailbox else { return nil }
        if mailbox == .inbox && lane == .secondary { self = .secondary }
        else if mailbox == .all && scope.includesChatHistory == true { self = .history }
        else { self = .mailbox(mailbox) }
    }

    var identifier: String {
        switch self {
        case .secondary: "secondary"
        case .history: "history"
        case .mailbox(let mailbox): mailbox.rawValue
        }
    }

    var destination: MailScope {
        switch self {
        case .secondary: MailScope(place: .mailbox(.inbox))
        case .history: MailScope(place: .mailbox(.all), includesChatHistory: true)
        case .mailbox(let mailbox): MailScope(place: .mailbox(mailbox))
        }
    }

    @MainActor func title(for account: MessagesAccountScope) -> String {
        switch self {
        case .secondary: "Secondary"
        case .history: account == .whatsApp ? "All chats" : "All messages"
        case .mailbox: MailPlacesModel.title(of: destination)
        }
    }

    @MainActor var symbol: String {
        switch self {
        case .secondary: "tray.2"
        case .history: "bubble.left.and.bubble.right"
        case .mailbox(let mailbox): MailPlacesModel.all.first { $0.mailbox == mailbox }?.symbol ?? "folder"
        }
    }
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

    @Published var selection = MessagesAccountSelection(.all) {
        didSet {
            if selection != oldValue { changeSubject.send() }
        }
    }

    var accountScope: MessagesAccountScope {
        get { selection.scope }
        set { selection = MessagesAccountSelection(newValue, account: emailAccount) }
    }

    var emailAccount: String? {
        get { selection.account }
        set { selection = MessagesAccountSelection(.email, account: newValue) }
    }

    @Published private(set) var inboxFilter: MessagesInboxFilter {
        didSet {
            if inboxFilter != oldValue { changeSubject.send() }
        }
    }

    @Published private(set) var savedFilter: MessagesInboxFilter {
        didSet {
            if let defaults, let data = try? JSONEncoder().encode(savedFilter) {
                defaults.set(data, forKey: Self.filterKey)
            }
        }
    }

    func filter(for scope: MailScope) -> MessagesInboxFilter {
        guard lane.supportsFocus(in: scope) else { return MessagesInboxFilter(isEnabled: false) }
        var visible = inboxFilter
        if accountScope == .whatsApp { visible.unreadMail = false }
        if accountScope == .email { visible.unreadWhatsApp = false }
        return visible
    }

    var hasOverrides: Bool {
        (accountScope != .whatsApp && inboxFilter.unreadMail != savedFilter.unreadMail) ||
        (accountScope != .email && inboxFilter.unreadWhatsApp != savedFilter.unreadWhatsApp)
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
            loadedFilter = MessagesInboxFilter(isEnabled: true)
        }
        self.lane = initialLane
        self.routing = loadedRouting
        self.savedFilter = loadedFilter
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
        savedFilter.isEnabled = enabled
        inboxFilter = savedFilter
    }

    func setFilterUnreadMail(_ unreadOnly: Bool) {
        var next = inboxFilter
        next.unreadMail = unreadOnly
        next.isEnabled = true
        inboxFilter = next
    }

    func setFilterUnreadWhatsApp(_ unreadOnly: Bool) {
        var next = inboxFilter
        next.unreadWhatsApp = unreadOnly
        next.isEnabled = true
        inboxFilter = next
    }

    func saveFilter() {
        var next = savedFilter
        next.isEnabled = inboxFilter.isEnabled
        if accountScope != .whatsApp { next.unreadMail = inboxFilter.unreadMail }
        if accountScope != .email { next.unreadWhatsApp = inboxFilter.unreadWhatsApp }
        savedFilter = next
    }

    func restoreFilter() {
        var next = inboxFilter
        if accountScope != .whatsApp { next.unreadMail = savedFilter.unreadMail }
        if accountScope != .email { next.unreadWhatsApp = savedFilter.unreadWhatsApp }
        inboxFilter = next
    }

    func resetFilter() {
        savedFilter = MessagesInboxFilter(isEnabled: true)
        inboxFilter = savedFilter
    }

    func snooze(_ id: MailConversationID, until date: Date) {
        var next = routing
        next.snooze(id.messagesConversationKey, until: date)
        routing = next
    }

    func unsnooze(_ id: MailConversationID) {
        var next = routing
        next.unsnooze(id.messagesConversationKey)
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
        case archived(String, restore: Bool)
        case readState(String, previousUnread: Bool)
        case snoozed(MailConversationID, previousUntil: Date?)
        case unsnoozed(MailConversationID, previousUntil: Date)
    }

    private final class ListSubscription {
        var scope: MailScope
        var upstreamScope: MailScope
        var limit: Int
        var lastEmail: MailListSnapshot?
        var hasExtraPages = false
        var continuation: MailObservation?
        var revision = 0
        var search: Search?
        var searchTask: Task<Void, Never>?
        var hits: [MessagesChatSummary] = []

        func resetPages() {
            revision += 1
            continuation?.cancel()
            continuation = nil
        }

        func cancel() {
            resetPages()
            upstream?.cancel()
            searchTask?.cancel()
        }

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
    private var draftCompositeSeqs: Set<UInt64> = []
    private var pendingDiscards: Set<UInt64> = []
    private var confirmedDiscards: Set<UInt64> = []
    private var discardHistory: [UInt64] = []
    private var emailToComposite: [UInt64: UInt64] = [:]
    private var compositeToEmail: [UInt64: MailReceipt] = [:]
    private struct Batch {
        var emailCount: Int
        var chatCount: Int
        var count: Int { emailCount + chatCount }
    }

    private var batches: [UInt64: Batch] = [:]
    private var bufferedEvents: [MailEvent]?
    private var emailListReceipts: [UInt64: UInt64] = [:]
    private var localUndo: [UInt64: [UndoRecord]] = [:]

    private struct PendingChatOverride<Value: Equatable> {
        var value: Value
        var generation: UInt64
        var settled: Bool
    }

    private var mutationTail: Task<Void, Never>?
    private var archiveOverrides: [String: PendingChatOverride<Bool>] = [:]
    private var unreadOverrides: [String: PendingChatOverride<Bool>] = [:]
    private struct Search: Equatable {
        let owner: String?
        let query: String
        let limit: Int
    }

    private var currentOwner: String?

    init(email: MailSource,
         controller: MessagesInboxController,
         whatsApp: MessagesChatFeed? = nil,
         whatsAppEnabled: @escaping () -> Bool = { true },
         sortKeyScale: Int64 = 1_000,
         now: @escaping () -> Date = { Date() }) {
        self.email = email
        self.controller = controller
        self.whatsApp = whatsApp
        self.currentOwner = whatsApp?.ownerAccount
        self.whatsAppEnabled = whatsAppEnabled
        self.sortKeyScale = sortKeyScale
        self.clock = now

        emailEventsObservation = email.observeEvents { [weak self] event in
            self?.forwardEmailEvent(event)
        }
        controller.changes.sink { [weak self] in
            self?.republishAll(forcesStructureMerge: true)
        }.store(in: &cancellables)
        whatsApp?.chatsChanged.sink { [weak self, weak whatsApp] in
            guard let self else { return }
            if currentOwner != whatsApp?.ownerAccount {
                currentOwner = whatsApp?.ownerAccount
                localUndo.removeAll()
                archiveOverrides.removeAll()
                unreadOverrides.removeAll()
            }
            reconcileLocalOverrides()
            republishAll(forcesStructureMerge: false)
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
        if scope.localSearchOnly == true { return email.cachedFirstPage(scope).map(translatedList) }
        guard let base = email.cachedFirstPage(emailScope(for: scope)) else { return nil }
        return mergedSnapshot(base, requestedScope: scope, limit: MailTuning.firstPageRows,
                              checkingChats: chatSearch(in: scope, limit: MailTuning.firstPageRows) != nil)
    }

    func observeList(_ scope: MailScope, limit: Int,
                     _ onChange: @escaping @MainActor (MailListSnapshot) -> Void) -> MailObservation {
        if scope.localSearchOnly == true {
            return email.observeList(scope, limit: limit) { [weak self] snapshot in
                if let self { onChange(self.translatedList(snapshot)) }
            }
        }
        let token = UUID()
        let entry = ListSubscription(scope: scope, upstreamScope: emailScope(for: scope), limit: limit, deliver: onChange)
        listSubscriptions[token] = entry
        updateSearch(for: entry)
        subscribeUpstream(for: entry)
        return MailObservation { [weak self] in
            guard let self else { return }
            self.listSubscriptions.removeValue(forKey: token)?.cancel()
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
        guard let emailTarget = split.email else {
            guard !split.whatsApp.isEmpty else { return MailReceipt(sequence: 0, count: 0) }
            return applyWhatsAppOnly(change, ids: split.whatsApp, sequence: allocateSequence())
        }
        bufferedEvents = []
        defer { flushEmailEvents() }
        let mail = mapOutgoingEmailReceipt(email.apply(change, to: emailTarget), tracksListSnapshot: true)
        guard !split.whatsApp.isEmpty else { return mail }
        let sequence = mail.sequence == 0 ? allocateSequence() : mail.sequence
        let batch = Batch(emailCount: mail.count ?? 0, chatCount: split.whatsApp.count)
        batches[sequence] = batch
        _ = applyWhatsAppOnly(change, ids: split.whatsApp, sequence: sequence)
        return MailReceipt(sequence: sequence, count: batch.count)
    }

    @discardableResult
    func undo(_ receipt: MailReceipt) -> MailReceipt {
        let seq = receipt.sequence
        let batch = batches[seq]
        var answer = MailReceipt(sequence: 0, count: 0)
        bufferedEvents = []
        defer { flushEmailEvents() }
        if let raw = compositeToEmail[seq], batch?.emailCount != 0 {
            answer = mapOutgoingEmailReceipt(email.undo(raw), tracksListSnapshot: !draftCompositeSeqs.contains(seq))
        }
        guard let records = localUndo.removeValue(forKey: seq), !records.isEmpty else {
            answer.restoresMailOnly = batch != nil
            return answer
        }
        let sequence = answer.sequence == 0 ? allocateSequence() : answer.sequence
        if answer.sequence != 0 {
            batches[sequence] = Batch(emailCount: answer.count ?? 0, chatCount: records.count)
        }
        let local = undoWhatsApp(records, sequence: sequence)
        guard local.sequence != 0 else { return answer }
        return MailReceipt(sequence: sequence, count: (answer.count ?? 0) + records.count)
    }

    private func flushEmailEvents() {
        let events = bufferedEvents ?? []
        bufferedEvents = nil
        for event in events { forwardEmailEvent(event) }
    }

    func retry(_ receipt: MailReceipt) {
        if let raw = compositeToEmail[receipt.sequence] { email.retry(raw) }
    }

    func discard(_ receipt: MailReceipt) {
        if let raw = compositeToEmail[receipt.sequence] { email.discard(raw) }
    }

    func newDraft(_ kind: MailDraftKind) async -> MailDraft { await email.newDraft(kind) }
    func freshDraft(_ kind: MailDraftKind) async -> MailDraft? { await email.freshDraft(kind) }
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
    func makeEditable(_ draft: MailDraftID) async -> MailDraft? { await email.makeEditable(draft) }
    func quoteAsText(in draft: MailDraftID) async -> MailDraft? { await email.quoteAsText(in: draft) }
    func changeIdentity(of draft: MailDraftID, to address: String) async -> MailDraft? {
        await email.changeIdentity(of: draft, to: address)
    }
    func resource(_ url: URL, forDraft draft: MailDraftID, presentation: MailPresentation) async -> MailResource? {
        await email.resource(url, forDraft: draft, presentation: presentation)
    }
    @discardableResult func discard(_ request: MailDraftDiscard) -> MailReceipt {
        bufferedEvents = []
        defer { flushEmailEvents() }
        let receipt = mapOutgoingEmailReceipt(email.discard(request))
        if receipt.sequence > 0, receipt.count == nil { pendingDiscards.insert(receipt.sequence) }
        return receipt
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
    func refreshNow() async -> Bool { await email.refreshNow() }
    func askGmail(_ scope: MailScope) { email.askGmail(emailScope(for: scope)) }
    func wants(_ ids: [MailConversationID]) {
        let filtered = ids.filter { !$0.isWhatsApp }
        if !filtered.isEmpty { email.wants(filtered) }
    }
    func onScreen(_ ids: [MailConversationID]) {
        let filtered = ids.filter { !$0.isWhatsApp }
        email.onScreen(filtered)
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
        let retention = UInt64(MailUndoStack.depth * 2)
        if current > retention {
            let expired = current - retention
            batches[expired] = nil
            localUndo[expired] = nil
            if !pendingDiscards.contains(expired), !confirmedDiscards.contains(expired) {
                forgetEmailReceipt(expired)
            }
        }
        return current
    }

    private func forgetEmailReceipt(_ sequence: UInt64) {
        draftCompositeSeqs.remove(sequence)
        if let raw = compositeToEmail.removeValue(forKey: sequence) {
            emailToComposite[raw.sequence] = nil
            emailListReceipts[raw.sequence] = nil
        }
    }

    private func mapOutgoingEmailReceipt(_ raw: MailReceipt, tracksListSnapshot: Bool = false) -> MailReceipt {
        guard raw.sequence > 0 else { return raw }
        let composite = allocateSequence()
        emailToComposite[raw.sequence] = composite
        compositeToEmail[composite] = raw
        if tracksListSnapshot {
            emailListReceipts[raw.sequence] = composite
        } else {
            draftCompositeSeqs.insert(composite)
        }
        return MailReceipt(sequence: composite, count: raw.count)
    }

    private func mapIncomingEmailReceipt(_ raw: MailReceipt) -> MailReceipt {
        if let mapped = emailToComposite[raw.sequence] {
            if pendingDiscards.remove(mapped) != nil {
                confirmedDiscards.insert(mapped)
                discardHistory.append(mapped)
                if discardHistory.count > MailUndoStack.depth * 2 {
                    let expired = discardHistory.removeFirst()
                    confirmedDiscards.remove(expired)
                    if expired + UInt64(MailUndoStack.depth * 2) < nextSeq { forgetEmailReceipt(expired) }
                }
            }
            return MailReceipt(sequence: mapped, count: raw.count)
        }
        return mapOutgoingEmailReceipt(raw)
    }

    private func forwardEmailEvent(_ event: MailEvent) {
        if bufferedEvents != nil {
            bufferedEvents?.append(event)
            return
        }
        let translated: MailEvent
        switch event {
        case .applied(let receipt, let count):
            translated = .applied(mapIncomingEmailReceipt(receipt), count: count)
        case .notSaved(let receipt, let problem):
            translated = .notSaved(mapIncomingEmailReceipt(receipt), problem)
        case .refused(let receipt, let failure):
            translated = .refused(mapIncomingEmailReceipt(receipt), failure)
        case .sendGone(let receipt):
            translated = .sendGone(mapIncomingEmailReceipt(receipt))
        default:
            translated = event
        }
        emit(translated, fromEmail: true)
    }

    private func emit(_ event: MailEvent, fromEmail: Bool = false) {
        let outgoing: MailEvent
        switch event {
        case .applied(let receipt, let count):
            if var batch = batches[receipt.sequence] {
                if fromEmail { batch.emailCount = count } else { batch.chatCount = count }
                batches[receipt.sequence] = batch
                outgoing = .applied(receipt, count: batch.count)
            } else { outgoing = event }
        case .notSaved(let receipt, _), .refused(let receipt, _):
            if var batch = batches[receipt.sequence] {
                if fromEmail { batch.emailCount = 0 } else { batch.chatCount = 0 }
                batches[receipt.sequence] = batch
                outgoing = .batchFailure(receipt, failedMail: fromEmail, remaining: batch.count)
            } else { outgoing = event }
        default: outgoing = event
        }
        for observer in Array(eventObservers.values) { observer(outgoing) }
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
        case .scope(let scope, let from):
            guard scope.localSearchOnly != true else { return (target, []) }
            guard effectiveAccountScope != .whatsApp else { return (nil, []) }
            return (.scope(emailScope(for: scope), from: from), [])
        }
    }

    func noteAccessChanged() {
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

    private func applyWhatsAppOnly(_ change: MailChange, ids: [MailConversationID], sequence seq: UInt64) -> MailReceipt {
        let receipt = MailReceipt(sequence: seq, count: ids.count)
        guard isWhatsAppEnabled, ids.allSatisfy({ $0.whatsAppOwner == (whatsApp?.ownerAccount ?? "mobile") }) else {
            highestSettledSeq = max(highestSettledSeq, seq)
            emit(.refused(receipt, .other))
            return receipt
        }
        let currentNow = clock()
        switch change {
        case .done, .notDone:
            let archived = change == .done
            let reversible = whatsApp?.supportsUnarchive == true
            guard archived || reversible else {
                highestSettledSeq = max(highestSettledSeq, seq)
                emit(.refused(receipt, .other))
                return receipt
            }
            let chats = ids.compactMap(\.whatsAppChatJID)
            if reversible {
                localUndo[seq] = chats.map { .archived($0, restore: !archived) }
            }
            changeArchive(chats, archived: archived, receipt: receipt)
            return receipt

        case .read(let isRead):
            var records: [UndoRecord] = []
            var previousStates: [String: Bool] = [:]
            for id in ids {
                guard let jid = id.whatsAppChatJID else { continue }
                let prior = currentIsUnread(jid: jid)
                previousStates[jid] = prior
                unreadOverrides[jid] = PendingChatOverride(value: !isRead, generation: seq, settled: false)
                records.append(.readState(jid, previousUnread: prior))
            }
            localUndo[seq] = records
            highestSettledSeq = max(highestSettledSeq, seq)
            republishAll(forcesStructureMerge: true)
            runWhatsAppMutations(receipt: receipt, onSuccess: { [weak self] in
                guard let self else { return }
                for jid in ids.compactMap(\.whatsAppChatJID) where self.unreadOverrides[jid]?.generation == seq {
                    self.unreadOverrides[jid]?.settled = true
                }
            }, rollback: { [weak self] in
                guard let self else { return }
                let byJID = Dictionary(self.whatsApp?.chatSummaries.map { ($0.jid, $0) } ?? [], uniquingKeysWith: { first, _ in first })
                for (jid, prior) in previousStates where self.unreadOverrides[jid]?.generation == seq {
                    if byJID[jid]?.isUnread == prior {
                        self.unreadOverrides.removeValue(forKey: jid)
                    } else {
                        self.unreadOverrides[jid] = PendingChatOverride(value: prior, generation: seq, settled: true)
                    }
                }
                self.localUndo.removeValue(forKey: seq)
            }) { feed, owner in
                for jid in ids.compactMap(\.whatsAppChatJID) {
                    guard owner == feed.ownerAccount else { throw CancellationError() }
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

    private func changeArchive(_ chats: [String], archived: Bool, receipt: MailReceipt) {
        for jid in chats {
            archiveOverrides[jid] = PendingChatOverride(value: archived, generation: receipt.sequence, settled: false)
        }
        highestSettledSeq = max(highestSettledSeq, receipt.sequence)
        republishAll(forcesStructureMerge: true)
        runWhatsAppMutations(receipt: receipt, onSuccess: { [weak self] in
            guard let self else { return }
            for jid in chats where self.archiveOverrides[jid]?.generation == receipt.sequence {
                self.archiveOverrides[jid]?.settled = true
            }
        }, rollback: { [weak self] in
            guard let self else { return }
            for jid in chats where self.archiveOverrides[jid]?.generation == receipt.sequence {
                self.archiveOverrides.removeValue(forKey: jid)
            }
            self.localUndo.removeValue(forKey: receipt.sequence)
        }) { feed, owner in
            for jid in chats {
                guard owner == feed.ownerAccount else { throw CancellationError() }
                try await feed.setArchived(archived, chatJID: jid)
            }
        }
    }

    private func runWhatsAppMutations(receipt: MailReceipt,
                                      onSuccess: @escaping @MainActor () -> Void,
                                      rollback: @escaping @MainActor () -> Void,
                                      work: @escaping @MainActor (MessagesChatFeed, String?) async throws -> Void) {
        guard let whatsApp else {
            rollback()
            republishAll(forcesStructureMerge: true)
            emit(.notSaved(receipt, .unavailable))
            return
        }
        let owner = whatsApp.ownerAccount
        let previous = mutationTail
        mutationTail = Task { @MainActor [weak self] in
            await previous?.value
            do {
                try await work(whatsApp, owner)
                if owner == whatsApp.ownerAccount {
                    onSuccess()
                    self?.reconcileLocalOverrides()
                    self?.republishAll(forcesStructureMerge: true)
                }
                self?.emit(.applied(receipt, count: receipt.count ?? 1))
            } catch {
                if owner == whatsApp.ownerAccount { rollback() }
                self?.republishAll(forcesStructureMerge: true)
                self?.emit(.notSaved(receipt, .unavailable))
            }
        }
    }

    private func undoWhatsApp(_ records: [UndoRecord], sequence seq: UInt64) -> MailReceipt {
        let receipt = MailReceipt(sequence: seq, count: records.count)
        let currentNow = clock()
        if case .archived(_, let restore) = records.first {
            guard whatsApp?.supportsUnarchive == true else { return MailReceipt(sequence: 0, count: 0) }
            let chats = records.compactMap { record -> String? in
                guard case .archived(let jid, _) = record else { return nil }
                return jid
            }
            changeArchive(chats, archived: restore, receipt: receipt)
            return receipt
        }
        var needsReadRevert: [(String, Bool)] = []

        for record in records {
            switch record {
            case .archived: break
            case .readState(let jid, let previousUnread):
                unreadOverrides[jid] = PendingChatOverride(value: previousUnread, generation: seq, settled: false)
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

        if !needsReadRevert.isEmpty {
            runWhatsAppMutations(receipt: receipt, onSuccess: { [weak self] in
                guard let self else { return }
                for (jid, _) in needsReadRevert where self.unreadOverrides[jid]?.generation == seq {
                    self.unreadOverrides[jid]?.settled = true
                }
            }, rollback: { [weak self] in
                guard let self else { return }
                let byJID = Dictionary(self.whatsApp?.chatSummaries.map { ($0.jid, $0) } ?? [], uniquingKeysWith: { first, _ in first })
                for (jid, read) in needsReadRevert where self.unreadOverrides[jid]?.generation == seq {
                    let priorUnread = read
                    if byJID[jid]?.isUnread == priorUnread {
                        self.unreadOverrides.removeValue(forKey: jid)
                    } else {
                        self.unreadOverrides[jid] = PendingChatOverride(value: priorUnread, generation: seq, settled: true)
                    }
                }
            }) { feed, owner in
                for (jid, read) in needsReadRevert {
                    guard owner == feed.ownerAccount else { throw CancellationError() }
                    try await feed.setRead(read, chatJID: jid)
                }
            }
        } else {
            emit(.applied(receipt, count: records.count))
        }
        return receipt
    }

    private func currentIsUnread(jid: String) -> Bool {
        if let override = unreadOverrides[jid] { return override.value }
        return whatsApp?.chatSummaries.first(where: { $0.jid == jid })?.isUnread ?? false
    }

    private func reconcileLocalOverrides() {
        guard let whatsApp else { return }
        guard !archiveOverrides.isEmpty || !unreadOverrides.isEmpty else { return }
        let byJID = Dictionary(whatsApp.chatSummaries.map { ($0.jid, $0) }, uniquingKeysWith: { first, _ in first })
        for (jid, override) in Array(archiveOverrides) where override.settled {
            if override.value {
                if byJID[jid]?.isArchived != false {
                    archiveOverrides.removeValue(forKey: jid)
                }
            } else if byJID[jid]?.isArchived == false {
                archiveOverrides.removeValue(forKey: jid)
            }
        }
        for (jid, override) in Array(unreadOverrides) where override.settled {
            if byJID[jid]?.isUnread == override.value {
                unreadOverrides.removeValue(forKey: jid)
            }
        }
    }

    private func isInboxPlace(_ place: MailPlace) -> Bool {
        switch place {
        case .mailbox(.inbox), .split: true
        default: false
        }
    }

    private func emailScope(for scope: MailScope) -> MailScope {
        var updated = scope
        updated.includesChatHistory = nil
        if scope.account == nil { updated.account = controller.emailAccount }
        if isWhatsAppEnabled, controller.filter(for: scope).hidesReadMail(scopeHasUnread: false) {
            updated.filters.insert(.unread)
        }
        return updated
    }

    private func subscribeUpstream(for entry: ListSubscription) {
        entry.upstream?.cancel()
        entry.resetPages()
        let requested = entry.upstreamScope
        entry.upstream = email.observeList(requested, limit: entry.limit) { [weak self, weak entry] snapshot in
            guard let self, let entry, requested == entry.upstreamScope else { return }
            entry.resetPages()
            entry.hasExtraPages = false
            entry.lastEmail = snapshot
            let force = entry.needsStructureMerge
            entry.needsStructureMerge = false
            self.publish(entry, force: force)
        }
    }

    private func hasUnloadedSecondaryMail(in page: MailListSnapshot) -> Bool {
        let loaded = Set(page.rows.map { $0.id.messagesConversationKey })
        return controller.routing.secondary.contains { key in
            guard case .mail(let account, _) = key, !loaded.contains(key) else { return false }
            return page.scope.account.map { $0.lowercased() == account.lowercased() } ?? true
        }
    }

    private func publish(_ entry: ListSubscription, force: Bool) {
        guard let base = entry.lastEmail else { return }
        let snapshot = mergedSnapshot(base, requestedScope: entry.scope, limit: entry.limit,
                                      forcesStructureMerge: force, hits: entry.hits, loadMore: true,
                                      checkingChats: entry.searchTask != nil)
        let revision = entry.revision
        entry.deliver(snapshot)
        guard entry.revision == revision, isInboxPlace(entry.scope.place),
              snapshot.rows.count < entry.limit, effectiveAccountScope != .whatsApp,
              base.hasMore, let last = base.rows.last, entry.continuation == nil else { return }
        if effectiveLane == .secondary && !hasUnloadedSecondaryMail(in: base) { return }
        var next = entry.upstreamScope
        next.before = last.key
        Task { @MainActor [weak self, weak entry] in
            guard let self, let entry, entry.revision == revision, entry.continuation == nil else { return }
            let token = email.observeList(next, limit: MailTuning.listStep) { [weak self, weak entry] page in
                guard let self, let entry, entry.revision == revision, var combined = entry.lastEmail else { return }
                entry.resetPages()
                let now = clock()
                let matching = combined.rows.filter { self.controller.includes($0.id, in: self.effectiveLane, now: now) }
                let older = page.rows.filter { $0.key < last.key }
                combined.rows = matching + older
                combined.hasMore = page.hasMore && !older.isEmpty
                combined.remote = page.remote
                entry.hasExtraPages = true
                entry.lastEmail = combined
                publish(entry, force: true)
            }
            if entry.revision == revision { entry.continuation = token }
            else { token.cancel() }
        }
    }

    private func republishAll(forcesStructureMerge: Bool = false) {
        for entry in Array(listSubscriptions.values) {
            updateSearch(for: entry)
            let desired = emailScope(for: entry.scope)
            if desired != entry.upstreamScope || (forcesStructureMerge && (entry.hasExtraPages || entry.continuation != nil)) {
                entry.upstreamScope = desired
                entry.lastEmail = nil
                entry.needsStructureMerge = true
                subscribeUpstream(for: entry)
            } else {
                publish(entry, force: forcesStructureMerge)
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
            let filter = controller.filter(for: scope)
            let um = filter.hidesReadMail(scopeHasUnread: scopeUnread)
            let uw = filter.hidesReadWhatsApp(scopeHasUnread: scopeUnread)
            let suffix = um && uw ? "|um+uw" : um ? "|um" : uw ? "|uw" : ""
            return effectiveLane.rawValue + "|" + sourceTag + suffix
        case .mailbox(.all) where scope.includesChatHistory == true:
            return sourceTag + "|history"
        default:
            return sourceTag
        }
    }

    private func chatQuery(_ expression: String) -> String {
        if let filter = LiveFilter.fromSearchExpression(expression, scope: "mail") {
            guard filter.issues.isEmpty, filter.terms.allSatisfy({ $0.field == "text" }) else { return "" }
            return filter.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return expression.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func chatSearch(in scope: MailScope, limit: Int) -> Search? {
        guard case .search(let text) = scope.place, let whatsApp, includesChats(scope) else { return nil }
        let query = chatQuery(text)
        return query.isEmpty ? nil : Search(owner: whatsApp.ownerAccount, query: query, limit: limit)
    }

    private func updateSearch(for entry: ListSubscription) {
        let request = chatSearch(in: entry.scope, limit: entry.limit)
        guard request != entry.search else { return }
        entry.searchTask?.cancel()
        entry.searchTask = nil
        entry.search = request
        entry.hits = []
        guard let request, let whatsApp else { return }
        entry.searchTask = Task { @MainActor [weak self, weak entry] in
            guard !Task.isCancelled, request.owner == whatsApp.ownerAccount else { return }
            let hits = await whatsApp.searchChats(query: request.query, limit: request.limit + 1)
            guard !Task.isCancelled, let self, let entry, entry.search == request,
                  request.owner == whatsApp.ownerAccount else { return }
            entry.searchTask = nil
            entry.hits = hits
            publish(entry, force: true)
        }
    }

    private func mergedPlaces(_ places: MailPlaces) -> MailPlaces {
        guard isWhatsAppEnabled, let whatsApp, whatsApp.isLinked, !whatsApp.chatSummaries.isEmpty else { return places }
        let currentNow = clock()
        let owner = whatsApp.ownerAccount ?? "mobile"
        let activeChats = whatsApp.chatSummaries.filter { summary in
            let id = MailConversationID.whatsApp(account: owner, chat: summary.jid)
            return !effectiveArchived(summary) && controller.includes(id, in: .main, now: currentNow)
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

    private func translatedList(_ base: MailListSnapshot) -> MailListSnapshot {
        var firstMissing = UInt64.max
        for (raw, composite) in emailListReceipts {
            if raw <= base.appliedThrough {
                highestSettledSeq = max(highestSettledSeq, composite)
            } else {
                firstMissing = min(firstMissing, composite)
            }
        }
        var snapshot = base
        snapshot.appliedThrough = min(highestSettledSeq, firstMissing - 1)
        return snapshot
    }

    private func mergedSnapshot(_ base: MailListSnapshot, requestedScope: MailScope, limit: Int,
                                forcesStructureMerge: Bool = false, hits: [MessagesChatSummary] = [],
                                loadMore: Bool = false, checkingChats: Bool = false) -> MailListSnapshot {
        var snapshot = translatedList(base)
        snapshot.scope = requestedScope
        snapshot.viewKey = viewKey(for: requestedScope)
        snapshot.forcesStructureMerge = forcesStructureMerge ? true : nil

        let now = clock()
        let includeMail = effectiveAccountScope != .whatsApp
        var mailRows = includeMail ? base.rows : []
        let chats: [MailRow]
        var moreChats = false
        var routed = false
        var moreMail = includeMail && base.hasMore
        let history = requestedScope.mailbox == .all && requestedScope.includesChatHistory == true
        switch (requestedScope.place, history) {
        case (.mailbox(.inbox), _), (.split, _), (.mailbox(.all), true):
            if !history {
                routed = effectiveLane == .secondary || !controller.routing.secondary.isEmpty || controller.routing.nextWake != nil
                if routed { mailRows.removeAll { !controller.includes($0.id, in: effectiveLane, now: now) } }
                if effectiveLane == .secondary, moreMail {
                    moreMail = hasUnloadedSecondaryMail(in: base)
                }
            }
            chats = activeWhatsAppRows(for: requestedScope, lane: history ? nil : effectiveLane, now: now)
            if includesChats(requestedScope), let whatsApp {
                let unread = controller.filter(for: requestedScope).hidesReadWhatsApp(scopeHasUnread: requestedScope.filters.contains(.unread))
                moreChats = unread ? whatsApp.hasMoreUnreadChats : whatsApp.hasMoreChats
                if moreChats, !history, effectiveLane == .secondary {
                    let owner = whatsApp.ownerAccount ?? "mobile"
                    let loaded = Set((unread ? whatsApp.unreadChatSummaries ?? whatsApp.chatSummaries : whatsApp.chatSummaries).map(\.jid))
                    moreChats = controller.routing.secondary.contains {
                        guard case .whatsApp(let account, let jid) = $0 else { return false }
                        return account == owner && !loaded.contains(jid)
                    }
                }
                if moreChats, loadMore {
                    let loaded = unread ? (whatsApp.unreadChatSummaries ?? whatsApp.chatSummaries).count : whatsApp.chatSummaries.count
                    let visible = chats.lazy.filter { row in requestedScope.before.map { row.key < $0 } ?? true }.count
                    if visible < limit {
                        whatsApp.requestMoreChats(limit: max(limit, loaded + MailTuning.listStep), unreadOnly: unread)
                    }
                }
            }
        case (.mailbox(.snoozed), _):
            chats = snoozedWhatsAppRows(now: now)
        case (.mailbox(.drafts), _):
            chats = draftWhatsAppRows()
        case (.search(let query), _) where includesChats(requestedScope):
            let matches = searchWhatsAppRows(query: query, hits: hits)
            chats = requestedScope.filters.isEmpty ? matches : matches.filter(requestedScope.acceptsRowFlags)
            moreChats = limit > 0 && hits.count > limit
        default:
            chats = []
        }
        let inWindow = requestedScope.before.map { boundary in chats.filter { $0.key < boundary } } ?? chats
        var rows = mailRows
        if !inWindow.isEmpty {
            rows += inWindow
            rows.sort { $0.key == $1.key ? $0.id.text < $1.id.text : $0.key > $1.key }
        }
        let truncated = limit > 0 && rows.count > limit
        snapshot.rows = truncated ? Array(rows.prefix(limit)) : rows
        if checkingChats { snapshot.chatSearch = .checking }
        else if requestedScope.isSearching, moreChats, snapshot.rows.count < limit { snapshot.chatSearch = .more }
        snapshot.selectLoadedRowsOnly = routed || !chats.isEmpty || moreChats || checkingChats || !includeMail ? true : nil
        snapshot.hasMore = truncated || moreChats || moreMail
        let mailCount = routed ? mailRows.count : max(mailRows.count, base.total.value)
        let partial = includeMail && (routed ? moreMail : base.total.isAtLeast)
        snapshot.total = MailCount(value: (includeMail ? mailCount : 0) + chats.count,
                                   isAtLeast: partial || moreChats || checkingChats || (routed && requestedScope.before != nil))
        if !includeMail {
            snapshot.remote = nil
            snapshot.coverage = nil
            snapshot.stillLoading = 0
            snapshot.isRebuilding = false
        }
        return snapshot
    }

    private func effectiveUnread(_ chat: MessagesChatSummary) -> Bool {
        unreadOverrides[chat.jid]?.value ?? chat.isUnread
    }

    private func effectiveArchived(_ chat: MessagesChatSummary) -> Bool {
        archiveOverrides[chat.jid]?.value ?? chat.isArchived
    }

    private func includesChats(_ scope: MailScope) -> Bool {
        isWhatsAppEnabled && effectiveAccountScope != .email &&
            scope.filters.allSatisfy(\.supportsChats)
    }

    private func activeWhatsAppRows(for scope: MailScope, lane: MessagesInboxLane?, now: Date) -> [MailRow] {
        guard includesChats(scope), let whatsApp else { return [] }
        let owner = whatsApp.ownerAccount ?? "mobile"
        let unreadOnly = controller.filter(for: scope).hidesReadWhatsApp(scopeHasUnread: scope.filters.contains(.unread))
        let pool: [MessagesChatSummary]
        if unreadOnly, let explicitUnread = whatsApp.unreadChatSummaries {
            let baseByJID = Dictionary(whatsApp.chatSummaries.map { ($0.jid, $0) }, uniquingKeysWith: { first, _ in first })
            var merged: [String: MessagesChatSummary] = [:]
            for chat in explicitUnread { merged[chat.jid] = chat }
            for (jid, override) in unreadOverrides where override.value {
                if let existing = baseByJID[jid] { merged[jid] = existing }
            }
            pool = Array(merged.values)
        } else {
            pool = whatsApp.chatSummaries
        }
        return pool.compactMap { chat in
            if lane != nil && effectiveArchived(chat) { return nil }
            let unread = effectiveUnread(chat)
            if unreadOnly && !unread { return nil }
            let id = MailConversationID.whatsApp(account: owner, chat: chat.jid)
            if let lane, !controller.includes(id, in: lane, now: now) { return nil }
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
            makeRow(from: chat, owner: owner, isUnread: false, reason: .draft(firstLine: chat.draftPreview ?? chat.preview))
        }
    }

    private func searchWhatsAppRows(query: String, hits: [MessagesChatSummary]) -> [MailRow] {
        guard let whatsApp else { return [] }
        let trimmed = chatQuery(query)
        guard !trimmed.isEmpty else { return [] }
        let owner = whatsApp.ownerAccount ?? "mobile"
        var combined: [String: MessagesChatSummary] = [:]
        for chat in whatsApp.chatSummaries where chat.title.localizedCaseInsensitiveContains(trimmed)
            || chat.preview.localizedCaseInsensitiveContains(trimmed) {
            combined[chat.jid] = chat
        }
        for chat in hits { combined[chat.jid] = chat }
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
            reason: reason ?? chat.draftPreview.map { .draft(firstLine: $0) },
            isOnDevice: true,
            actionBoundary: nil,
            chatUnreadCount: isUnread ? chat.unreadCount : nil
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

extension MessagesInboxLane {
    func supportsFocus(in scope: MailScope) -> Bool {
        self == .main && scope.mailbox == .inbox
    }

    static func canMove(in scope: MailScope) -> Bool {
        switch scope.place {
        case .mailbox(.inbox), .mailbox(.all), .mailbox(.starred), .mailbox(.snoozed), .mailbox(.done), .search, .split: true
        default: false
        }
    }
}
#endif

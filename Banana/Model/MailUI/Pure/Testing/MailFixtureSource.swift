#if !BANANA_PUBLIC
#if DEBUG || MAIL_FIXTURES
import Foundation
import Combine

@MainActor
final class MailFixtureSource: MailSource {
    private var eventObservers: [UUID: @MainActor (MailEvent) -> Void] = [:]
    var mirrorsProviderDraftCopies = false
    var nextApplyFailure: MailStoreProblem?
    var nextUndoFailure: MailStoreProblem?
    var beforeSenderBlock: (() async throws -> Void)?
    var onApply: ((MailChange, MailTarget) -> Void)?
    var onRefreshNow: (@MainActor () async -> Bool)?
    var onRetrySend: ((MailDraftID) -> Void)?
    func retrySend(_ draft: MailDraftID) { onRetrySend?(draft) }

    func observeEvents(_ onEvent: @escaping @MainActor (MailEvent) -> Void) -> MailObservation {
        let id = UUID()
        eventObservers[id] = onEvent
        return MailObservation { [weak self] in
            Task { @MainActor in self?.eventObservers[id] = nil }
        }
    }

    func emit(_ event: MailEvent) {
        for observer in Array(eventObservers.values) { observer(event) }
    }

    struct Stored: Equatable {
        var row: MailRow
        var conversation: MailConversation
        var fileText = ""
        var excludedMailbox: MailMailbox? = nil
        var mailboxBeforeTrash: MailMailbox? = nil
        var inboxBeforeTrash = false
    }

    struct Threads {
        private var offsets: [MailConversationID: Int] = [:]
        private(set) var values: [Stored] = []
        var keys: Dictionary<MailConversationID, Int>.Keys { offsets.keys }
        var count: Int { values.count }

        mutating func reserveCapacity(_ count: Int) {
            offsets.reserveCapacity(count)
            values.reserveCapacity(count)
        }

        subscript(id: MailConversationID) -> Stored? {
            get { offsets[id].map { values[$0] } }
            set {
                if let stored = newValue {
                    precondition(stored.row.id == id)
                    if let index = offsets[id] {
                        values[index] = stored
                    } else {
                        offsets[id] = values.count
                        values.append(stored)
                    }
                } else if let index = offsets.removeValue(forKey: id) {
                    let last = values.removeLast()
                    if index < values.count {
                        values[index] = last
                        offsets[last.row.id] = index
                    }
                }
            }
        }
    }

    var threads = Threads() {
        didSet {
            if !maintainingThreadCaches {
                memberCache.removeAll(keepingCapacity: true)
                pageCache.removeAll(keepingCapacity: true)
                placeTotals = nil
            }
        }
    }
    private var maintainingThreadCaches = false
    private var placeTotals: (total: [MailMailbox: Int], unread: [MailMailbox: Int])?
    private var memberCache: [MailScope: [MailRow]] = [:]
    private struct PageKey: Hashable { let scope: MailScope; let limit: Int }
    private var pageCache: [PageKey: (rows: [MailRow], total: Int)] = [:]
    private var searchDefinitions: [String: LiveFilter?] = [:]
    var bodies: [MailMessageID: MailBody] = [:]
    var originalFragments: [MailMessageID: String] = [:]
    var missingOriginals: Set<MailMessageID> = []
    var sequence: UInt64 = 0
    var before: [UInt64: [Stored]] = [:]

    var drafts: [MailDraftID: MailDraft] = [:]
    var discarded: [UInt64: MailDraft] = [:]
    var held: [MailDraftID: HeldSend] = [:]
    var releases: [MailDraftID: Task<Void, Never>] = [:]
    var sentParts: [MailMessageID: (html: String, plain: String)] = [:]
    var removedFiles: [MailDraftID: [MailDraftAttachment]] = [:]
    var attachmentProgresses: [MailAttachmentID: MailProgress] = [:]
    var draftNumber = 0
    let clock: () -> Date
    let wakeClock: MailClock
    let defaults: UserDefaults?
    let gmailDelay: Duration?
    var gmailOnly: [MailConversationID: Stored] = [:]
    var asked = Set<GmailSearchKey>()
    var answered = Set<GmailSearchKey>()
    var kept: Set<MailDraftID> = []
    var draftLines: [MailDraftID: [String]] = [:]
    var wakers: [MailDraftID: Task<Void, Never>] = [:]

    private var listObservers: [UUID: (scope: MailScope, limit: Int,
                                       onChange: @MainActor (MailListSnapshot) -> Void)] = [:]
    private var conversationObservers: [UUID: (id: MailConversationID,
                                               onChange: @MainActor (MailConversation?) -> Void)] = [:]
    private var placeObservers: [UUID: @MainActor (MailPlaces) -> Void] = [:]
    private var accountObservers: [UUID: @MainActor ([MailAccount]) -> Void] = [:]

    let status = MailStatus(MailNotYet.emptyStatus)
    private(set) var syncFixture: String?
    let badges = MailBadges(MailBadgeCounts(unreadInFirstSplit: 0, needsAnswer: 0))

    var now: Date { MailFixtureConversations.now }

    init(samples: some Sequence<MailFixtureConversations.Sample> = MailFixtureConversations.threads(),
         clock: @escaping () -> Date = Date.init, wakeClock: MailClock = SystemMailClock(),
         defaults: UserDefaults? = nil, gmailDelay: Duration? = nil) {
        self.clock = clock
        self.gmailDelay = gmailDelay
        self.wakeClock = wakeClock
        self.defaults = defaults
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        mirrorsProviderDraftCopies = args.contains("--mail-provider-draft-copy")
        if let index = args.firstIndex(of: "--mail-block-state-delay"), index + 1 < args.count,
           let seconds = Double(args[index + 1]) {
            blockStateDelay = .milliseconds(Int(seconds * 1_000))
        }
        if let index = args.firstIndex(of: "--mail-sync-progress-fixture"), index + 1 < args.count {
            let mode = args[index + 1]
            syncFixture = mode
            status.value.isOnline = mode != "offline"
        }
        #endif
        if gmailDelay != nil {
            for sample in Self.gmailOnlySamples() {
                let built = Self.build(sample)
                gmailOnly[built.stored.row.id] = built.stored
                for (id, body) in built.bodies { bodies[id] = body }
            }
        }
        Task { await MailSampleFiles.sweepPreviousLaunches() }
        threads.reserveCapacity(samples.underestimatedCount)
        for sample in samples {
            let built = Self.build(sample)
            threads[built.stored.row.id] = built.stored
            for (id, body) in built.bodies { bodies[id] = body }
        }
        #if DEBUG
        if args.contains("--mail-verification-code"),
           let id = threads.keys.first(where: { $0.thread == "newsletter" }), var stored = threads[id] {
            stored.row.subject = "Your one-time verification code"
            stored.conversation.subject = stored.row.subject
            if let message = stored.conversation.messages.first {
                bodies[message.id] = .text(Self.text(from: ["One-Time Verification Code:", "042819", "Do not share this code."]), quoteStartsAt: nil, notices: [])
            }
            threads[id] = stored
        }
        if args.contains("--mail-reader-actions"),
           let id = threads.keys.first(where: { $0.thread == "newsletter" }), var stored = threads[id],
           let first = stored.conversation.messages.indices.first {
            stored.conversation.messages[first].date = Date(timeIntervalSince1970: 1_795_612_320)
            let body = Self.text(from: ["I could call after 3pm CT on Mon, Dec 21.", "Noor+Work@plan.example"])
            bodies[stored.conversation.messages[first].id] = .text(body, quoteStartsAt: nil, notices: [])
            threads[id] = stored
        }
        if args.contains("--mail-wide-html") {
            let html = """
            <table width="640" style="width:640px;background:#eef1f4" cellpadding="0"><tr><td>
            <table width="600" style="width:600px;margin:20px;background:#ffffff"><tr>
            <td width="300" valign="top"><h2>Order shipped</h2><p>Noor, your parcel left the warehouse.</p></td>
            <td width="300" valign="top" align="right"><a href="https://shop.example/track">Track parcel</a></td>
            </tr><tr><td rowspan="2">Notebook</td><td>$12</td></tr><tr><td>$4</td></tr></table>
            </td></tr></table>
            """
            let id = MailMessageID(account: MailFixtureConversations.account, message: "receipt~1")
            bodies[id] = try? MailHTMLPreparer.prepare(plain: nil, html: html).body
            originalFragments[id] = try? MailOriginalDocument.prepare(html)
        }
        if args.contains("--mail-original-missing") {
            let id = MailMessageID(account: MailFixtureConversations.account, message: "receipt~1")
            bodies[id] = .text(Self.text(from: ["Order shipped", "Your parcel left the warehouse."]), quoteStartsAt: nil,
                               notices: [.shownAsText, .designedLayout])
            missingOriginals.insert(id)
        }
        if args.contains("--mail-unknown-sender"),
           let id = threads.keys.first(where: { $0.thread == "newsletter" }), var stored = threads[id] {
            let unknown = MailPerson(name: nil, address: "", isMe: false, isKnown: false, fromTheirMail: false)
            stored.row.people = [unknown]
            for index in stored.conversation.messages.indices { stored.conversation.messages[index].from = unknown }
            threads[id] = stored
        }
        #endif
        #if DEBUG && targetEnvironment(simulator)
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--mail-case"), arguments.indices.contains(index + 1),
           let html = try? String(contentsOfFile: arguments[index + 1], encoding: .utf8),
           let prepared = try? MailHTMLPreparer.prepare(plain: nil, html: html) {
            let id = MailMessageID(account: MailFixtureConversations.account, message: "receipt~1")
            bodies[id] = prepared.body
            originalFragments[id] = try? MailOriginalDocument.prepare(html)
        }
        if let index = arguments.firstIndex(of: "--mail-plain-case"), arguments.indices.contains(index + 1),
           let plain = try? String(contentsOfFile: arguments[index + 1], encoding: .utf8),
           let prepared = try? MailHTMLPreparer.prepare(plain: plain, html: nil) {
            let id = MailMessageID(account: MailFixtureConversations.account, message: "receipt~1")
            bodies[id] = prepared.body
        }
        if arguments.contains("--mail-complex-html") || arguments.contains("--mail-wrap-html") {
            var html = "<table><tr><th>Item</th><th>Amount</th></tr><tr><td rowspan='2'>Notebook</td><td>$12</td></tr><tr><td>$4</td></tr></table><p><a href='https://shop.example/refund'>Request refund</a></p>"
            if arguments.contains("--mail-wrap-html") {
                html += "<style>html,body{height:100%;min-height:100vh}body{margin:24px}</style><p>" + String(repeating: "Message layout should adapt when the screen changes. ", count: 35) + "</p>"
            }
            let id = MailMessageID(account: MailFixtureConversations.account, message: "receipt~1")
            bodies[id] = try? MailHTMLPreparer.prepare(plain: nil, html: html).body
            originalFragments[id] = try? MailOriginalDocument.prepare(html)
        }
        if arguments.contains("--mail-summary-panels") {
            let html = """
            <table><tr><td><h2>Expected</h2><p>2 packages</p></td>
            <td></td><td><h2>Delivered</h2><p>1 today</p></td></tr></table>
            """
            let id = MailMessageID(account: MailFixtureConversations.account, message: "receipt~1")
            bodies[id] = try? MailHTMLPreparer.prepare(plain: nil, html: html).body
            originalFragments[id] = try? MailOriginalDocument.prepare(html)
        }
        #endif
        restoreSchedules()
        publishCounts()
    }

    func activate() {}
    func refreshNow() async -> Bool { await onRefreshNow?() ?? false }
    func setVisible(_ visible: Bool) {}

    var accounts: [MailAccount] {
        [MailAccount(id: MailFixtureConversations.account, shortName: "z0",
                     state: .connected, health: syncFixture == "unavailable" ? .offline : .live,
                     lastSyncAt: MailFixtureConversations.now,
                     identities: Self.identities.filter { $0.account == MailFixtureConversations.account },
                     keptAfterRemoval: 0, checkingForNewMail: syncFixture == "checking",
                     downloadingOlderMail: syncFixture == "older"),
         MailAccount(id: MailFixtureConversations.secondAccount, shortName: "abrega",
                     state: .connected, health: syncFixture == "unavailable" ? .offline : .live,
                     lastSyncAt: MailFixtureConversations.now,
                     identities: Self.identities.filter { $0.account == MailFixtureConversations.secondAccount },
                     keptAfterRemoval: 0)]
    }

    func observeAccounts(_ onChange: @escaping @MainActor ([MailAccount]) -> Void) -> MailObservation {
        let token = UUID()
        accountObservers[token] = onChange
        onChange(accounts)
        return forgetting { $0.accountObservers[token] = nil }
    }

    func observePlaces(_ onChange: @escaping @MainActor (MailPlaces) -> Void) -> MailObservation {
        let token = UUID()
        placeObservers[token] = onChange
        onChange(places())
        return forgetting { $0.placeObservers[token] = nil }
    }

    func cachedFirstPage(_ scope: MailScope) -> MailListSnapshot? {
        snapshot(for: scope, limit: MailTuning.firstPageRows)
    }

    func observeList(_ scope: MailScope, limit: Int,
                     _ onChange: @escaping @MainActor (MailListSnapshot) -> Void) -> MailObservation {
        let token = UUID()
        listObservers[token] = (scope, limit, onChange)
        onChange(withGmail(snapshot(for: scope, limit: limit), limit: limit))
        return forgetting { $0.listObservers[token] = nil }
    }

    func observeConversation(_ id: MailConversationID,
                             _ onChange: @escaping @MainActor (MailConversation?) -> Void) -> MailObservation {
        let token = UUID()
        conversationObservers[token] = (id, onChange)
        onChange(conversationValue(id))
        return forgetting { $0.conversationObservers[token] = nil }
    }

    private func forgetting(_ forget: @escaping @MainActor (MailFixtureSource) -> Void) -> MailObservation {
        MailObservation { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { if let self { forget(self) } }
            } else {
                Task { @MainActor in if let self { forget(self) } }
            }
        }
    }

    func conversation(_ id: MailConversationID) async -> MailConversation? {
        conversationValue(id)
    }

    func cachedConversation(_ id: MailConversationID) async -> MailConversation? {
        conversationValue(id)
    }

    var canCompose: Bool { true }
    var supportsScheduledSend: Bool { true }
    var supportsAccountSwitching: Bool { true }
    var supportsSenderBlocking: Bool { true }
    private var senderPolicies: [String: MailSenderPolicyStatus] = [:]
    var blockStateDelay: Duration?
    private final class LoadingState {
        weak var value: MailSenderPolicyStatus?
        init(_ value: MailSenderPolicyStatus) { self.value = value }
    }
    private var loadingStates: [String: LoadingState] = [:]
    func senderPolicyStatus(account: String, sender: String) -> MailSenderPolicyStatus {
        let key = account + "\0" + sender.lowercased()
        if let value = senderPolicies[key] { return value }
        if let blockStateDelay {
            if let held = loadingStates[key]?.value { return held }
            let made = MailSenderPolicyStatus()
            loadingStates[key] = LoadingState(made)
            Task { [weak made] in
                try? await Task.sleep(for: blockStateDelay)
                made?.loading = false
            }
            return made
        }
        let value = MailSenderPolicyStatus(); value.loading = false; senderPolicies[key] = value; return value
    }
    func setSenderBlocked(_ blocked: Bool, account: String, sender: String) async throws {
        try await beforeSenderBlock?()
        let value = senderPolicyStatus(account: account, sender: sender)
        value.blocked = blocked; value.desiredBlocked = blocked; value.pending = false; value.failed = false
    }
    func onScreen(_ ids: [MailConversationID]) {}

    func originalHTML(_ id: MailMessageID) async throws -> String? {
        if missingOriginals.contains(id) { return nil }
        if let fragment = originalFragments[id] { return fragment }
        guard case .text(let text, _, let notices)? = bodies[id], notices.contains(.shownAsText) else { return nil }
        return "<style>.newsletter{max-width:600px;margin:auto;background:#fff7c2;padding:24px;font:18px Georgia}</style><article class='newsletter'><h1>Dispatch</h1>"
            + MailBodyHTML.html(text) + "<a href='https://example.com/event'>View event</a></article>"
    }

    #if STRESS_DEVICE_AUDIT && os(iOS)
    var diskFixtureBody: ((MailMessageID, MailBodyOpening?) async -> MailBody?)?
    #endif
    func body(_ id: MailMessageID) async -> MailBody {
        #if STRESS_DEVICE_AUDIT && os(iOS)
        if let diskFixtureBody, let body = await diskFixtureBody(id, nil) { return body }
        #endif
        return bodies[id] ?? draftBody(id) ?? .notOnDevice
    }

    #if STRESS_DEVICE_AUDIT && os(iOS)
    func body(_ id: MailMessageID, onOpening: @escaping MailBodyOpening) async -> MailBody {
        if let diskFixtureBody, let body = await diskFixtureBody(id, onOpening) { return body }
        return bodies[id] ?? draftBody(id) ?? .notOnDevice
    }
    #endif


    @discardableResult
    func apply(_ change: MailChange, to target: MailTarget) -> MailReceipt {
        onApply?(change, target)
        let ids: [MailConversationID]
        switch target {
        case .reading(let readings):
            ids = readings.map(\.id).filter { threads[$0] != nil }
        case .conversations(let list):
            ids = list.filter { threads[$0] != nil }
        case .message(let message):
            let thread = MailConversationID(account: message.account,
                                            thread: String(message.message.prefix { $0 != "~" }))
            ids = threads[thread] == nil ? [] : [thread]
        case .scope(let scope, let from):
            ids = members(of: scope).filter { from == nil || $0.key <= from! }.map(\.id)
        }
        sequence += 1
        guard !ids.isEmpty else { return MailReceipt(sequence: sequence, count: 0) }
        if let failure = nextApplyFailure {
            nextApplyFailure = nil
            let receipt = MailReceipt(sequence: sequence, count: ids.count)
            emit(.notSaved(receipt, failure))
            return receipt
        }
        before[sequence] = ids.compactMap { threads[$0] }
        for id in ids {
            if let stored = threads[id] { updateThread(Self.changed(stored, by: change, at: sequence)) }
        }
        publish()
        return MailReceipt(sequence: sequence, count: ids.count)
    }

    @discardableResult
    func undo(_ receipt: MailReceipt) -> MailReceipt {
        for (id, sent) in held where sent.receipt == receipt && clock() >= sent.until { release(id) }
        sequence += 1
        if let failure = nextUndoFailure, let saved = before[receipt.sequence], !saved.isEmpty {
            nextUndoFailure = nil
            let answer = MailReceipt(sequence: sequence, count: saved.count)
            publish()
            emit(.notSaved(answer, failure))
            return answer
        }
        let saved = before.removeValue(forKey: receipt.sequence) ?? []
        let draft = discarded.removeValue(forKey: receipt.sequence)
        guard !saved.isEmpty || draft != nil else {
            return MailReceipt(sequence: sequence, count: 0)
        }
        for var stored in saved {
            stored.conversation.appliedThrough = sequence
            updateThread(stored)
        }
        if let draft {
            drafts[draft.id] = draft
            kept.insert(draft.id)
        }
        publish()
        let answer = MailReceipt(sequence: sequence, count: max(saved.count, 1))
        emit(.applied(answer, count: max(saved.count, 1)))
        return answer
    }

    private func updateThread(_ value: Stored) {
        let old = threads[value.row.id]
        maintainingThreadCaches = true
        threads[value.row.id] = value
        maintainingThreadCaches = false
        memberCache.removeAll(keepingCapacity: true)
        for key in Array(pageCache.keys) {
            let wasMember = old.map { !Self.isUnsent($0) && belongs($0, to: key.scope) } ?? false
            let isMember = !Self.isUnsent(value) && belongs(value, to: key.scope)
            guard wasMember == isMember, old?.row.key == value.row.key else {
                pageCache[key] = nil
                continue
            }
            if let index = pageCache[key]?.rows.firstIndex(where: { $0.id == value.row.id }) {
                pageCache[key]?.rows[index] = value.row
            }
        }
        if placeTotals != nil {
            if let old, !Self.isUnsent(old) { adjustPlaceTotals(old, by: -1) }
            if !Self.isUnsent(value) { adjustPlaceTotals(value, by: 1) }
        }
    }

    private func adjustPlaceTotals(_ stored: Stored, by delta: Int) {
        let row = stored.row
        var mailboxes: [MailMailbox]
        if let excluded = stored.excludedMailbox { mailboxes = [excluded] }
        else {
            mailboxes = [.all, row.inInbox ? .inbox : .done]
            if row.isStarred { mailboxes.append(.starred) }
            if case .snoozed = row.reason { mailboxes.append(.snoozed) }
            if stored.conversation.messages.contains(where: \.isMine) { mailboxes.append(.sent) }
        }
        for mailbox in mailboxes {
            placeTotals?.total[mailbox, default: 0] += delta
            if row.isUnread { placeTotals?.unread[mailbox, default: 0] += delta }
        }
    }

    static let inboxScope = MailScope(place: .mailbox(.inbox))

    static func changed(_ stored: Stored, by change: MailChange, at sequence: UInt64) -> Stored {
        var stored = stored
        let wasInInbox = stored.row.inInbox
        switch change {
        case .spam: stored.excludedMailbox = .spam
        case .trash:
            if stored.excludedMailbox != .trash {
                stored.mailboxBeforeTrash = stored.excludedMailbox
                stored.inboxBeforeTrash = wasInInbox
            }
            stored.excludedMailbox = .trash
        case .notSpam: if stored.excludedMailbox == .spam { stored.excludedMailbox = nil }
        case .restore: if stored.excludedMailbox == .trash { stored.excludedMailbox = stored.mailboxBeforeTrash }
        default: break
        }
        switch MailRowRules.apply(change, to: stored.row, in: inboxScope) {
        case .stays(let row), .leaves(let row), .unknown(let row):
            stored.row = row
        }
        if case .restore = change { stored.row.inInbox = stored.inboxBeforeTrash }
        stored.row.hasPendingChange = false

        var conversation = stored.conversation
        conversation.inInbox = stored.row.inInbox
        conversation.isStarred = stored.row.isStarred
        conversation.isImportant = stored.row.isImportant
        conversation.isMuted = stored.row.isMuted
        if case .snoozed(let until, _) = stored.row.reason { conversation.snoozedUntil = until } else { conversation.snoozedUntil = nil }
        if stored.row.isUnread {
            if !conversation.messages.contains(where: \.isUnread), !conversation.messages.isEmpty {
                conversation.messages[conversation.messages.count - 1].isUnread = true
            }
        } else {
            for index in conversation.messages.indices { conversation.messages[index].isUnread = false }
        }
        conversation.appliedThrough = sequence
        stored.conversation = conversation
        return stored
    }

    private func belongs(_ stored: Stored, to scope: MailScope) -> Bool {
        let row = stored.row
        if let excluded = stored.excludedMailbox, scope.mailbox != excluded { return false }
        if let before = scope.before, row.key >= before { return false }
        if let account = scope.account, row.id.account != account.lowercased() { return false }
        let inPlace: Bool
        switch scope.place {
        case .mailbox(.inbox): inPlace = row.inInbox
        case .mailbox(.done): inPlace = !row.inInbox
        case .mailbox(.starred): inPlace = row.isStarred
        case .mailbox(.snoozed):
            if case .snoozed = row.reason { inPlace = true } else { inPlace = false }
        case .mailbox(.all): inPlace = true
        case .mailbox(.spam): inPlace = stored.excludedMailbox == .spam
        case .mailbox(.trash): inPlace = stored.excludedMailbox == .trash
        case .mailbox(.sent): inPlace = stored.conversation.messages.contains(where: \.isMine)
        case .search(let text):
            let definition: LiveFilter?
            if let parsed = searchDefinitions[text] { definition = parsed } else {
                definition = LiveFilter.fromSearchExpression(text, scope: "mail")
                if searchDefinitions.count > 8 { searchDefinitions.removeAll() }
                searchDefinitions[text] = .some(definition)
            }
            if let definition {
                guard definition.canRun else { return false }
                if let interval = definition.interval(), !(row.date >= interval.start && row.date < interval.end) { return false }
                for term in definition.terms {
                    if term.field == "unread" && row.isUnread != (term.value == "true") { return false }
                    if term.field == "starred" && row.isStarred != (term.value == "true") { return false }
                    if term.field == "important" && row.isImportant != (term.value == "true") { return false }
                    if term.field == "person", !row.people.contains(where: { ($0.name ?? "").localizedCaseInsensitiveContains(term.value) || $0.address.localizedCaseInsensitiveContains(term.value) }) { return false }
                }
            }
            let words = (definition?.text ?? text).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            let haystack = ([row.subject, row.snippet] + row.people.flatMap { [$0.name ?? "", $0.address] })
                .joined(separator: " ").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
            inPlace = (!words.isEmpty || definition?.isEmpty == false) && (words.allSatisfy { term in
                let folded = term.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                return haystack.contains { $0.hasPrefix(folded) }
            } || (!words.isEmpty && Self.filesMatch(stored.fileText, words: words)))
        default: inPlace = false
        }
        guard inPlace else { return false }
        if scope.filters.contains(.unread), !row.isUnread { return false }
        if scope.filters.contains(.starred), !row.isStarred { return false }
        if scope.filters.contains(.important), !row.isImportant { return false }
        return true
    }

    private func members(of scope: MailScope) -> [MailRow] {
        switch scope.place {
        case .mailbox(.drafts): return draftRows()
        case .mailbox(.outbox): return scheduledRows()
        default: break
        }
        if let cached = memberCache[scope] { return cached }
        let result = threads.values.filter { !Self.isUnsent($0) && belongs($0, to: scope) }
            .map { Self.searchRow($0, scope: scope) }.sorted { $0.key > $1.key }
        if memberCache.count >= 4 { memberCache.removeAll(keepingCapacity: true) }
        memberCache[scope] = result
        return result
    }

    private func snapshot(for scope: MailScope, limit: Int) -> MailListSnapshot {
        let key = PageKey(scope: scope, limit: max(0, limit))
        let page: (rows: [MailRow], total: Int)
        switch scope.place {
        case .mailbox(.drafts), .mailbox(.outbox):
            let all = members(of: scope)
            page = (Array(all.prefix(key.limit)), all.count)
        default:
            if let cached = pageCache[key] {
                page = cached
            } else {
                var top = MailTopRows(limit: key.limit)
                var total = 0
                for stored in threads.values where !Self.isUnsent(stored) && belongs(stored, to: scope) {
                    total += 1
                    top.insert(stored.row.id, key: stored.row.key)
                }
                let rows = top.sortedIDs.map { Self.searchRow(threads[$0]!, scope: scope) }
                page = (rows, total)
                if pageCache.count >= 4 { pageCache.removeAll(keepingCapacity: true) }
                pageCache[key] = page
            }
        }
        var snapshot = MailListSnapshot(scope: scope, rows: page.rows,
                                total: MailCount(value: page.total, isAtLeast: false),
                                hasMore: page.total > page.rows.count, stillLoading: 0, isRebuilding: false,
                                remote: nil, coverage: nil, appliedThrough: sequence)
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "--mail-paging-fixture"), index + 1 < args.count {
            snapshot.hasMore = true
            snapshot.total.isAtLeast = true
            switch args[index + 1] {
            case "pending": snapshot.remote = .pending
            case "failed": snapshot.remote = .failed
            default: snapshot.remote = nil
            }
        }
        #endif
        return snapshot
    }

    private func places() -> MailPlaces {
        if placeTotals == nil {
            placeTotals = ([:], [:])
            for stored in threads.values where !Self.isUnsent(stored) {
                adjustPlaceTotals(stored, by: 1)
            }
        }
        var totals = placeTotals!.total
        var unread = placeTotals!.unread
        func include(_ row: MailRow, in mailbox: MailMailbox) {
            totals[mailbox, default: 0] += 1
            if row.isUnread { unread[mailbox, default: 0] += 1 }
        }
        for row in draftRows() { include(row, in: .drafts) }
        for row in scheduledRows() { include(row, in: .outbox) }
        var counts: [MailMailbox: MailPlaceCount] = [:]
        for mailbox in MailMailbox.allCases {
            counts[mailbox] = MailPlaceCount(
                unread: MailCount(value: unread[mailbox, default: 0], isAtLeast: false),
                total: MailCount(value: totals[mailbox, default: 0], isAtLeast: false))
        }
        return MailPlaces(splits: [], splitCounts: [:], mailboxCounts: counts,
                          outboxNeedsAnswer: false, labels: [:])
    }

    func publish() {
        for observer in Array(listObservers.values) {
            observer.onChange(withGmail(snapshot(for: observer.scope, limit: observer.limit), limit: observer.limit))
        }
        for observer in Array(conversationObservers.values) {
            observer.onChange(conversationValue(observer.id))
        }
        publishCounts()
    }

    private func publishCounts() {
        let current = places()
        let unread = current.mailboxCounts[.inbox]?.unread.value ?? 0
        if badges.value.unreadInFirstSplit != unread { badges.value.unreadInFirstSplit = unread }
        for observer in Array(placeObservers.values) { observer(current) }
    }

    static func filesMatch(_ fileText: String, words: [String]) -> Bool {
        guard !fileText.isEmpty else { return false }
        let found = Set(MailRankedIndex.words(fileText))
        return words.allSatisfy { found.contains(MailRankedIndex.folded($0)) }
    }

    static func searchRow(_ stored: Stored, scope: MailScope) -> MailRow {
        guard case .search(let text) = scope.place, !stored.fileText.isEmpty else { return stored.row }
        let words = MailRankedIndex.words(LiveFilter.fromSearchExpression(text, scope: "mail")?.text ?? text)
        let shown = Set(MailRankedIndex.words(stored.row.subject + " " + stored.row.snippet))
        guard !words.isEmpty, !words.allSatisfy(shown.contains), filesMatch(stored.fileText, words: words),
              let excerpt = MailCloudText.excerpt(stored.fileText, words: words) else { return stored.row }
        var row = stored.row
        row.snippet = excerpt
        return row
    }

    static func build(_ sample: MailFixtureConversations.Sample)
        -> (stored: Stored, bodies: [MailMessageID: MailBody]) {
        let account = MailFixtureConversations.account
        let id = MailConversationID(account: account, thread: sample.key)

        var messages: [MailMessage] = []
        var bodies: [MailMessageID: MailBody] = [:]
        for (index, source) in sample.messages.enumerated() {
            let messageID = MailMessageID(account: account, message: "\(sample.key)~\(index + 1)")
            let text = Self.text(from: source.body)
            let first = source.body.first { !$0.hasPrefix(">") } ?? ""
            let date = MailFixtureConversations.date(day: source.day, source.hour, source.minute)
            messages.append(MailMessage(
                id: messageID, from: source.from, to: source.to, cc: [], bcc: [],
                replyTo: source.replyTo, deliveredTo: source.deliveredTo ?? account, listName: nil, date: date,
                isUnread: source.unread, isMine: source.from.isMe, firstLine: first,
                body: .text,
                attachments: source.files.enumerated().map { part, file in
                    MailSampleFiles.attachment(id: MailAttachmentID(message: messageID, part: String(part)),
                                               name: file.name, bytes: file.bytes, actually: source.actually[file.name])
                },
                delivery: nil, draft: nil))
            bodies[messageID] = .text(text, quoteStartsAt: source.quoteStartsAt,
                                      notices: sample.designed ? [.shownAsText] : [])
        }

        let newest = messages.max { $0.date < $1.date } ?? messages[messages.count - 1]
        var people: [MailPerson] = []
        for message in messages where !people.contains(where: { $0.address == message.from.address }) {
            people.append(message.from)
        }
        let row = MailRow(
            id: id,
            key: MailOrderKey(group: 0, sortKey: Int64(newest.date.timeIntervalSince1970),
                              tie: stableHash(sample.key)),
            date: newest.date, people: Array(people.prefix(6)), peopleTotal: people.count,
            messageCount: messages.count, subject: sample.subject,
            snippet: newest.firstLine,
            isUnread: messages.contains(where: \.isUnread), isStarred: sample.starred,
            isImportant: sample.important, hasAttachment: messages.contains { $0.attachments.contains(where: \.isDocument) },
            isInvitation: sample.invite != nil, inInbox: true, isMuted: false,
            hasPendingChange: false, fromGmailSearch: false, labels: sample.labels, reason: nil)
        let conversation = MailConversation(
            id: id, subject: sample.subject, labels: sample.labels, inInbox: true,
            isStarred: sample.starred, isImportant: sample.important, isMuted: false,
            snoozedUntil: nil, system: nil, messages: messages, invite: sample.invite,
            unsubscribe: sample.unsubscribe, draft: nil, newestIsMine: newest.isMine,
            appliedThrough: 0)
        let fileText = MailCloudText.indexed(sample.messages.enumerated().flatMap { index, message in
            message.files.compactMap { file in
                message.fileText[file.name].map { MailCloudText.Part(partId: "\(index + 1)", name: file.name, text: $0) }
            }
        })
        return (Stored(row: row, conversation: conversation, fileText: fileText), bodies)
    }

    static func text(from lines: [String]) -> MailText {
        var blocks: [MailTextBlock] = []
        for line in lines {
            if line.hasPrefix(">") {
                let depth = line.prefix { $0 == ">" }.count
                let rest = line.drop { $0 == ">" || $0 == " " }
                blocks.append(MailTextBlock(kind: .quote(depth: depth), runs: [MailTextRun(text: String(rest))]))
            } else if line.hasPrefix("\u{2022} ") {
                blocks.append(MailTextBlock(kind: .item(ordered: false, depth: 0, number: nil),
                                            runs: [MailTextRun(text: String(line.dropFirst(2)))]))
            } else {
                blocks.append(MailTextBlock(kind: .paragraph, runs: [MailTextRun(text: line)]))
            }
        }
        return MailText(blocks: blocks)
    }

    static func stableHash(_ text: String) -> Int64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return Int64(truncatingIfNeeded: hash >> 1)
    }
}

private struct MailTopRows {
    let limit: Int
    private var heap: [(id: MailConversationID, key: MailOrderKey)] = []
    init(limit: Int) { self.limit = limit }
    var sortedIDs: [MailConversationID] { heap.sorted { $0.key > $1.key }.map(\.id) }

    mutating func insert(_ id: MailConversationID, key: MailOrderKey) {
        guard limit > 0 else { return }
        if heap.count < limit {
            heap.append((id, key))
            var child = heap.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard heap[child].key < heap[parent].key else { break }
                heap.swapAt(child, parent)
                child = parent
            }
        } else if key > heap[0].key {
            heap[0] = (id, key)
            var parent = 0
            while parent * 2 + 1 < heap.count {
                var child = parent * 2 + 1
                if child + 1 < heap.count, heap[child + 1].key < heap[child].key { child += 1 }
                guard heap[child].key < heap[parent].key else { break }
                heap.swapAt(child, parent)
                parent = child
            }
        }
    }
}
#endif

#endif

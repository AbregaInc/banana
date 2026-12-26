#if !BANANA_PUBLIC
import Foundation
import Combine

enum MailComposeStart: Equatable, Sendable {
    case new
    case reply(MailConversationID)
    case replyAll(MailConversationID)
    case forward(MailConversationID)
    case continuing(MailDraftID)
}

@MainActor
final class MailComposerModel: ObservableObject {
    @Published var aiPicture: MailAIPicture?

    enum Field: Hashable, Sendable { case to, cc, bcc, subject, body }

    struct FocusRequest: Equatable, Sendable {
        var field: Field
        var token: Int
    }

    enum SendProblem: Equatable, Sendable {
        case nobody
        case nothing
        case notAnAddress(String)
        case attachmentsTooLarge
    }

    enum Outcome: Equatable, Sendable {
        case kept(MailDraftID)
        case dropped
        case pending
    }

    static let saveAfter: TimeInterval = 0.3
    static let caretWithin: TimeInterval = 1
    static let suggestionLimit = 6

    let start: MailComposeStart

    @Published private(set) var title: String
    @Published private(set) var isReady = false
    @Published private(set) var failed = false

    @Published var to: [MailPerson] = []
    @Published var cc: [MailPerson] = []
    @Published var bcc: [MailPerson] = []
    @Published var toText = "" { didSet { typedChanged(.to, from: oldValue) } }
    @Published var ccText = "" { didSet { typedChanged(.cc, from: oldValue) } }
    @Published var bccText = "" { didSet { typedChanged(.bcc, from: oldValue) } }
    @Published private(set) var revealed: Set<MailRecipientField> = []
    @Published private(set) var suggestionField: MailRecipientField = .to
    @Published var from: MailIdentity?
    @Published private(set) var identities: [MailIdentity] = []
    @Published var signature: MailDraftPart?
    @Published var schedule: Date?
    @Published var timePicker: MailTimePickerModel?
    @Published var isChoosingFrom = false
    @Published var subject = "" { didSet { edited() } }
    var rich = AttributedString() {
        didSet {
            guard rich != oldValue else { return }
            edited()
            guard !richNotificationPending else { return }
            richNotificationPending = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.richNotificationPending = false
                self.objectWillChange.send()
            }
        }
    }
    var allowsScheduling: Bool { source.supportsScheduledSend }
    private let preferredAccount: String?
    var isForeign: Bool { draft?.format == .foreign }
    var isEditingDisabled: Bool { isForeign || failed || isDiscarding || discardRefused }
    var needsDiscardConfirmation: Bool { failed && hasContent }
    @Published private(set) var syncState: MailDraft.SyncState?
    private var lastSave: Date?
    var syncStatusTitle: String? {
        guard lastSave != nil else { return nil }
        switch syncState {
        case .local: return "Saved on this device"
        case .gmail: return "Saved to Gmail"
        case nil: return nil
        }
    }
    var gmailDraftsURL: URL? {
        guard let account = draft?.account, !account.isEmpty else { return nil }
        var url = URLComponents()
        url.scheme = "https"; url.host = "mail.google.com"; url.path = "/mail/"
        url.queryItems = [URLQueryItem(name: "authuser", value: account)]
        url.fragment = "drafts"
        return url.url
    }
    @Published var isResolving = false
    @Published private(set) var replyStyle: MailReplyStyle?
    @Published private(set) var replyAllIsReply = false
    private var switching: Task<Void, Never>?
    @Published private(set) var assistantUndo: MailAssistantUndo?
    private(set) var voiceDraftTracking: MailVoiceDraftTracking?
    private var richNotificationPending = false
    var body: String {
        get { String(rich.characters) }
        set { rich = AttributedString(newValue) }
    }
    let files: MailComposerFiles
    let format = MailComposerFormat()
    let chords = MailComposerChords()
    @Published private(set) var quote: MailDraftPart?
    @Published private(set) var suggestions: [MailPerson] = []
    @Published var highlighted = 0
    @Published private(set) var focusRequest: FocusRequest?
    @Published private(set) var caretToEnd = 0

    private(set) var draftID: MailDraftID?
    @Published private(set) var host: MailConversationID?
    private(set) var replyToMessage: MailMessageID?
    @Published private var selectedHeader: MailDraftPrompt.Envelope.SelectedMessage?
    var answers: MailConversationID? {
        if let host { return host }
        switch start {
        case .reply(let id), .replyAll(let id), .forward(let id): return id
        case .new, .continuing: return nil
        }
    }
    private(set) var awaitingFocus: Bool
    var hasFocus = false
    private var buffer = ""
    private(set) var problemField: Field = .to
    var identityChange: Task<Void, Never>?

    let source: MailSource
    private let timers: MailTimers
    let clock: () -> Date
    let device: String
    var draft: MailDraft?
    private var adoptedBody = AttributedString()
    private var baseline = Baseline.blank
    private var originalRecipients: MailReplyRules.Recipients?
    private var editedPeople: [String: MailPerson] = [:]
    private var isClosed = false
    private var lastSubmitted: MailDraft?
    private(set) var openedVersion = UUID()
    private var overnightUndo: AssistantReview?
    @Published private(set) var isDiscarding = false
    @Published private(set) var discardRefused = false
    private var ownsUnsubmittedDraft = false
    var canDiscard: Bool {
        !isClosed && !isDiscarding && !isResolving && (isReady || failed) && !discardRefused && !isForeign
    }
    private var isSettingText = false
    private var loading: Task<Void, Never>?
    private var initialRecipient: MailPerson?
    private var suggesting: Task<Void, Never>?
    private var cancelSave: (() -> Void)?
    private var cancelCaretWait: (() -> Void)?
    private var focusTokens = 0
    private var landedAt = 0
    private var lastField: Field?

    private struct Baseline: Equatable {
        var to: [String]
        var cc: [String]
        var bcc: [String]
        var subject: String
        static let blank = Baseline(to: [], cc: [], bcc: [], subject: "")
    }

    static func replyStyle(for draft: MailDraft) -> MailReplyStyle? {
        if draft.isForward { return .forward }
        if draft.isReply { return draft.cc.isEmpty && draft.to.count <= 1 ? .reply : .replyAll }
        return nil
    }

    static func title(for draft: MailDraft) -> String {
        switch replyStyle(for: draft) {
        case .forward: "Forward"
        case .replyAll: "Reply to all"
        case .reply: "Reply"
        case nil: "New message"
        }
    }

    init(start: MailComposeStart, source: MailSource, timers: MailTimers, clock: @escaping () -> Date,
         device: String, requestFocus: Bool = true, preferredAccount: String? = nil,
         replyToMessage: MailMessageID? = nil, host: MailConversationID? = nil,
         replyStyle: MailReplyStyle? = nil) {
        self.preferredAccount = preferredAccount
        self.replyToMessage = replyToMessage
        self.start = start
        self.source = source
        self.timers = timers
        self.clock = clock
        self.device = device
        files = MailComposerFiles(source: source)
        awaitingFocus = requestFocus
        switch start {
        case .new:
            self.host = nil
            self.replyStyle = nil
            title = "New message"
        case .reply(let id):
            self.host = id
            self.replyStyle = .reply
            title = "Reply"
        case .replyAll(let id):
            self.host = id
            self.replyStyle = .replyAll
            title = "Reply to all"
        case .forward(let id):
            self.host = id
            self.replyStyle = .forward
            title = "Forward"
        case .continuing:
            self.host = host
            self.replyStyle = replyStyle
            switch replyStyle {
            case .forward: title = "Forward"
            case .replyAll: title = "Reply to all"
            case .reply: title = "Reply"
            case nil: title = host == nil ? "New message" : "Reply"
            }
        }
        identities = source.accounts.flatMap(\.identities)
        files.draftID = { [weak self] in self?.draftID }
        files.editToken = { [weak self] in self?.draft?.editToken }
        files.whenReady = { [weak self] in await self?.waitForDraft() }
        files.changed = { [weak self] in self?.edited() }
        if requestFocus { askForFocus(initialField) }
    }

    private var initialField: Field {
        if case .new = start { return .to }
        return .body
    }

    func load(recipient: MailPerson? = nil) {
        if let recipient { initialRecipient = recipient }
        failed = false
        let pendingRecipient = initialRecipient
        loading = Task { @MainActor [weak self] in
            guard let self else { return }
            let fetched = await self.fetch()
            guard let fetched else {
                self.failed = true
                return
            }
            let typedWhileLoading = !self.rich.characters.isEmpty
            self.adopt(fetched.draft, fresh: fetched.fresh, inferredAnchor: fetched.anchor)
            await self.makeEditable()
            if let pendingRecipient {
                self.initialRecipient = nil
                self.accept(pendingRecipient, into: .to)
                self.askForFocus(.subject)
            }
            if typedWhileLoading { self.edited() }
            await self.refreshReplyChoices()
            if self.isClosed { _ = self.finishClosing() }
        }
    }

    func retryLoad() {
        guard failed, !isClosed else { return }
        load(recipient: initialRecipient)
    }

    func waitForDraft() async {
        await loading?.value
    }

    private func makeEditable() async {
        guard isForeign, !isResolving, let id = draftID else { return }
        isResolving = true; defer { isResolving = false }
        if let value = await source.makeEditable(id), value.format == .banana { replaceAfterResolution(value) }
    }

    func replaceAfterResolution(_ value: MailDraft) {
        cancelSave?(); cancelSave = nil
        isSettingText = true; rich = AttributedString()
        adopt(value, fresh: false)
    }

    private func fetch() async -> (draft: MailDraft, fresh: Bool, anchor: MailMessageID?)? {
        switch start {
        case .new:
            return (await source.newDraft(.new(account: preferredAccount)), true, nil)
        case .continuing(let id):
            return await source.draft(id).map { ($0, false, nil) }
        case .reply(let id), .replyAll(let id), .forward(let id):
            guard let conversation = await source.conversation(id), let original = original(in: conversation) else { return nil }
            replyToMessage = original.id
            rememberHeader(original, in: conversation.id)
            let kind: MailDraftKind
            switch start {
            case .replyAll: kind = .replyAll(to: original.id)
            case .forward: kind = .forward(original.id)
            default: kind = .reply(to: original.id)
            }
            let draft = await source.newDraft(kind)
            let inferred = draft.conversation == conversation.id && draft.account == original.id.account ? original.id : nil
            return (draft, draft.syncState == nil && draft.id != conversation.draft, inferred)
        }
    }

    private func original(in conversation: MailConversation) -> MailMessage? {
        if let replyToMessage {
            return conversation.messages.first { $0.id == replyToMessage && $0.canReply }
        }
        return MailReplyRules.original(in: conversation)
    }

    private func adopt(_ draft: MailDraft, fresh: Bool, inferredAnchor: MailMessageID? = nil) {
        isSettingText = true
        defer { isSettingText = false }
        self.draft = draft
        openedVersion = UUID()
        overnightUndo = nil
        assistantUndo = nil
        voiceDraftTracking = nil
        lastSubmitted = draft
        discardRefused = false
        ownsUnsubmittedDraft = fresh
        syncState = draft.syncState
        lastSave = draft.editedAt
        let anchor = draft.replyToMessage ?? inferredAnchor ?? (fresh ? replyToMessage : nil)
        if draft.isReply || draft.isForward, draft.conversation.account == draft.account,
           let anchor, anchor.account == draft.account {
            replyToMessage = anchor
        } else {
            replyToMessage = nil
        }
        if selectedHeader?.messageID != replyToMessage?.message || selectedHeader?.account != draft.account
            || selectedHeader?.threadID != draft.conversation.thread {
            selectedHeader = nil
        }
        if !source.supportsAccountSwitching { identities = source.accounts.first(where: { $0.id == draft.account })?.identities ?? [] }
        draftID = draft.id
        host = draft.isReply || draft.isForward ? draft.conversation : nil
        let typed = rich
        to = draft.to
        cc = draft.cc
        bcc = draft.bcc
        from = draft.from
        signature = draft.signature
        schedule = draft.schedule.flatMap { $0.at > clock() ? $0.at : nil }
        subject = draft.subject
        adoptedBody = MailRichText.attributed(draft.body)
        rich = adoptedBody + typed
        if lastField == .body, !rich.characters.isEmpty { caretToEnd += 1 }
        files.adopt(draft.attachments)
        quote = draft.quote
        originalRecipients = fresh ? .init(to: draft.to, cc: draft.cc) : nil
        baseline = fresh ? Baseline(to: draft.to.map(Self.key), cc: draft.cc.map(Self.key),
                                    bcc: draft.bcc.map(Self.key), subject: draft.subject) : .blank
        if !fresh {
            title = Self.title(for: draft)
            replyStyle = Self.replyStyle(for: draft)
        }
        isReady = true
    }

    func typeAhead(_ text: String) {
        buffer += text
    }

    func typeAheadDelete() {
        if !buffer.isEmpty { buffer.removeLast() }
    }

    var typedAhead: String { buffer }

    func askForFocus(_ field: Field? = nil) {
        awaitingFocus = true
        focusTokens += 1
        focusRequest = FocusRequest(field: field ?? lastField ?? initialField, token: focusTokens)
        cancelCaretWait?()
        cancelCaretWait = timers.schedule(Self.caretWithin) { [weak self] in
            guard let self, self.awaitingFocus else { return }
            self.cancelCaretWait = nil
            self.awaitingFocus = false
            self.buffer = ""
        }
    }

    func isAsking(for request: FocusRequest) -> Bool {
        !isClosed && focusRequest == request && landedAt < request.token
    }

    func focusLanded(on field: Field) {
        let asked = awaitingFocus, first = lastField == nil
        awaitingFocus = false
        landedAt = focusTokens
        cancelCaretWait?()
        cancelCaretWait = nil
        lastField = field
        guard !buffer.isEmpty else {
            if asked, first, field == .body, !rich.characters.isEmpty { caretToEnd += 1 }
            return
        }
        let queued = buffer
        buffer = ""
        switch field {
        case .body: rich.append(AttributedString(queued))
        case .subject: subject += queued
        case .to: toText += queued
        case .cc: ccText += queued
        case .bcc: bccText += queued
        }
        caretToEnd += 1
    }

    private func person(for address: MailAddress) -> MailPerson {
        if address.name == nil, let remembered = editedPeople[address.address.lowercased()] {
            return remembered
        }
        return MailPerson(name: address.name, address: address.address, isMe: false, isKnown: false,
                          fromTheirMail: false)
    }

    func commitTyped(_ field: MailRecipientField = .to, clearSuggestions: Bool = true) {
        let typed = text(of: field)
        let text = typed.trimmingCharacters(in: CharacterSet(charactersIn: " ,;\n"))
        guard !text.isEmpty else {
            if !typed.isEmpty { setText("", of: field) }
            if clearSuggestions && !suggestions.isEmpty { suggestions = [] }
            return
        }
        let list = MailAddressList.parse(text)
        var left: [String] = []
        var added = false
        for item in list.items {
            switch item {
            case .mailbox(let address):
                add(person(for: address), to: field)
                added = true
            case .unreadable(let unread):
                left.append(unread)
            case .emptyGroup:
                break
            }
        }
        let remaining = left.joined(separator: ", ")
        if remaining != typed { setText(remaining, of: field) }
        if clearSuggestions || added, !suggestions.isEmpty { suggestions = [] }
    }

    func commitAllTyped() {
        for field in MailRecipientField.all { commitTyped(field) }
    }

    func focusLeft(_ previous: Field?, movingTo next: Field?) {
        guard previous != next, let previous else { return }
        let field: MailRecipientField? = switch previous {
        case .to: .to
        case .cc: .cc
        case .bcc: .bcc
        case .subject, .body: nil
        }
        if let field {
            commitTyped(field, clearSuggestions: next != nil)
        }
        if next != nil && !suggestions.isEmpty {
            suggestions = []
        }
    }

    func accept(_ person: MailPerson, into field: MailRecipientField? = nil) {
        let field = field ?? suggestionField
        add(person, to: field)
        setText("", of: field)
        suggestions = []
        highlighted = 0
    }

    func moveHighlight(by step: Int) {
        guard !suggestions.isEmpty else { return }
        highlighted = min(max(highlighted + step, 0), suggestions.count - 1)
    }

    func acceptHighlightedOrCommit(_ field: MailRecipientField = .to) {
        if suggestionField == field, suggestions.indices.contains(highlighted) {
            accept(suggestions[highlighted], into: field)
        } else {
            commitTyped(field)
        }
    }

    func remove(_ person: MailPerson) {
        let key = person.address.lowercased()
        to.removeAll { $0.address.lowercased() == key }
        cc.removeAll { $0.address.lowercased() == key }
        bcc.removeAll { $0.address.lowercased() == key }
        edited()
    }

    func removeLastRecipient(from field: MailRecipientField = .to) {
        guard text(of: field).isEmpty, let last = people(in: field).last else { return }
        remove(last)
    }

    func edit(_ person: MailPerson) {
        guard let field = self.field(of: person) else { return }
        editedPeople[Self.key(person)] = person
        remove(person)
        setText(person.address, of: field)
        revealed.insert(field)
        askForFocus(field.field)
        caretToEnd += 1
    }

    func move(_ person: MailPerson, to field: MailRecipientField) {
        guard self.field(of: person) != nil else { return }
        let key = person.address.lowercased()
        to.removeAll { $0.address.lowercased() == key }
        cc.removeAll { $0.address.lowercased() == key }
        bcc.removeAll { $0.address.lowercased() == key }
        add(person, to: field)
        revealed.insert(field)
    }

    func reveal(_ field: MailRecipientField) {
        revealed.insert(field)
        askForFocus(field.field)
    }

    func revealCopies() {
        revealed.insert(.bcc)
        reveal(.cc)
    }

    struct AssistantDraftContext: Equatable {
        let draftID: MailDraftID?
        let conversation: MailConversationID?
        let sender: MailIdentity?
        let subject: String
        let quote: MailDraftPart?
        let recipients: [[MailPerson]]
        let typedRecipients: [String]
        let replyStyle: MailReplyStyle?
        let selectedMessageID: MailMessageID?
        let envelope: MailDraftPrompt.Envelope
        var outgoingAttachmentCount: Int? = nil
        var editToken: String?
        var receivedOvernight: Bool?
    }

    var assistantDraftContext: AssistantDraftContext {
        let mode: MailDraftPrompt.Envelope.Mode
        switch replyStyle {
        case .reply: mode = .reply
        case .replyAll: mode = .replyAll
        case .forward: mode = .forward
        case nil: mode = .new
        }
        let envelope = MailDraftPrompt.Envelope(mode: mode, from: from.map { .init(name: $0.name, address: $0.address) },
                                                to: to.map(Self.party), cc: cc.map(Self.party), selectedMessage: selectedHeader)
        return AssistantDraftContext(draftID: draftID, conversation: host, sender: from, subject: subject,
                              quote: quote, recipients: [to, cc, bcc], typedRecipients: [toText, ccText, bccText],
                              replyStyle: replyStyle, selectedMessageID: replyToMessage, envelope: envelope,
                              outgoingAttachmentCount: files.pending.isEmpty && !isResolving ? files.items.count : nil,
                              editToken: draft?.editToken, receivedOvernight: draft?.receivedOvernight)
    }

    private static func party(_ person: MailPerson) -> MailDraftPrompt.Envelope.Party {
        .init(name: person.name, address: person.address)
    }

    private func rememberHeader(_ message: MailMessage, in thread: MailConversationID) {
        guard message.id == replyToMessage, message.id.account == thread.account else { return }
        let header = MailDraftPrompt.Envelope.SelectedMessage(
            account: thread.account, threadID: thread.thread, messageID: message.id.message,
            direction: message.isMine ? .outgoing : .incoming, from: Self.party(message.from),
            to: message.to.map(Self.party), cc: message.cc.map(Self.party))
        if selectedHeader != header { selectedHeader = header }
    }

    struct AssistantReview: Equatable {
        let version: UUID
        let context: AssistantDraftContext
        let text: AttributedString
        let attachments: [MailDraftAttachment]
        let signature: MailDraftPart?
        let schedule: Date?
    }

    var assistantReview: AssistantReview {
        AssistantReview(version: openedVersion, context: assistantDraftContext, text: rich, attachments: files.items,
                        signature: signature, schedule: schedule)
    }

    func matchesOvernightReply(_ text: String) -> Bool {
        guard let draft, draft.isReply, !draft.isForward, draft.editToken == "local", draft.receivedOvernight == nil,
              !isEditingDisabled, !isResolving, isReady, !isClosed, buffer.isEmpty, files.isEmpty,
              MailRecipientField.all.allSatisfy({ self.text(of: $0).isEmpty }), rich == adoptedBody, body == text,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return draft.discardContent == currentDraft()?.discardContent
    }

    func writeAssistantDraft(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let before = rich
        overnightUndo = nil
        rich = AttributedString(trimmed)
        assistantUndo = MailAssistantUndo(before: before, written: rich)
        askForFocus(.body)
    }

    var canUndoAssistantDraft: Bool {
        !isEditingDisabled && !isResolving && !isClosed && assistantUndo?.isCurrent(rich) == true &&
            (overnightUndo == nil || overnightUndo == assistantReview)
    }

    func undoAssistantDraft() {
        guard canUndoAssistantDraft, let undo = assistantUndo else { return }
        overnightUndo = nil
        rich = undo.before
        assistantUndo = nil
        askForFocus(.body)
    }

    @discardableResult
    func recordAssistantDraftApplied(
        _ text: String,
        account: String,
        register: String,
        inboundPrompt: String,
        nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) -> MailVoiceDraftEvent? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedAccount = MailVoiceFeedbackStore.normalizeAccount(account)
        guard !trimmed.isEmpty, !normalizedAccount.isEmpty else { return nil }
        let regenerated = voiceDraftTracking.map {
            MailVoiceFeedbackClassifier.regeneratedEvent(tracking: $0, nowMillis: nowMillis)
        }
        voiceDraftTracking = MailVoiceDraftTracking(
            id: UUID().uuidString,
            account: normalizedAccount,
            register: register,
            inboundPrompt: inboundPrompt,
            generatedDraft: trimmed
        )
        return regenerated
    }

    func registerOvernightAssistantDraft(
        _ text: String,
        account: String,
        register: String,
        inboundPrompt: String
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard draft?.receivedOvernight == nil, !trimmed.isEmpty, body == text else { return }
        if assistantUndo == nil {
            overnightUndo = assistantReview
            assistantUndo = MailAssistantUndo(before: AttributedString(), written: rich)
        }
        guard voiceDraftTracking == nil else { return }
        let normalizedAccount = MailVoiceFeedbackStore.normalizeAccount(account)
        guard !normalizedAccount.isEmpty else { return }
        voiceDraftTracking = MailVoiceDraftTracking(
            id: UUID().uuidString,
            account: normalizedAccount,
            register: register,
            inboundPrompt: inboundPrompt,
            generatedDraft: trimmed
        )
    }

    func consumeVoiceDraftSent(
        finalBody: String,
        nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) -> MailVoiceDraftEvent? {
        guard let tracking = voiceDraftTracking else { return nil }
        voiceDraftTracking = nil
        return MailVoiceFeedbackClassifier.sentEvent(
            tracking: tracking,
            finalSentBody: finalBody,
            nowMillis: nowMillis
        )
    }

    func consumeVoiceDraftDiscarded(
        nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) -> MailVoiceDraftEvent? {
        guard let tracking = voiceDraftTracking else { return nil }
        voiceDraftTracking = nil
        return MailVoiceFeedbackClassifier.deletedWithoutReplyEvent(
            tracking: tracking,
            nowMillis: nowMillis
        )
    }

    private func add(_ person: MailPerson, to field: MailRecipientField) {
        guard self.field(of: person) == nil else { return }
        switch field {
        case .to: to.append(person)
        case .cc: cc.append(person)
        case .bcc: bcc.append(person)
        }
        edited()
    }

    private func typedChanged(_ field: MailRecipientField, from old: String) {
        guard !isSettingText else { return }
        let now = text(of: field)
        if let last = now.last, ",;\n".contains(last), now != old {
            commitTyped(field)
            return
        }
        refreshSuggestions(for: field)
    }

    private func refreshSuggestions(for field: MailRecipientField) {
        suggesting?.cancel()
        let typed = text(of: field).trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else {
            if !suggestions.isEmpty, suggestionField == field { suggestions = [] }
            return
        }
        let source = self.source
        suggesting = Task { @MainActor [weak self] in
            let found = await source.people(matching: typed, limit: Self.suggestionLimit)
            guard !Task.isCancelled, let self,
                  self.text(of: field).trimmingCharacters(in: .whitespaces) == typed else { return }
            let taken = Set((self.to + self.cc + self.bcc).map { $0.address.lowercased() })
            let next = found.filter { !taken.contains($0.address.lowercased()) }
            if self.suggestionField != field { self.suggestionField = field }
            if self.suggestions != next { self.suggestions = next }
            if self.highlighted != 0 { self.highlighted = 0 }
        }
    }

    func waitForSuggestions() async {
        await suggesting?.value
    }

    var hasContent: Bool {
        if !MailPlainText.isBlank(body) { return true }
        if files.isChanged { return true }
        for field in MailRecipientField.all where !text(of: field).trimmingCharacters(in: .whitespaces).isEmpty {
            return true
        }
        return Baseline(to: to.map(Self.key), cc: cc.map(Self.key), bcc: bcc.map(Self.key),
                        subject: subject) != baseline
    }

    var canSendAndDone: Bool { host != nil }

    var hasNothingToSay: Bool {
        MailReplyAudience.isAnswer(replyStyle) && MailPlainText.isBlank(body) && files.isEmpty
    }

    func sendProblem() -> SendProblem? {
        problemField = .to
        for field in MailRecipientField.all {
            commitTyped(field)
            let typed = text(of: field).trimmingCharacters(in: .whitespaces)
            if !typed.isEmpty {
                problemField = field.field
                revealed.insert(field)
                return .notAnAddress(typed)
            }
        }
        if to.isEmpty && cc.isEmpty && bcc.isEmpty {
            return MailPlainText.isBlank(body) ? .nothing : .nobody
        }
        if hasNothingToSay {
            problemField = .body
            return .nothing
        }
        if files.isOver { return .attachmentsTooLarge }
        return nil
    }

    var showsReceivedOvernightDraft: Bool { draft?.receivedOvernight == true }

    func edited() {
        guard !isSettingText else { return }
        if showsReceivedOvernightDraft || draftID?.isOvernightAI == true { draft?.receivedOvernight = false }
        lastSave = nil
        cancelSave?()
        cancelSave = timers.schedule(Self.saveAfter) { [weak self] in
            self?.cancelSave = nil
            self?.save()
        }
    }

    private func resolvedRecipients() -> (to: [MailPerson], cc: [MailPerson], bcc: [MailPerson]) {
        var resolvedTo = to
        var resolvedCc = cc
        var resolvedBcc = bcc
        var seen = Set((resolvedTo + resolvedCc + resolvedBcc).map(Self.key))
        for field in MailRecipientField.all {
            let typed = text(of: field).trimmingCharacters(in: CharacterSet(charactersIn: " ,;\n"))
            guard !typed.isEmpty else { continue }
            for item in MailAddressList.parse(typed).items {
                guard case .mailbox(let address) = item else { continue }
                let person = person(for: address)
                guard seen.insert(Self.key(person)).inserted else { continue }
                switch field {
                case .to: resolvedTo.append(person)
                case .cc: resolvedCc.append(person)
                case .bcc: resolvedBcc.append(person)
                }
            }
        }
        return (resolvedTo, resolvedCc, resolvedBcc)
    }

    func currentDraft() -> MailDraft? {
        guard var draft else { return nil }
        if draft.format == .foreign { return draft }
        draft.replyToMessage = replyToMessage
        let resolved = resolvedRecipients()
        draft.to = resolved.to
        draft.cc = resolved.cc
        draft.bcc = resolved.bcc
        if let from { draft.from = from }
        draft.signature = signature
        draft.schedule = schedule.map { MailSchedule(at: $0, onThisDevice: true, isLate: false) }
        draft.subject = subject
        if rich != adoptedBody { draft.body = MailRichText.text(rich) }
        draft.attachments = files.items
        draft.encodedBytes = files.encodedBytes + body.utf8.count
        draft.editedAt = clock()
        return draft
    }

    private func save() {
        guard !isDiscarding, !discardRefused, isReady, !isForeign, hasContent || draft?.syncState != nil,
              lastSave == nil || syncState != .gmail, let current = currentDraft() else { return }
        syncState = nil
        lastSave = current.editedAt
        ownsUnsubmittedDraft = false
        lastSubmitted = current
        source.save(current)
    }

    func updateSyncState(_ state: MailDraft.SyncState, for id: MailDraftID, editedAt: Date) {
        guard id == draftID, editedAt == lastSave, syncState != state else { return }
        syncState = state
    }

    func refreshCleanDraft(_ latest: MailDraft) {
        guard latest.id == draftID, !isClosed else { return }
        if latest.receivedOvernight == false, draft?.receivedOvernight != false {
            objectWillChange.send()
            draft?.receivedOvernight = false
            if lastSubmitted?.editToken == latest.editToken { lastSubmitted?.receivedOvernight = false }
            overnightUndo = nil
            assistantUndo = nil
            voiceDraftTracking = nil
        }
        guard latest.editToken != draft?.editToken, lastSave != nil, syncState == .gmail,
              !isDiscarding, !discardRefused, !isResolving,
              MailRecipientField.all.allSatisfy({ text(of: $0).isEmpty }), buffer.isEmpty, files.pending.isEmpty else { return }
        isSettingText = true
        rich = AttributedString()
        adopt(latest, fresh: false)
    }

    func flush() {
        cancelSave?()
        cancelSave = nil
        commitAllTyped()
        save()
    }

    func close() -> Outcome {
        stop()
        guard isReady else { return .pending }
        return finishClosing()
    }

    func handOver() -> MailDraft? {
        stop()
        commitAllTyped()
        return currentDraft()
    }

    private var viewedDraft: MailDraft? {
        guard var viewed = lastSubmitted else { return nil }
        viewed.attachments = files.items
        return viewed
    }

    func beginDiscard() -> MailDraftDiscard? {
        guard canDiscard, let viewed = viewedDraft else { return nil }
        commitAllTyped()
        cancelSave?()
        cancelSave = nil
        switching?.cancel()
        isDiscarding = true
        let unsaved = hasContent && !isForeign ? currentDraft() : nil
        return MailDraftDiscard(viewed: viewed, unsaved: unsaved)
    }

    func finishDiscard(saved: Bool) {
        if saved { stop() }
        else { discardRefused = true }
        isDiscarding = false
    }

    private func stop() {
        isClosed = true
        cancelSave?()
        cancelSave = nil
        cancelCaretWait?()
        cancelCaretWait = nil
        suggesting?.cancel()
        identityChange?.cancel()
        buffer = ""
        awaitingFocus = false
    }

    private func finishClosing() -> Outcome {
        guard let id = draftID, !discardRefused, !isDiscarding else { return .dropped }
        commitAllTyped()
        if isForeign { return .kept(id) }
        if hasContent || draft?.syncState != nil {
            save()
            return .kept(id)
        }
        if ownsUnsubmittedDraft, let viewed = viewedDraft {
            source.discard(MailDraftDiscard(viewed: viewed, onlyIfUnsubmitted: true))
        }
        return .dropped
    }

    private var myAddresses: Set<String> {
        Set(source.accounts.map { $0.id.lowercased() } + identities.map { $0.address.lowercased() })
    }

    func refreshReplyChoices() async {
        guard let host, replyStyle != nil, let conversation = await source.conversation(host),
              self.host == host, let original = original(in: conversation) else { return }
        rememberHeader(original, in: conversation.id)
        let all = MailReplyRules.recipients(for: .replyAll(to: original.id), original: original, myAddresses: myAddresses)
        let one = MailReplyRules.recipients(for: .reply(to: original.id), original: original, myAddresses: myAddresses)
        let same = Set((all.to + all.cc).map(Self.key)) == Set((one.to + one.cc).map(Self.key))
        if replyAllIsReply != same { replyAllIsReply = same }
    }

    func switchReply(to style: MailReplyStyle) {
        guard let host, let current = replyStyle, current != style, isReady, !isEditingDisabled else { return }
        switching?.cancel()
        switching = Task { @MainActor [weak self] in
            guard let self else { return }
            let originalDraft = self.draftID
            guard let conversation = await self.source.conversation(host),
                  let original = self.original(in: conversation), !Task.isCancelled, !self.isClosed,
                  self.draftID == originalDraft, !self.isEditingDisabled, !self.isResolving else { return }
            let kind: MailDraftKind
            switch style {
            case .reply: kind = .reply(to: original.id)
            case .replyAll: kind = .replyAll(to: original.id)
            case .forward: kind = .forward(original.id)
            }
            let previousKind: MailDraftKind
            switch current {
            case .reply: previousKind = .reply(to: original.id)
            case .replyAll: previousKind = .replyAll(to: original.id)
            case .forward: previousKind = .forward(original.id)
            }
            let made = self.originalRecipients ?? MailReplyRules.recipients(for: previousKind, original: original, myAddresses: self.myAddresses)
            var byHand: [(MailRecipientField, MailPerson)] = []
            for (field, people, defaults) in [(MailRecipientField.to, self.to, made.to), (.cc, self.cc, made.cc), (.bcc, self.bcc, [])] {
                let automatic = Set(defaults.map(Self.key))
                for person in people where !automatic.contains(Self.key(person)) { byHand.append((field, person)) }
            }
            if current != .forward, style != .forward {
                var recipients = MailReplyRules.recipients(for: kind, original: original, myAddresses: self.myAddresses)
                let reserved = Set(byHand.map { Self.key($0.1) })
                recipients.to.removeAll { reserved.contains(Self.key($0)) }
                recipients.cc.removeAll { reserved.contains(Self.key($0)) }
                self.isSettingText = true
                self.to = recipients.to
                self.cc = recipients.cc
                self.bcc = []
                self.isSettingText = false
                self.originalRecipients = recipients
                self.baseline = Baseline(to: recipients.to.map(Self.key), cc: recipients.cc.map(Self.key), bcc: [], subject: self.subject)
            } else {
                guard let old = self.viewedDraft else { return }
                let context = self.assistantDraftContext
                guard let fresh = await self.source.freshDraft(kind) else {
                    if !Task.isCancelled, !self.isClosed { self.files.say("Couldn’t switch. Your draft was kept.") }
                    return
                }
                guard !Task.isCancelled, !self.isClosed, !self.isEditingDisabled, !self.isResolving,
                      self.draftID == old.id, self.assistantDraftContext == context,
                      self.files.pending.isEmpty, self.files.items == old.attachments else {
                    self.source.discard(MailDraftDiscard(viewed: fresh, onlyIfUnsubmitted: true))
                    return
                }
                if self.ownsUnsubmittedDraft && !self.files.isChanged {
                    self.source.discard(MailDraftDiscard(viewed: old, onlyIfUnsubmitted: true))
                }
                self.adopt(fresh, fresh: true)
            }
            for (field, person) in byHand {
                if let generated = self.field(of: person) {
                    if generated != field { self.move(person, to: field) }
                } else {
                    self.add(person, to: field)
                }
            }
            self.replyStyle = style
            switch style {
            case .reply: self.title = "Reply"
            case .replyAll: self.title = "Reply to all"
            case .forward: self.title = "Forward"
            }
            self.edited()
        }
    }

    func waitForSwitch() async { await switching?.value }

    private static func key(_ person: MailPerson) -> String {
        person.address.lowercased()
    }
}

extension MailPerson {
    var chipLabel: String {
        isKnown ? (name ?? address) : address
    }
}

extension MailDraftPart {
    var attribution: String {
        guard let first = text?.blocks.first else { return "" }
        return MailAttributedText.plain(first.runs)
    }
}

#endif

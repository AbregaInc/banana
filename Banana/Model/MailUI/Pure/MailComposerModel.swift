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

    @Published var to: [MailPerson] = [] {
        didSet { toIsFamiliar = to.allSatisfy { $0.isKnown && !$0.fromTheirMail } }
    }
    private var toIsFamiliar = true
    @Published var cc: [MailPerson] = [] {
        didSet { ccIsFamiliar = cc.allSatisfy { $0.isKnown && !$0.fromTheirMail } }
    }
    private var ccIsFamiliar = true
    @Published var bcc: [MailPerson] = [] {
        didSet { bccIsFamiliar = bcc.allSatisfy { $0.isKnown && !$0.fromTheirMail } }
    }
    private var bccIsFamiliar = true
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
    @Published var isChoosingFiles = false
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
    var isEditingDisabled: Bool { isClosed || isForeign || failed || isDiscarding || discardRefused }
    var needsDiscardConfirmation: Bool { failed && hasContent }

    struct AttachmentQuestion: Equatable {
        let draft: AssistantDraftContext
        let body: AttributedString
        let signature: MailDraftPart?
        let schedule: Date?
        let archive: Bool

        var action: String {
            if schedule != nil { return "Schedule without attachment" }
            return archive ? "Send and archive without attachment" : "Send without attachment"
        }
    }

    @Published var attachmentQuestion: AttachmentQuestion?

    func attachmentCheck(archive: Bool) -> AttachmentQuestion? {
        guard !isForeign, files.isEmpty, Self.mentionsAttachment(body) || (replyStyle == nil && Self.mentionsAttachment(subject)) else { return nil }
        return AttachmentQuestion(draft: assistantDraftContext, body: rich, signature: signature, schedule: schedule, archive: archive)
    }

    static func mentionsAttachment(_ words: String) -> Bool {
        let cues = ["attached", "attaching", "see attachment", "see the attachment", "see attachments",
                    "find the attachment", "attachment included", "here is the attachment"]
        let exceptions = ["no", "not", "nothing", "without", "never", "isn t", "wasn t", "haven t",
                          "is attached below", "you attached", "you ve attached", "they attached", "previously attached"]
        guard words.localizedCaseInsensitiveContains("attach") else { return false }
        for line in words.split(whereSeparator: \.isNewline) {
            guard line.first(where: { !$0.isWhitespace }) != ">" else { continue }
            for clause in line.lowercased().split(whereSeparator: { ".!?;".contains($0) }) {
                let tokens = clause.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                let normalized = " " + tokens.joined(separator: " ") + " "
                if cues.contains(where: { normalized.contains(" \($0) ") }),
                   !exceptions.contains(where: { normalized.contains(" \($0) ") }) { return true }
            }
        }
        return false
    }

    @Published var confirmingDiscard = false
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
    @Published private var switching: Task<Void, Never>?
    var isSwitchingReply: Bool { switching != nil }
    @Published private(set) var assistantUndo: MailAssistantUndo?
    private(set) var voiceDraftTracking: MailVoiceDraftTracking?
    private var richNotificationPending = false
    var body: String {
        get { String(rich.characters) }
        set { rich = AttributedString(newValue) }
    }
    let files: MailComposerFiles
    let format = MailComposerFormat()
    @Published var editingLink = false
    let chords = MailComposerChords()
    @Published private(set) var quote: MailDraftPart?
    @Published private(set) var suggestions: [MailPerson] = []
    @Published var highlighted = 0
    private(set) var navigatingSuggestions = false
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
    @Published private var buffer = ""
    private(set) var problemField: Field = .to
    @Published var identityChange: Task<Void, Never>?
    var isChangingIdentity: Bool { identityChange != nil }
    enum IdentityNotice: String, Sendable {
        case sender = "Couldn’t switch sender."
        case signature = "Couldn’t add signature."
    }

    @Published var identityNotice: IdentityNotice?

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
    private var originalForwardFiles = Set<String>()
    var canDiscard: Bool {
        !isClosed && !isDiscarding && !isResolving && (isReady || failed) && !discardRefused && !isForeign
    }
    private var isSettingText = false
    private var loading: Task<Void, Never>?
    private var initialRecipient: MailPerson?
    private var initialPrefill: MailtoLink?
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
        files.draftID = { [weak self] in
            guard let self, !self.isClosed, !self.isEditingDisabled else { return nil }
            return self.draftID
        }
        files.editToken = { [weak self] in self?.draft?.editToken }
        files.whenReady = { [weak self] in await self?.waitForDraft() }
        files.changed = { [weak self] in self?.edited() }
        if requestFocus { askForFocus(initialField) }
    }

    private var initialField: Field {
        switch start {
        case .new, .forward: return .to
        default: return .body
        }
    }

    func load(recipient: MailPerson? = nil, prefill: MailtoLink? = nil) {
        if let recipient { initialRecipient = recipient }
        if let prefill { initialPrefill = prefill }
        failed = false
        let pendingRecipient = initialRecipient
        let pendingPrefill = initialPrefill
        loading = Task { @MainActor [weak self] in
            guard let self else { return }
            let fetched = await self.fetch()
            guard let fetched else {
                self.failed = true
                return
            }
            let earlyBody = self.rich
            let earlySubject = self.subject
            let earlyRecipients = MailRecipientField.all.flatMap { field in
                self.people(in: field).map { (field, $0) }
            }
            self.adopt(fetched.draft, fresh: fetched.fresh, inferredAnchor: fetched.anchor)
            if self.isForeign {
                await self.makeEditable()
                if !self.isForeign, !earlyBody.characters.isEmpty { self.rich.append(earlyBody) }
            }
            if !self.isForeign {
                if !earlySubject.isEmpty { self.subject = earlySubject }
                self.restoreRecipients(earlyRecipients)
                var prefilled = false
                if let pendingRecipient {
                    self.initialRecipient = nil
                    self.add(pendingRecipient, to: .to)
                    prefilled = true
                    if self.toText.isEmpty, self.lastField == nil { self.askForFocus(.subject) }
                }
                if let pendingPrefill {
                    self.initialPrefill = nil
                    for person in pendingPrefill.to { self.add(person, to: .to); prefilled = true }
                    for person in pendingPrefill.cc { self.add(person, to: .cc); prefilled = true }
                    for person in pendingPrefill.bcc { self.add(person, to: .bcc); prefilled = true }
                    if !pendingPrefill.subject.isEmpty && self.subject.isEmpty {
                        self.subject = pendingPrefill.subject
                        prefilled = true
                    }
                    if !pendingPrefill.body.isEmpty && self.rich.characters.isEmpty {
                        self.rich = AttributedString(pendingPrefill.body)
                        prefilled = true
                    }
                    if self.lastField == nil {
                        if self.to.isEmpty {
                            self.askForFocus(.to)
                        } else if self.subject.isEmpty {
                            self.askForFocus(.subject)
                        } else {
                            self.askForFocus(.body)
                        }
                    }
                }
                if !earlyBody.characters.isEmpty || prefilled { self.edited() }
            }
            await self.refreshReplyChoices()
            if self.isClosed { _ = self.finishClosing() }
        }
    }

    func retryLoad() {
        guard failed, !isClosed else { return }
        load(recipient: initialRecipient, prefill: initialPrefill)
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
        if isChangingIdentity {
            identityChange?.cancel()
            identityChange = nil
        }
        if identityNotice != nil { identityNotice = nil }
        if editingLink { editingLink = false }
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
        originalForwardFiles = fresh && draft.isForward ? Set(draft.attachments.map(\.id)) : []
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

    func writingSummary(focused: Field?) -> MailRecipientSummary? {
        guard (focused ?? lastField) == .body, !awaitingFocus || focusRequest?.field == .body,
              host == nil || replyStyle == .forward, !isChangingIdentity, !isSwitchingReply,
              identityNotice == nil, toIsFamiliar, ccIsFamiliar, bccIsFamiliar else { return nil }
        return recipientSummary(focused: focused)
    }

    func askForFocus(_ field: Field? = nil) {
        let target = field ?? lastField ?? initialField
        if let recipient = MailRecipientField.all.first(where: { $0.field == target }), !shows(recipient) {
            revealed.insert(recipient)
        }
        awaitingFocus = true
        focusTokens += 1
        focusRequest = FocusRequest(field: target, token: focusTokens)
        cancelCaretWait?()
        cancelCaretWait = timers.schedule(Self.caretWithin) { [weak self] in
            guard let self, self.awaitingFocus else { return }
            self.cancelCaretWait = nil
            self.awaitingFocus = false
            if !self.buffer.isEmpty { self.buffer = "" }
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
        if next != nil, field != nil { clearSuggestions() }
    }

    func accept(_ person: MailPerson, into field: MailRecipientField? = nil) {
        let field = field ?? suggestionField
        add(person, to: field)
        setText("", of: field)
        clearSuggestions()
    }

    func moveHighlight(by step: Int) {
        guard !suggestions.isEmpty else { return }
        navigatingSuggestions = true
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
        commitTyped(field)
        guard text(of: field).isEmpty else {
            reveal(field)
            return
        }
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

    func revealCopies(summarized: Bool = false) {
        let missing = hiddenCopies(summarized: summarized)
        guard let first = missing.first else { return }
        revealed.formUnion(missing)
        askForFocus(first.field)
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

    var canShowOvernightQuestion: Bool {
        guard let draft, draft.isReply, !draft.isForward, !isClosed, !isEditingDisabled, !isResolving,
              isReady, !hasContent, files.isEmpty, buffer.isEmpty, rich.characters.isEmpty,
              replyStyle == .reply || replyStyle == .replyAll else { return false }
        return true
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

    private func restoreRecipients(_ people: [(MailRecipientField, MailPerson)]) {
        for (field, person) in people {
            if let existing = self.field(of: person) {
                if existing != field, existing != .bcc { move(person, to: field) }
            } else {
                add(person, to: field)
            }
        }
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

    func clearSuggestions() {
        suggesting?.cancel()
        suggesting = nil
        navigatingSuggestions = false
        if !suggestions.isEmpty { suggestions = [] }
        if highlighted != 0 { highlighted = 0 }
    }

    func consumeEscape() -> Bool {
        if editingLink {
            editingLink = false
            askForFocus(.body)
        } else if timePicker != nil {
            timePicker = nil
            askForFocus(.body)
        } else if isChoosingFrom {
            isChoosingFrom = false
        } else if !suggestions.isEmpty {
            clearSuggestions()
        } else {
            if !buffer.isEmpty { buffer = "" }
            return false
        }
        return true
    }

    private func refreshSuggestions(for field: MailRecipientField) {
        suggesting?.cancel()
        suggesting = nil
        let typed = text(of: field).trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else {
            clearSuggestions()
            return
        }
        if suggestionField != field {
            clearSuggestions()
        } else if !suggestions.isEmpty {
            let needle = typed.lowercased()
            let kept = suggestions.filter { Self.suggestionMatches($0, needle: needle) }
            if navigatingSuggestions { navigatingSuggestions = false }
            if suggestions != kept { suggestions = kept }
            if highlighted != 0 { highlighted = 0 }
        }
        let source = self.source
        suggesting = Task { @MainActor [weak self] in
            let found = await source.people(matching: typed, limit: Self.suggestionLimit)
            guard !Task.isCancelled, let self,
                  self.text(of: field).trimmingCharacters(in: .whitespaces) == typed else { return }
            let taken = Set((self.to + self.cc + self.bcc).map { $0.address.lowercased() })
            let next = found.filter { !taken.contains($0.address.lowercased()) }
            if self.suggestionField != field { self.suggestionField = field }
            self.navigatingSuggestions = false
            if self.suggestions != next { self.suggestions = next }
            if self.highlighted != 0 { self.highlighted = 0 }
        }
    }

    private static func suggestionMatches(_ person: MailPerson, needle: String) -> Bool {
        let address = person.address.lowercased()
        if address.hasPrefix(needle) { return true }
        if let at = address.lastIndex(of: "@"),
           address[address.index(after: at)...].hasPrefix(needle) {
            return true
        }
        guard let name = person.name?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return false }
        if name.hasPrefix(needle) { return true }
        return name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(needle) }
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

    var canAttemptSend: Bool {
        isReady && !isClosed && !isDiscarding && !discardRefused && !isResolving && files.pending.isEmpty
            && !isChangingIdentity && !isSwitchingReply && buffer.isEmpty && timePicker == nil && !editingLink && !isChoosingFiles
    }

    var isSendButtonEnabled: Bool {
        guard canAttemptSend, !hasNothingToSay else { return false }
        return MailRecipientField.all.contains { !people(in: $0).isEmpty || !MailPlainText.isBlank(text(of: $0)) }
    }

    var requiresExplicitClose: Bool {
        if isResolving || isDiscarding || isChoosingFiles || !files.pending.isEmpty || isChangingIdentity
            || !buffer.isEmpty || editingLink || timePicker != nil { return true }
        if !isReady { return hasContent }
        return !isEditingDisabled && MailRecipientField.all.contains { !text(of: $0).isEmpty }
    }

    var hasNothingToSay: Bool {
        guard !isForeign, replyStyle != .forward, files.isEmpty else { return false }
        if replyStyle == nil && !MailPlainText.isBlank(subject) { return false }
        return MailRichText.hasNoWords(rich)
    }

    func unfinishedAddress() -> String? {
        for field in MailRecipientField.all {
            commitTyped(field)
            let typed = text(of: field).trimmingCharacters(in: .whitespaces)
            if !typed.isEmpty {
                problemField = field.field
                revealed.insert(field)
                return typed
            }
        }
        return nil
    }

    func sendProblem() -> SendProblem? {
        problemField = .to
        if let typed = unfinishedAddress() { return .notAnAddress(typed) }
        if to.isEmpty && cc.isEmpty && bcc.isEmpty {
            let unchanged = subject == baseline.subject || MailPlainText.isBlank(subject)
            return MailPlainText.isBlank(body) && files.isEmpty && unchanged ? .nothing : .nobody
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
        if let from, !isChangingIdentity { draft.from = from }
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
        guard !isDiscarding, !discardRefused, !isChangingIdentity, isReady, !isForeign, hasContent || draft?.syncState != nil,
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
              !isDiscarding, !discardRefused, !isResolving, !isChangingIdentity, !isSwitchingReply, !editingLink,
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
        guard canAttemptSend else { return nil }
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
        switching = nil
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
        switching?.cancel()
        if isChangingIdentity {
            identityChange?.cancel()
            from = draft?.from
            identityChange = nil
        }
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
        guard let host, let current = replyStyle, current != style, isReady, !isEditingDisabled,
              !isChangingIdentity, !isResolving, !isClosed else { return }
        switching?.cancel()
        if current == .forward || style == .forward {
            guard files.pending.isEmpty else {
                switching = nil
                files.say(MailAttachmentText.attaching.text)
                return
            }
            guard !files.items.contains(where: { !originalForwardFiles.contains($0.id) }) else {
                switching = nil
                files.say("Remove added attachments before switching between Reply and Forward.")
                return
            }
        }
        let attachments = files.items
        switching = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.switching = nil } }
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
                guard self.files.pending.isEmpty, self.files.items == attachments else {
                    self.files.say("Couldn’t switch. Your draft was kept.")
                    return
                }
                guard let old = self.viewedDraft else { return }
                let context = self.assistantDraftContext
                guard let fresh = await self.source.freshDraft(kind) else {
                    if !Task.isCancelled, !self.isClosed { self.files.say("Couldn’t switch. Your draft was kept.") }
                    return
                }
                guard !Task.isCancelled, !self.isClosed, !self.isEditingDisabled, !self.isResolving,
                      self.draftID == old.id, self.assistantDraftContext == context,
                      fresh.account == old.account, fresh.conversation == host,
                      self.files.pending.isEmpty, self.files.items == old.attachments else {
                    self.source.discard(MailDraftDiscard(viewed: fresh, onlyIfUnsubmitted: true))
                    if !Task.isCancelled, !self.isClosed { self.files.say("Couldn’t switch. Your draft was kept.") }
                    return
                }
                if self.ownsUnsubmittedDraft && !self.files.isChanged {
                    self.source.discard(MailDraftDiscard(viewed: old, onlyIfUnsubmitted: true))
                }
                let sender = self.from
                let signature = self.signature
                let schedule = self.schedule
                let standardSubject = MailReplyRules.subject(for: previousKind, original: conversation.subject)
                let customSubject = self.subject == standardSubject ? nil : self.subject
                self.adopt(fresh, fresh: true)
                if let sender, sender == fresh.from || self.identities.contains(sender) {
                    self.from = sender
                    self.signature = signature
                    self.draft?.from = sender
                    self.draft?.signature = signature
                }
                if let customSubject { self.subject = customSubject }
                self.schedule = schedule
            }
            self.restoreRecipients(byHand)
            self.replyStyle = style
            switch style {
            case .reply: self.title = "Reply"
            case .replyAll: self.title = "Reply to all"
            case .forward: self.title = "Forward"
            }
            if style == .forward, self.to.isEmpty { self.askForFocus(.to) }
            else if current == .forward, self.lastField == .subject { self.askForFocus(.body) }
            self.edited()
        }
    }

    func waitForSwitch() async { await switching?.value }

    private static func key(_ person: MailPerson) -> String {
        person.address.lowercased()
    }
}

extension MailPerson {
    var chipLines: MailAddressLines {
        MailAddressLines(name: isKnown ? name : nil, address: address)
    }

    var chipLabel: String { chipLines.primary }
}

extension MailDraftPart {
    var attribution: String {
        guard let first = text?.blocks.first else { return "" }
        return MailAttributedText.plain(first.runs)
    }
}

#endif

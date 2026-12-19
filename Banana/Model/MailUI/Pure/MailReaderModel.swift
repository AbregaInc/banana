#if !BANANA_PUBLIC
import Foundation
import Combine

enum MailQuoteFolding {
    static func hiddenRange(in blocks: [MailTextBlock], from start: Int?, expanded: Bool, entireTail: Bool = false) -> Range<Int>? {
        guard !expanded, let start, start > 0, blocks.indices.contains(start) else { return nil }
        if entireTail { return start..<blocks.count }
        guard case .quote = blocks[start].kind else { return nil }
        var end = start
        while end < blocks.count {
            guard case .quote = blocks[end].kind else { break }
            end += 1
        }
        return start..<end
    }
}

enum MailBodyLayout: Equatable, Sendable {
    case simplified, original

    static func preferred(for body: MailBody?) -> MailBodyLayout? {
        switch body {
        case .text(_, _, let notices)?:
            if notices.contains(.designedLayout) { return .original }
            return notices.contains(.shownAsText) ? .simplified : nil
        case .designed?: return .original
        case .notOnDevice?, nil: return nil
        }
    }

    var toggled: MailBodyLayout { self == .original ? .simplified : .original }
}

@MainActor
final class MailReaderModel: ObservableObject {
    let id: MailConversationID
    @Published private(set) var conversation: MailConversation?
    @Published private(set) var bodies: [MailMessageID: MailBody] = [:]
    @Published private(set) var opening: (id: MailMessageID, body: MailBody, generation: UInt64)?
    func displayedBody(_ id: MailMessageID) -> MailBody? {
        opening?.id == id ? opening?.body : bodies[id]
    }
    @Published private(set) var chosenLayouts: [MailMessageID: MailBodyLayout] = [:]
    func bodyLayout(_ id: MailMessageID) -> MailBodyLayout? {
        guard let preferred = MailBodyLayout.preferred(for: displayedBody(id)) else { return nil }
        return chosenLayouts[id] ?? preferred
    }
    func toggleBodyLayout(_ id: MailMessageID) {
        guard let current = bodyLayout(id) else { return }
        chosenLayouts[id] = current.toggled
    }

    private(set) var styled: [MailMessageID: [AttributedString?]] = [:]
    private(set) var timeNotes: [MailMessageID: [Int: [MailReaderTime.Note]]] = [:]
    @Published private(set) var facts: MailConversationFacts?
    @Published private(set) var messages: [MailMessageDisplay] = []
    var senderToBlock: MailMessageDisplay? { messages.first { !$0.senderIsMe } }
    var senderActionsMessageID: MailMessageID? {
        MailMessageAction.carrier(newestFirst: messages.map { ($0.id, $0.senderIsMe) })
    }
    var originalMessageID: MailMessageID? { messages.first { bodyLayout($0.id) != nil }?.id }
    private var heldBlockStates: (sender: String, states: [MailSenderPolicyStatus])?
    @Published private(set) var title = ""
    @Published private(set) var verificationCode: MailVerificationCode?
    private struct VerificationBasis: Equatable {
        var message: MailMessageID
        var subject: String
        var body: MailBodyState
        var allowSubjectCode: Bool
    }
    private var verificationBasis: VerificationBasis?
    enum RemoteLoadState: Equatable, Sendable {
        case idle, loading, notFound, failed
    }

    @Published private(set) var isLoading = true
    @Published private(set) var remoteLoadState: RemoteLoadState = .idle
    private var retryRemoteAction: (@MainActor () -> Void)?
    let opener: MailAttachmentOpener

    var isWaitingForContent: Bool {
        guard remoteLoadState == .loading else { return false }
        if isLoading { return true }
        guard let conversation else { return true }
        if !conversation.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if messages.isEmpty { return true }
        return messages.allSatisfy {
            $0.senderAddress.isEmpty && $0.firstLine.isEmpty && (bodies[$0.id] == nil || bodies[$0.id] == .notOnDevice)
        }
    }

    func setRemoteLoadState(_ state: RemoteLoadState, retry: (@MainActor () -> Void)? = nil) {
        if let retry { retryRemoteAction = retry }
        remoteLoadState = state
    }

    func retryRemote() {
        retryRemoteAction?()
    }

    var scrollOffset: CGFloat = 0

    private let source: MailSource
    private var observation: MailObservation?
    private var loading: Task<Void, Never>?
    private var bodyGeneration: UInt64 = 0
    private var revealed = Set<MailMessageID>()
    private var automaticallyRequested = Set<MailMessageID>()
    private var bodyStates: [MailMessageID: MailBodyState] = [:]

    private var observesLive = false

    init(id: MailConversationID, source: MailSource, prepareOnly: Bool = false) {
        self.id = id
        self.source = source
        opener = MailAttachmentOpener(source: source)
        if prepareOnly {
            let task = Task(priority: .utility) { [weak self] in
                let conversation = await source.cachedConversation(id)
                guard !Task.isCancelled else { return }
                self?.received(conversation)
            }
            observation = MailObservation { task.cancel() }
        } else {
            startObserving()
        }
    }

    func startObserving() {
        guard !observesLive else { return }
        observesLive = true
        observation?.cancel()
        observation = source.observeConversation(id) { [weak self] conversation in
            self?.received(conversation)
        }
        holdBlockStates()
    }

    func stopObserving() {
        guard observesLive else { return }
        observesLive = false
        observation?.cancel()
        observation = nil
        holdBlockStates()
    }

    private func holdBlockStates() {
        guard observesLive, source.supportsSenderBlocking, let message = senderToBlock else { heldBlockStates = nil; return }
        let sender = message.id.account.lowercased() + "\0" + message.senderAddress.lowercased()
        guard heldBlockStates?.sender != sender else { return }
        heldBlockStates = (sender, MailSenderPolicyTarget.orderedBlockTargets(for: message.senderAddress)
            .map { source.senderPolicyStatus(account: message.id.account, sender: $0) })
    }

    func waitForBodies() async {
        await loading?.value
    }

    func revealBody(_ message: MailMessageID) {
        guard conversation?.messages.contains(where: { $0.id == message }) == true else { return }
        revealed.insert(message)
        requestMissingBody(message)
    }

    private func requestMissingBody(_ message: MailMessageID) {
        guard observesLive, revealed.contains(message), bodies[message] == .notOnDevice,
              automaticallyRequested.insert(message).inserted else { return }
        source.fetchBody(message)
    }

    func fetchBody(_ message: MailMessageID) {
        guard conversation?.messages.contains(where: { $0.id == message }) == true else { return }
        source.fetchBody(message)
    }

    private func received(_ conversation: MailConversation?) {
        loading?.cancel()
        loading = nil
        bodyGeneration &+= 1
        let generation = bodyGeneration
        let oldStates = bodyStates
        bodyStates.removeAll(keepingCapacity: true)
        let ordered = MailReadingOrder.newestFirst(conversation?.messages ?? [])
        let visible = ordered.filter { ($0.draft == nil && !$0.isUnsentDraft) || $0.delivery != nil }
        for message in visible { bodyStates[message.id] = message.body }
        if let current = opening, current.id != visible.first?.id || bodyStates[current.id] != oldStates[current.id] {
            opening = nil
        }
        let retained = bodies.filter { id, _ in bodyStates[id] != nil && bodyStates[id] == oldStates[id] }
        styled = styled.filter { retained[$0.key] != nil || $0.key == opening?.id }
        timeNotes = timeNotes.filter { retained[$0.key] != nil || $0.key == opening?.id }
        if bodies != retained { bodies = retained }
        self.conversation = conversation
        if let conversation {
            let calendar = Calendar.current, locale = Locale.current, now = Date()
            let dates = MailDateText.fullFormatter(calendar: calendar, locale: locale)
            let days = MailDateText.Rows(now: now, calendar: calendar, locale: locale)
            facts = MailConversationFacts(conversation, formatDate: dates.string(from:))
            messages = visible.map {
                MailMessageDisplay($0, now: now, calendar: calendar, locale: locale,
                                   formattedDate: dates.string(from: $0.date),
                                   formattedDay: days.day(for: $0.date))
            }
        } else {
            facts = nil
            messages = []
        }
        opener.update(messages)
        holdBlockStates()
        title = conversation.map { MailToastText.cleanSubject($0.subject) } ?? ""
        isLoading = false
        if let conversation {
            let hasSubject = !conversation.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hasVisibleMessageContent = visible.contains {
                !$0.from.address.isEmpty || !$0.firstLine.isEmpty || ($0.body != .notOnDevice && $0.body != .preparing)
            }
            if hasSubject || hasVisibleMessageContent {
                remoteLoadState = .idle
            }
        }
        guard let conversation else {
            verificationBasis = nil
            if verificationCode != nil { verificationCode = nil }
            return
        }
        let newest = ordered.first
        let eligible = newest.flatMap { message -> MailMessage? in
            guard !message.isMine, !message.from.isMe, message.draft == nil, !message.isUnsentDraft, message.delivery == nil else { return nil }
            return message
        }
        let basis = eligible.map { VerificationBasis(message: $0.id, subject: String(conversation.subject.prefix(512)), body: $0.body, allowSubjectCode: conversation.messages.count == 1) }
        if basis != verificationBasis, verificationCode != nil { verificationCode = nil }
        let firstCard = visible.first?.id
        let missing = visible.map(\.id)
            .filter { bodies[$0] == nil || bodies[$0] == .notOnDevice }
        let needsCode = basis != verificationBasis || basis.map { missing.contains($0.message) } == true
        guard !missing.isEmpty || needsCode else { return }
        let cachedCodeBody = basis.flatMap { bodies[$0.message] } ?? .notOnDevice
        let source = self.source
        let dates = Dictionary(visible.map { ($0.id, $0.date) }, uniquingKeysWith: { first, _ in first })
        let read: @MainActor @Sendable () async -> Void = { [weak self] in
            var remaining = missing[...]
            if let first = remaining.first, first == firstCard {
                remaining = remaining.dropFirst()
                let body = await source.body(first) { [weak self] opening in
                    await self?.publishBodies([first: opening], dates: dates, generation: generation,
                                              basis: basis, codeBody: needsCode ? opening : nil, openingID: first)
                }
                await self?.publishBodies([first: body], dates: dates, generation: generation,
                                          basis: basis, codeBody: needsCode ? body : nil)
            } else if needsCode {
                await self?.publishBodies([:], dates: dates, generation: generation,
                                          basis: basis, codeBody: cachedCodeBody)
            }
            var arrived: [MailMessageID: MailBody] = [:]
            for message in remaining {
                guard !Task.isCancelled else { return }
                arrived[message] = await source.body(message)
            }
            await self?.publishBodies(arrived, dates: dates, generation: generation)
        }
        let started = Task.immediate(operation: read)
        if bodyGeneration == generation { loading = started } else { started.cancel() }
    }

    private func publishBodies(_ arrived: [MailMessageID: MailBody], dates: [MailMessageID: Date],
                               generation: UInt64, basis: VerificationBasis? = nil, codeBody: MailBody? = nil,
                               openingID: MailMessageID? = nil) async {
        guard !arrived.isEmpty || codeBody != nil, !Task.isCancelled, bodyGeneration == generation else { return }
        let completingOpening = openingID == nil && opening.map {
            $0.generation == generation && arrived[$0.id] != nil && arrived[$0.id] != .notOnDevice
        } == true
        let updateCode = codeBody != nil && !completingOpening
        var codeTask: Task<MailVerificationCode?, Never>?
        if updateCode, let codeBody, let basis {
            codeTask = Task.detached(priority: .userInitiated) {
                MailVerificationCode.extract(subject: basis.subject, body: codeBody, allowSubjectCode: basis.allowSubjectCode)
                    .map { MailVerificationCode(message: basis.message, value: $0) }
            }
        }
        defer { codeTask?.cancel() }
        let previousStyles = completingOpening ? styled : [:]
        let (styledNow, notesNow) = await Task.detached(priority: .userInitiated) {
            var styled: [MailMessageID: [AttributedString?]] = [:]
            for (id, body) in arrived {
                styled[id] = MailAttributedText.openingBlocks(body, reusing: previousStyles[id] ?? [])
            }
            var notes: [MailMessageID: [Int: [MailReaderTime.Note]]] = [:]
            for (id, body) in arrived {
                guard !completingOpening, let sent = dates[id] else { continue }
                let text: MailText
                let quoteStart: Int?
                switch body {
                case .text(let content, let start, _):
                    text = content
                    quoteStart = start
                case .designed(_, _, _, let plain, _):
                    text = plain
                    quoteStart = plain.blocks.prefix(100).firstIndex {
                        if case .quote = $0.kind { return true }
                        return false
                    }
                case .notOnDevice: continue
                }
                for (index, block) in text.blocks.prefix(min(100, quoteStart ?? 100)).enumerated()
                    where block.kind == .paragraph {
                    let found = MailReaderTime.notes(in: MailAttributedText.plain(block.runs), sent: sent)
                    if !found.isEmpty { notes[id, default: [:]][index] = found }
                }
            }
            return (styled, notes)
        }.value
        guard !Task.isCancelled, bodyGeneration == generation else { return }
        let code = await codeTask?.value
        guard !Task.isCancelled, bodyGeneration == generation else { return }
        if updateCode {
            verificationBasis = basis
            if verificationCode != code { verificationCode = code }
        }
        if let previous = opening, !completingOpening, arrived[previous.id] != nil {
            styled.removeValue(forKey: previous.id)
            timeNotes.removeValue(forKey: previous.id)
        }
        styled.merge(styledNow) { _, new in new }
        timeNotes.merge(notesNow) { _, new in new }
        #if STRESS_DEVICE_AUDIT && os(iOS)
        StressPresentationClock.recordMailPublication(arrived.keys, complete: openingID == nil)
        #endif
        if let openingID, let body = arrived[openingID] {
            opening = (openingID, body, generation)
            return
        }
        if !arrived.isEmpty {
            let updated = bodies.merging(arrived) { _, new in new }
            if bodies != updated { bodies = updated }
            if let current = opening, arrived[current.id] != nil { opening = nil }
        }
        for message in arrived.keys { requestMissingBody(message) }
    }
}

enum MailReadingOrder {
    static func newestFirst(_ messages: [MailMessage]) -> [MailMessage] {
        messages.enumerated()
            .sorted { $0.element.date != $1.element.date ? $0.element.date > $1.element.date : $0.offset > $1.offset }
            .map(\.element)
    }
}

enum MailThreadSteps {
    struct Position: Equatable, Sendable {
        let current: Int
        let count: Int

        var newer: Int? { current > 0 ? current - 1 : nil }
        var older: Int? { current < count - 1 ? current + 1 : nil }
    }

    enum Place: Equatable, Sendable {
        case replyRow
        case topRow
        case overPage
    }

    static func position(focused: Int, messages: Int) -> Position? {
        guard messages > 1 else { return nil }
        return Position(current: min(max(focused, 0), messages - 1), count: messages)
    }

    static func place(bottomBar: Bool, bottomRowCarriesPages: Bool) -> Place {
        guard bottomBar else { return .overPage }
        return bottomRowCarriesPages ? .topRow : .replyRow
    }
}

#endif

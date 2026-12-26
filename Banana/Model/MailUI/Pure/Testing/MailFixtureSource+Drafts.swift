#if !BANANA_PUBLIC
#if DEBUG || MAIL_FIXTURES
import Foundation

extension MailFixtureSource {

    nonisolated static let defaultHold: TimeInterval = 10

    nonisolated static let sampleMark = MailMessageDisplay.sampleMark

    struct HeldSend {
        var draft: MailDraft
        var receipt: MailReceipt
        var message: MailMessageID
        var target: MailConversationID
        var ownsConversation: Bool
        var touched: MailConversationID?
        var previous: Stored?
        var afterSend: Stored?
        var until: Date
        var thenDone: Bool
        var isScheduled = false
        var isLate = false
    }

    func freshDraft(_ kind: MailDraftKind) async -> MailDraft? {
        let existing = Set(drafts.keys)
        let draft = await newDraft(kind)
        return existing.contains(draft.id) ? nil : draft
    }

    func newDraft(_ kind: MailDraftKind) async -> MailDraft {
        let replyTo: MailMessageID?
        switch kind {
        case .reply(let message), .replyAll(let message): replyTo = message
        default: replyTo = nil
        }
        if let replyTo, let found = original(replyTo), let kept = found.stored.conversation.draft,
           let existing = drafts[kept], held[kept] == nil, existing.format == .banana,
           existing.isReply, existing.replyToMessage == replyTo {
            return existing
        }
        draftNumber += 1
        let id = MailDraftID(raw: "draft-\(draftNumber)")
        var identity = accounts[0].identities[0]
        if case let .new(account) = kind, let account,
           let sender = accounts.first(where: { $0.id == account })?.identities.first {
            identity = sender
        }
        let mine = Set(accounts.flatMap(\.identities).map { $0.address.lowercased() })
        var draft = MailDraft(
            id: id, conversation: MailConversationID(account: identity.account, thread: "local:" + id.raw),
            account: identity.account, isReply: false, isForward: false, from: identity,
            to: [], cc: [], bcc: [], subject: "", body: MailText(blocks: []), signature: nil, quote: nil,
            attachments: [], format: .banana, schedule: nil, remindIfNoReply: nil, delivery: nil,
            encodedBytes: 0, editedAt: clock())
        defer { drafts[id] = draft }
        switch kind {
        case .new:
            break
        case .toAddress(let addresses, let subject):
            draft.to = addresses.map { Self.person(address: $0) }
            draft.subject = subject ?? ""
        case .reply(let message), .replyAll(let message), .forward(let message):
            guard let found = original(message) else { break }
            if let sentTo = found.message.deliveredTo?.lowercased(), let match = Self.identity(address: sentTo) {
                identity = match
                draft.from = match
            }
            let isForward: Bool
            if case .forward = kind { isForward = true } else { isForward = false }
            let recipients = MailReplyRules.recipients(for: kind, original: found.message, myAddresses: mine)
            draft.conversation = found.stored.conversation.id
            draft.isReply = !isForward
            draft.isForward = isForward
            draft.replyToMessage = message
            draft.to = recipients.to
            draft.cc = recipients.cc
            draft.subject = MailReplyRules.subject(for: kind, original: found.stored.conversation.subject)
            draft.quote = quote(of: found.message, forward: isForward, subject: found.stored.conversation.subject)
            if isForward {
                draft.attachments = await forwardedAttachments(of: found.message, in: id)
                draft.encodedBytes = Self.encodedBytes(of: draft)
            }
        }
        draft.signature = signature(for: identity)
        return draft
    }

    func draft(_ id: MailDraftID) async -> MailDraft? {
        drafts[id]
    }

    func save(_ draft: MailDraft) {
        guard drafts[draft.id] != nil, held[draft.id] == nil else { return }
        drafts[draft.id] = draft
        kept.insert(draft.id)
        let told = mark(draft, shown: true)
        publishDraftsIfChanged(draft, alreadyTold: told)
    }

    @discardableResult
    func mark(_ draft: MailDraft, shown: Bool) -> Bool {
        guard var stored = threads[draft.conversation] else { return false }
        let id: MailDraftID? = shown ? draft.id : nil
        let reason: MailRowReason? = shown
            ? .draft(firstLine: MailPlainText.firstLine(MailPlainText.string(draft.body)),
                     isAI: MailOvernightDrafts.isOvernightDraft(draft.id)) : nil
        var changed = false
        let preview = shown ? draft : nil
        if stored.conversation.draftPreview?.discardContent != preview?.discardContent {
            stored.conversation.draftPreview = preview
            changed = true
        }
        if stored.conversation.draft != id {
            stored.conversation.draft = id
            changed = true
        }
        let isDraftReason: Bool
        switch stored.row.reason {
        case nil, .draft?: isDraftReason = true
        default: isDraftReason = false
        }
        if isDraftReason, stored.row.reason != reason {
            stored.row.reason = reason
            changed = true
        }
        guard changed else { return false }
        threads[draft.conversation] = stored
        publish()
        return true
    }

    @discardableResult
    func discard(_ request: MailDraftDiscard) -> MailReceipt {
        let id = request.viewed.id
        sequence += 1
        guard drafts[id]?.discardContent == request.viewed.discardContent, held[id] == nil,
              !request.onlyIfUnsubmitted || !kept.contains(id) else {
            return MailReceipt(sequence: sequence, count: 0)
        }
        let draft = request.unsaved ?? request.viewed
        if let stored = threads[draft.conversation] { before[sequence] = [stored] }
        discarded[sequence] = draft
        drafts[id] = nil
        let wasListed = kept.remove(id) != nil
        draftLines[id] = nil
        mark(draft, shown: false)
        if wasListed { publish() }
        return MailReceipt(sequence: sequence, count: 1)
    }

    func people(matching text: String, limit: Int) async -> [MailPerson] {
        let needle = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return [] }
        var found: [String: MailPerson] = [:]
        var order: [String] = []
        for stored in threads.values.sorted(by: { $0.row.key > $1.row.key }) {
            for message in stored.conversation.messages {
                for person in [message.from] + message.to + message.cc where !person.isMe {
                    let key = person.address.lowercased()
                    guard found[key] == nil, Self.matches(person, needle) else { continue }
                    var offered = person
                    offered.fromTheirMail = !person.isKnown
                    found[key] = offered
                    order.append(key)
                }
            }
        }
        let people = order.compactMap { found[$0] }
        let known = people.filter(\.isKnown)
        let others = people.filter { !$0.isKnown }
        return Array((known + others).prefix(limit))
    }

    private static func matches(_ person: MailPerson, _ needle: String) -> Bool {
        if person.address.lowercased().hasPrefix(needle) { return true }
        guard let name = person.name?.lowercased() else { return false }
        return name.split(separator: " ").contains { $0.hasPrefix(needle) } || name.hasPrefix(needle)
    }

    @discardableResult
    func send(_ id: MailDraftID, _ options: MailSendOptions) -> MailReceipt {
        if let at = options.at, at > clock() { return schedule(id, at: at) }
        sequence += 1
        guard var draft = drafts[id], held[id] == nil else {
            return MailReceipt(sequence: sequence, count: 0)
        }
        let hold = options.hold ?? Self.defaultHold
        let until = clock().addingTimeInterval(hold)
        let message = MailMessageID(account: draft.account,
                                    message: draft.conversation.thread + Self.sampleMark + String(sequence))
        let sent = sentMessage(from: draft, id: message, hold: hold > 0 ? until : nil)
        bodies[message] = .text(draft.body, quoteStartsAt: nil, notices: [])
        sentParts[message] = MailBodyHTML.message(body: draft.body, signature: draft.signature, quote: draft.quote)

        let touched = threads[draft.conversation]
        let ownsConversation = touched == nil || draft.isForward
        let target = ownsConversation
            ? MailConversationID(account: draft.account, thread: "local:" + id.raw) : draft.conversation

        var stored: Stored
        var afterSend: Stored?
        if ownsConversation {
            stored = newConversation(for: draft, target: target, message: sent, hold: hold > 0 ? until : nil)
            if var original = touched {
                original.conversation.draft = nil
                if case .draft? = original.row.reason { original.row.reason = nil }
                afterSend = original
            }
        } else {
            stored = touched!
            stored.conversation.messages.append(sent)
            stored.conversation.draft = nil
            stored.conversation.newestIsMine = true
            stored.row.messageCount = stored.conversation.messages.count
            stored.row.reason = hold > 0 ? .held(until: until) : nil
            afterSend = stored
        }
        if options.thenDone {
            if ownsConversation, var original = afterSend {
                original = Self.changed(original, by: .done, at: sequence)
                threads[draft.conversation] = original
            } else if !ownsConversation {
                stored = Self.changed(stored, by: .done, at: sequence)
            }
        } else if ownsConversation, let original = afterSend {
            threads[draft.conversation] = original
        }
        before[sequence] = touched.map { [$0] } ?? []
        threads[target] = stored

        draft.delivery = hold > 0 ? .held(until: until) : nil
        drafts[id] = draft
        let receipt = MailReceipt(sequence: sequence, count: 1)
        held[id] = HeldSend(draft: draft, receipt: receipt, message: message, target: target,
                            ownsConversation: ownsConversation,
                            touched: touched == nil ? nil : draft.conversation, previous: touched,
                            afterSend: afterSend, until: until, thenDone: options.thenDone)
        publish()
        if hold > 0 {
            releases[id] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(hold))
                guard !Task.isCancelled else { return }
                self?.release(id)
            }
        } else {
            release(id)
        }
        return receipt
    }

    func cancelSend(_ id: MailDraftID) async -> Bool {
        if held[id]?.isScheduled == true { return cancelScheduled(id) }
        guard let sent = held[id] else { return false }
        guard clock() < sent.until else {
            release(id)
            return false
        }
        releases[id]?.cancel()
        releases[id] = nil
        held[id] = nil
        var draft = sent.draft
        draft.delivery = nil
        drafts[id] = draft
        kept.insert(id)
        if sent.ownsConversation {
            threads[sent.target] = nil
            bodies[sent.message] = nil
        }
        if let touched = sent.touched, let previous = sent.previous {
            threads[touched] = previous
            if !sent.ownsConversation { bodies[sent.message] = nil }
        }
        if !sent.thenDone { before[sent.receipt.sequence] = nil }
        mark(draft, shown: true)
        publish()
        return true
    }

    func release(_ id: MailDraftID) {
        guard let sent = held.removeValue(forKey: id) else { return }
        releases[id]?.cancel()
        releases[id] = nil
        drafts[id] = nil
        func released(_ stored: Stored) -> Stored {
            var stored = stored
            for index in stored.conversation.messages.indices
            where stored.conversation.messages[index].id == sent.message {
                stored.conversation.messages[index].delivery = nil
            }
            if case .held? = stored.row.reason { stored.row.reason = nil }
            return stored
        }
        if let stored = threads[sent.target] { threads[sent.target] = released(stored) }
        if sent.thenDone, let afterSend = sent.afterSend {
            before[sent.receipt.sequence] = [released(afterSend)]
        } else {
            before[sent.receipt.sequence] = nil
        }
        publish()
        emit(.sent(id, sent.target))
    }

    var hasUnfinishedSends: Bool {
        held.values.contains { !$0.isScheduled }
    }

    func finishSends(within limit: TimeInterval) async {
        for (id, sent) in held where !sent.isScheduled { release(id) }
    }

    func sentMessage(from draft: MailDraft, id: MailMessageID, hold: Date?) -> MailMessage {
        let text = MailPlainText.string(draft.body)
        return MailMessage(
            id: id, from: MailPerson(name: draft.from.name, address: draft.from.address, isMe: true,
                                     isKnown: true, fromTheirMail: false),
            to: draft.to, cc: draft.cc, bcc: draft.bcc, replyTo: [], deliveredTo: nil, listName: nil,
            date: MailFixtureConversations.now.addingTimeInterval(TimeInterval(sequence)),
            isUnread: false, isMine: true, firstLine: MailPlainText.firstLine(text), body: .text,
            attachments: Self.sentAttachments(of: draft, message: id), delivery: hold.map { .held(until: $0) },
            draft: nil)
    }

    func newConversation(for draft: MailDraft, target: MailConversationID, message: MailMessage,
                         hold: Date?) -> Stored {
        let subject = draft.subject
        let me = message.from
        let row = MailRow(
            id: target,
            key: MailOrderKey(group: 0, sortKey: Int64(message.date.timeIntervalSince1970),
                              tie: Self.stableHash(target.thread)),
            date: message.date, people: draft.to.isEmpty ? [me] : draft.to, peopleTotal: max(draft.to.count, 1),
            messageCount: 1, subject: subject, snippet: message.firstLine, isUnread: false,
            isStarred: false, isImportant: false, hasAttachment: !draft.attachments.isEmpty, isInvitation: false,
            inInbox: false, isMuted: false, hasPendingChange: false, fromGmailSearch: false, labels: [],
            reason: hold.map { .held(until: $0) })
        let conversation = MailConversation(
            id: target, subject: subject, labels: [], inInbox: false, isStarred: false, isImportant: false,
            isMuted: false, snoozedUntil: nil, system: nil, messages: [message], invite: nil,
            unsubscribe: nil, draft: nil, newestIsMine: true, appliedThrough: sequence)
        return Stored(row: row, conversation: conversation)
    }

    func original(_ id: MailMessageID) -> (stored: Stored, message: MailMessage)? {
        let thread = MailConversationID(account: id.account, thread: String(id.message.prefix { $0 != "~" }))
        guard let stored = threads[thread],
              let message = stored.conversation.messages.first(where: { $0.id == id }) else { return nil }
        return (stored, message)
    }

    func quote(of message: MailMessage, forward: Bool, subject: String) -> MailDraftPart {
        let text: MailText
        switch bodies[message.id] {
        case .text(let content, _, _)?: text = content
        case .designed(_, _, _, let plain, _)?: text = plain
        default: text = MailText(blocks: [])
        }
        let who = message.from.name ?? message.from.address
        let when = MailDateText.full(message.date)
        var blocks: [MailTextBlock] = []
        func paragraph(_ line: String) -> MailTextBlock {
            MailTextBlock(kind: .paragraph, runs: [MailTextRun(text: line)])
        }
        if forward {
            blocks.append(paragraph("---------- Forwarded message ----------"))
            blocks.append(paragraph("From: \(who) <\(message.from.address)>"))
            blocks.append(paragraph("Date: \(when)"))
            blocks.append(paragraph("Subject: \(subject)"))
            blocks.append(paragraph("To: " + message.to.map { $0.name ?? $0.address }.joined(separator: ", ")))
            blocks.append(contentsOf: text.blocks)
        } else {
            blocks.append(paragraph("On \(when), \(who) wrote:"))
            for block in text.blocks {
                var quoted = block
                if case .quote(let depth) = block.kind {
                    quoted.kind = .quote(depth: depth + 1)
                } else {
                    quoted.kind = .quote(depth: 1)
                }
                blocks.append(quoted)
            }
        }
        let html = blocks.map { "<div>" + Self.escaped(MailAttributedText.plain($0.runs)) + "</div>" }
            .joined()
        return MailDraftPart(fragment: MailFragment(html: "<blockquote>" + html + "</blockquote>"),
                             body: .text(MailText(blocks: blocks), quoteStartsAt: nil, notices: []))
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    nonisolated static func person(address: String) -> MailPerson {
        MailPerson(name: nil, address: address, isMe: false, isKnown: false, fromTheirMail: false)
    }
}
#endif

#endif

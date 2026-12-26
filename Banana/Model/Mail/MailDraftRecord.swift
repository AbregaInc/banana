#if !BANANA_PUBLIC
import Foundation

struct MailDraftRecord: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case editing, held, sending, uncertain, failed, sent, deleted }
    struct Part: Codable, Equatable, Sendable {
        var fragment: MailFragment
        var text: MailText
        var complete: Bool
        init(_ part: MailDraftPart) {
            fragment = part.fragment; complete = true
            switch part.body {
            case .text(let value, _, _): text = value
            case .designed(_, _, _, let value, _): text = value
            case .notOnDevice: text = MailText(blocks: []); complete = false
            }
        }
        var value: MailDraftPart { MailDraftPart(fragment: fragment, body: complete ? .text(text, quoteStartsAt: nil, notices: []) : .notOnDevice) }
    }
    struct Snapshot: Codable, Equatable, Sendable {
        var id: MailDraftID; var conversation: MailConversationID; var account: String
        var inReplyTo: String?
        var references: [String]?
        var originalPlain: String?
        var originalHTML: String?
        var attachmentMessageID: String?
        var importRules: Int?
        var receivedOvernight: Bool?
        var replyTo: [MailPerson]?
        var replyToMessage: MailMessageID?
        var editToken: String?
        var forwardMessageID: String?
        var isReply: Bool; var isForward: Bool; var from: MailIdentity
        var to: [MailPerson]; var cc: [MailPerson]; var bcc: [MailPerson]
        var subject: String; var body: MailText; var signature: Part?; var quote: Part?
        var attachments: [MailDraftAttachment]; var format: MailDraft.Format
        var schedule: MailSchedule?; var remindIfNoReply: Date?; var encodedBytes: Int; var editedAt: Date
        init(_ draft: MailDraft) {
            receivedOvernight = draft.receivedOvernight
            editToken = draft.editToken
            attachmentMessageID = draft.attachmentMessageID
            replyToMessage = draft.replyToMessage
            id = draft.id; conversation = draft.conversation; account = draft.account
            isReply = draft.isReply; isForward = draft.isForward; from = draft.from
            to = draft.to; cc = draft.cc; bcc = draft.bcc; subject = draft.subject; body = draft.body
            signature = draft.signature.map(Part.init); quote = draft.quote.map(Part.init)
            attachments = draft.attachments; format = draft.format; schedule = draft.schedule
            remindIfNoReply = draft.remindIfNoReply; encodedBytes = draft.encodedBytes; editedAt = draft.editedAt
        }
        var value: MailDraft {
            var draft = MailDraft(id: id, conversation: conversation, account: account, isReply: isReply,
                isForward: isForward, from: from, to: to, cc: cc, bcc: bcc, subject: subject, body: body,
                signature: signature?.value, quote: quote?.value, attachments: attachments, format: format,
                schedule: schedule, remindIfNoReply: remindIfNoReply, delivery: nil,
                encodedBytes: encodedBytes, editedAt: editedAt)
            draft.receivedOvernight = receivedOvernight
            draft.editToken = editToken ?? "local"
            draft.attachmentMessageID = attachmentMessageID
            draft.replyToMessage = replyToMessage ?? (isForward ? forwardMessageID.map { MailMessageID(account: account, message: $0) } : nil)
            return draft
        }
    }
    var scope: String
    var snapshot: Snapshot
    var hasOvernightAttribution: Bool {
        guard revision == 1, !conflict else { return false }
        if let confirmed = snapshot.receivedOvernight { return confirmed }
        return snapshot.id.isOvernightAI && snapshot.importRules == nil && (snapshot.editToken ?? "local") == "local"
    }
    var presentedDraft: MailDraft {
        var draft = snapshot.value
        if !hasOvernightAttribution, draft.receivedOvernight == true || draft.id.isOvernightAI {
            draft.receivedOvernight = false
        }
        return draft
    }
    var initialOvernightReply: Bool {
        state == .editing && hasOvernightAttribution && acknowledgedRevision == 0 && remote == nil &&
            snapshot.id.isOvernightAI && snapshot.isReply && snapshot.inReplyTo != nil &&
            snapshot.receivedOvernight == nil && snapshot.importRules == nil
    }
    var revision: Int = 1
    var acknowledgedRevision: Int = 0
    var remote: GmailDraftReference?
    var sentMessage: MailMessageID?
    var pending: GmailDraftMutation?
    var pendingRevision: Int?
    var pendingFiles: [MailDraftAttachment]?
    var deliveryFailed: Bool?
    var awaitingFirstEdit: Bool?
    var legacyReview: Bool?
    var state: State = .editing
    var sendAt: Date?
    var wantsDelete = false
    var discardID: UUID?
    var thenDone = false
    var conflict = false
    var generation: Int = 0
    mutating func clearPending() {
        pending = nil
        pendingRevision = nil
        pendingFiles = nil
        deliveryFailed = nil
    }
    var needsDelivery: Bool {
        (awaitingFirstEdit != true || state == .held) &&
        legacyReview != true && ![.sent, .deleted, .failed].contains(state) && !conflict &&
        (pending != nil || acknowledgedRevision < revision || state == .held || state == .uncertain || wantsDelete)
    }
}
#endif

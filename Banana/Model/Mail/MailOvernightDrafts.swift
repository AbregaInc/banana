#if !BANANA_PUBLIC
import CryptoKit
import Foundation
import GRDB

final class MailOvernightSavePermit: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    var valid: Bool { lock.withLock { active } }
    func invalidate() { lock.withLock { active = false } }
}

struct MailOvernightRecord: Sendable, Equatable {
    let scope: String
    let conversation: MailConversationID
    let anchor: MailMessageID
    let payload: Data
}

enum MailOvernightDrafts {
    static let draftIDPrefix = "overnight-"

    static func draftID(for conversation: MailConversationID, anchor: MailMessageID) -> MailDraftID {
        let key = [conversation.account, conversation.thread, anchor.message].joined(separator: "\u{0}")
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return MailDraftID(raw: draftIDPrefix + digest)
    }

    static func isOvernightDraft(_ id: MailDraftID) -> Bool {
        id.raw.hasPrefix(draftIDPrefix)
    }

    static let notForReplies = ["SENT", "DRAFT", "TRASH", "SPAM", "CATEGORY_PROMOTIONS", "CATEGORY_SOCIAL", "CATEGORY_FORUMS"]

    static let latestInboundSQL = """
        SELECT m.gmail_id, substr(t.subject,1,160) AS subject, m.internal_date
        FROM account a JOIN thread t USING(account_pk)
        JOIN message m ON m.msg_pk=(SELECT msg_pk FROM message
            WHERE thread_pk=t.thread_pk ORDER BY internal_date DESC,gmail_id DESC LIMIT 1)
        WHERE a.email=? AND t.gmail_id=? AND (t.flags & ?)=0
        AND t.pending=0 AND t.fetched_count=t.message_count AND m.vis=0 AND m.fetch_state>0
        AND (m.flags & ?)=0 AND (m.flags & ?)!=0 AND m.from_addr IS NOT NULL
        AND lower(m.from_addr)<>lower(a.email) AND m.rfc_message_id IS NOT NULL
        AND length(m.rfc_message_id)>0 AND (? IS NULL OR m.rfc_message_id=?)
        AND NOT EXISTS(SELECT 1 FROM message_label ml JOIN label l USING(label_pk)
                       WHERE ml.msg_pk=m.msg_pk AND l.gmail_id IN (\(notForReplies.map { "'\($0)'" }.joined(separator: ","))))
        """

    static func latestInbound(_ id: MailConversationID, rfcID: String? = nil, in db: Database) throws -> String? {
        try latestInboundHeader(id, rfcID: rfcID, in: db)?.message
    }

    static func latestInboundHeader(_ id: MailConversationID, rfcID: String? = nil, in db: Database) throws
        -> (message: String, subject: String, date: Int64)? {
        let blocked: MailThreadFlags = [.hasDraft, .lastIsMine, .muted, .isList, .keptAfterRemoval]
        return try Row.fetchOne(db, sql: latestInboundSQL, arguments: [id.account, id.thread, blocked.rawValue,
            MailMessageFlags([.fromMe, .unverifiedSender]).rawValue, MailMessageFlags.labelsKnown.rawValue, rfcID, rfcID])
            .map { ($0["gmail_id"], $0["subject"] ?? "", $0["internal_date"]) }
    }

    static func replyRecipients(to message: MailMessage, myAddresses: Set<String>) -> MailReplyRules.Recipients {
        MailReplyRules.recipients(for: .replyAll(to: message.id), original: message, myAddresses: myAddresses)
    }
}

extension MailDraftID {
    var isOvernightAI: Bool {
        MailOvernightDrafts.isOvernightDraft(self)
    }
}
#endif

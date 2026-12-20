#if !BANANA_PUBLIC
import Foundation

enum MailReplyAudience {
    static func isAnswer(_ style: MailReplyStyle?) -> Bool {
        style == .reply || style == .replyAll
    }

    static func answeringEveryone(in conversation: MailConversation?) -> MailReplyStyle {
        guard let message = conversation?.messages.filter(\.canReply).max(by: { $0.date < $1.date }) else { return .replyAll }
        let senders = message.replyTo.isEmpty ? [message.from] : message.replyTo
        let others = Set((senders + message.to + message.cc).filter { !$0.isMe }.map { $0.address.lowercased() })
        return others.count > 1 ? .replyAll : .reply
    }

    static func spoken(_ style: MailReplyStyle) -> String {
        switch style {
        case .replyAll: "Reply all"
        case .reply: "Reply"
        case .forward: "Forward"
        }
    }
}
#endif

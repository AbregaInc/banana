#if !BANANA_PUBLIC
import Foundation

struct MailConversationFacts: Equatable, Sendable {

    struct Participant: Equatable, Identifiable, Sendable {
        var id: String
        var name: String?
        var address: String
        var isMe: Bool
        var isUnverified: Bool = false
        var wrote: Int
    }

    struct Attachment: Equatable, Identifiable, Sendable {
        var id: MailAttachmentID
        var name: String
        var bytes: Int
        var sizeText: String
    }

    var participants: [Participant]
    var messageCount: Int
    var unreadCount: Int
    var first: Date?
    var last: Date?
    var messageLine: String
    var firstText: String?
    var lastText: String?
    var attachments: [Attachment]
    var labels: [String]
    var isInvitation: Bool

    init(_ conversation: MailConversation, formatDate: (Date) -> String = { MailDateText.full($0) }) {
        var order: [String] = []
        var seen: [String: Participant] = [:]
        func note(_ person: MailPerson, wrote: Bool, unverified: Bool = false) {
            let key = person.address.lowercased()
            if var existing = seen[key] {
                if wrote { existing.wrote += 1 }
                if unverified { existing.isUnverified = true }
                if existing.name == nil, let name = person.name { existing.name = name }
                seen[key] = existing
            } else {
                order.append(key)
                seen[key] = Participant(id: key, name: person.name, address: person.address,
                                        isMe: person.isMe, isUnverified: unverified, wrote: wrote ? 1 : 0)
            }
        }
        for message in conversation.messages {
            note(message.from, wrote: true, unverified: message.isSenderUnverified)
        }
        for message in conversation.messages {
            for person in message.to + message.cc { note(person, wrote: false) }
        }
        participants = order.compactMap { seen[$0] }
        messageCount = conversation.messages.count
        unreadCount = conversation.messages.filter(\.isUnread).count
        first = conversation.messages.map(\.date).min()
        last = conversation.messages.map(\.date).max()
        let count = conversation.messages.count == 1 ? "1 message" : "\(conversation.messages.count) messages"
        messageLine = unreadCount > 0 ? "\(count), \(unreadCount) unread" : count
        firstText = first.map(formatDate)
        lastText = last.map(formatDate)
        attachments = conversation.messages.flatMap(\.attachments).filter(\.isDocument).map {
            Attachment(id: $0.id, name: $0.name, bytes: $0.bytes,
                       sizeText: ByteCountFormatter.string(fromByteCount: Int64($0.bytes), countStyle: .file))
        }
        labels = conversation.labels.map(\.name)
        isInvitation = conversation.invite != nil
    }
}

#endif

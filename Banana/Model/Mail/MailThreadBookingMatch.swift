#if !BANANA_PUBLIC
import Foundation

struct MailThreadBookingCandidate: Equatable, Sendable, Identifiable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let status: String
    let guestName: String?
    let guestEmail: String?
    let guestPhone: String?
    let placeKind: String?
    let placeDetail: String?
}

enum MailThreadBookingMatch {
    static func matching(
        _ candidates: [MailThreadBookingCandidate],
        in conversation: MailConversation,
        now: Date = Date()
    ) -> [MailThreadBookingCandidate] {
        let selfAddress = normalize(conversation.id.account)
        var participants: Set<String> = []
        for message in conversation.messages {
            let people = [message.from] + message.to + message.cc + message.replyTo
            for person in people where !person.isMe {
                let email = normalize(person.address)
                if !email.isEmpty, email != selfAddress {
                    participants.insert(email)
                }
            }
        }
        guard !participants.isEmpty else { return [] }
        return candidates
            .filter { booking in
                let state = booking.status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard booking.end > now,
                      state == "confirmed" || state == "pending",
                      let guestEmail = booking.guestEmail else { return false }
                return participants.contains(normalize(guestEmail))
            }
            .sorted { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return lhs.id < rhs.id
            }
    }

    private static func normalize(_ address: String) -> String {
        address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
#endif

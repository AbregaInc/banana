#if DEBUG || MAIL_FIXTURES
import XCTest

final class MailThreadBookingMatchTests: XCTestCase {

    private func person(_ address: String, name: String? = nil, isMe: Bool = false) -> MailPerson {
        MailPerson(name: name, address: address, isMe: isMe, isKnown: true, fromTheirMail: false)
    }

    private func message(
        from: MailPerson,
        to: [MailPerson] = [],
        cc: [MailPerson] = [],
        replyTo: [MailPerson] = []
    ) -> MailMessage {
        MailMessage(
            id: MailMessageID(account: "host@plan.example", message: UUID().uuidString),
            from: from, to: to, cc: cc, bcc: [], replyTo: replyTo,
            deliveredTo: nil, listName: nil, date: Date(timeIntervalSince1970: 1_800_000_000),
            isUnread: false, isMine: from.isMe, firstLine: "Hello", body: .text, attachments: []
        )
    }

    private func conversation(account: String = "host@plan.example", messages: [MailMessage]) -> MailConversation {
        MailConversation(
            id: MailConversationID(account: account, thread: "thread-1"),
            subject: "Booking thread", labels: [],
            inInbox: true, isStarred: false, isImportant: false, isMuted: false,
            snoozedUntil: nil, system: .inbox, messages: messages,
            invite: nil, unsubscribe: nil, draft: nil, newestIsMine: false, appliedThrough: 1
        )
    }

    private func booking(
        id: String,
        guestEmail: String?,
        startOffset: TimeInterval,
        duration: TimeInterval = 1800,
        status: String = "confirmed"
    ) -> MailThreadBookingCandidate {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        return MailThreadBookingCandidate(
            id: id, title: "Intro call",
            start: now.addingTimeInterval(startOffset),
            end: now.addingTimeInterval(startOffset + duration),
            status: status, guestName: "Sam Lee", guestEmail: guestEmail,
            guestPhone: nil, placeKind: "meet", placeDetail: "https://meet.plan.example/room"
        )
    }

    func testMatchesGuestEmailCaseInsensitivelyAcrossParticipantsAndSortsByStart() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let thread = conversation(messages: [
            message(
                from: person("host@plan.example", isMe: true),
                to: [person("other@plan.example")],
                cc: [person("Sam.Lee@Example.COM", name: "Sam Lee")]
            ),
        ])
        let items = [
            booking(id: "later", guestEmail: "sam.lee@example.com", startOffset: 7200),
            booking(id: "earlier", guestEmail: "  SAM.LEE@example.com ", startOffset: 3600, status: "pending"),
            booking(id: "cancelled", guestEmail: "sam.lee@example.com", startOffset: 1800, status: "cancelled"),
            booking(id: "ended", guestEmail: "sam.lee@example.com", startOffset: -3600, duration: 1800),
            booking(id: "unrelated", guestEmail: "nobody@example.com", startOffset: 600),
            booking(id: "self-email", guestEmail: "host@plan.example", startOffset: 900),
            booking(id: "empty-email", guestEmail: "   ", startOffset: 1000),
        ]
        let matched = MailThreadBookingMatch.matching(items, in: thread, now: now)
        XCTAssertEqual(matched.map(\.id), ["earlier", "later"])
    }

    func testMatchesReplyToAndExcludesSelfParticipants() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let thread = conversation(messages: [
            message(
                from: person("host@plan.example", isMe: false),
                to: [person("colleague@plan.example", isMe: true)],
                replyTo: [person("guest@partner.example")]
            ),
        ])
        let items = [
            booking(id: "host-own", guestEmail: "host@plan.example", startOffset: 1200),
            booking(id: "colleague-me", guestEmail: "colleague@plan.example", startOffset: 1400),
            booking(id: "reply-to-guest", guestEmail: "guest@partner.example", startOffset: 1600),
        ]
        let matched = MailThreadBookingMatch.matching(items, in: thread, now: now)
        XCTAssertEqual(matched.map(\.id), ["reply-to-guest"])
    }
}
#endif

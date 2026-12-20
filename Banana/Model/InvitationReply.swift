import Foundation

@MainActor
enum InvitationReply {
    typealias Failure = InvitationReplyFailure

    static func send(_ response: GoogleCalendarRSVP, to meeting: MeetingInfo, accountEmail: String? = nil) async throws {
        guard let id = meeting.eventID else { throw Failure.notInCalendar }
        try CalendarChanges.shared.reply(response, eventID: id, title: meeting.title, account: accountEmail)
    }

    static func decline(_ meeting: MeetingInfo, accountEmail: String? = nil) async throws {
        try InvitationReplyDecline.run(meeting, accountEmail: accountEmail) { eventID, title, account in
            CalendarChanges.shared.decline(eventID: eventID, title: title, account: account)
        }
    }
}

import Foundation

@MainActor
enum InvitationReply {
    enum Failure: LocalizedError {
        case notInCalendar
        var errorDescription: String? { "That event is no longer in your calendar." }
    }

    static func send(_ response: GoogleCalendarRSVP, to meeting: MeetingInfo, accountEmail: String? = nil) async throws {
        guard let id = meeting.eventID else { throw Failure.notInCalendar }
        try CalendarChanges.shared.reply(response, eventID: id, title: meeting.title, account: accountEmail)
    }

    static func decline(_ meeting: MeetingInfo, accountEmail: String? = nil) async {
        guard let id = meeting.eventID else {
            ToastCenter.shared.notify(Failure.notInCalendar.localizedDescription)
            return
        }
        CalendarChanges.shared.decline(eventID: id, title: meeting.title, account: accountEmail)
    }
}

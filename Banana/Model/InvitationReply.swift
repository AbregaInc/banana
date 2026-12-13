import Foundation

@MainActor
enum InvitationReply {
    static func send(_ response: GoogleCalendarRSVP, to meeting: MeetingInfo, accountEmail: String? = nil) async throws {
        try await GoogleCalendarService.shared.respond(to: meeting, with: response, accountEmail: accountEmail)
        await SmartScheduleStore.shared.refreshAgenda()
        await OccurrenceStore.shared.recompute(reason: "replied to an invitation")
    }

    static func decline(_ meeting: MeetingInfo, accountEmail: String? = nil) async {
        guard let id = meeting.eventID else {
            try? await send(.declined, to: meeting, accountEmail: accountEmail)
            return
        }
        await ToastCenter.shared.deferRemoval(
            id: id,
            message: GoogleCalendarRSVP.declined.confirmation(title: meeting.title),
            failure: { "Couldn\u{2019}t decline: \($0)" }
        ) {
            do {
                try await send(.declined, to: meeting, accountEmail: accountEmail)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
    }
}

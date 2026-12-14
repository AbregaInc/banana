import Foundation
import UserNotifications
#if os(macOS)
import AppKit
#endif

@MainActor
enum BookingPushes {
    static func opened(_ notification: UNNotification) {
        let target = BananaService.bookingTarget(notification.request.content.userInfo)
        PlaybackDiagnostics.shared.log("🔔 booking", "opened (\(target?.eventID == nil ? "no event" : "an event")\(target?.cancelled == true ? ", cancelled" : ""))")
        #if os(macOS)
        MacNavigator.shared.section = .plan
        NSApp.activate(ignoringOtherApps: true)
        #else
        ShellNavigation.shared.state.tab = .plan
        #endif
        PlanOpenRequests.shared.pending = target
        Task { @MainActor in await BookingCenter.shared.refreshUpcoming(force: true) }
    }

    static func meeting(for target: BananaService.BookingPushTarget, in occurrences: [Occurrence]? = nil) -> MeetingInfo? {
        guard let calendarID = target.calendarID, let eventID = target.eventID else { return nil }
        return (occurrences ?? OccurrenceStore.shared.occurrences).lazy.compactMap(\.meeting).first { meeting in
            guard let id = meeting.eventID, let route = GoogleCalendarIDs.rawEventRoute(from: id) else { return false }
            return route.calendarID == calendarID && route.eventID == eventID
        }
    }
}

import Foundation

struct MailInviteEvent: Equatable, Sendable {
    static let copyMarker = "bananaInvitationCopy"

    var calendarID: String
    var eventID: String
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var response: GoogleCalendarRSVP?
    var isCopy = false

    var infoID: String { GoogleCalendarIDs.eventInfoID(calendarID: calendarID, eventID: eventID) }

    init(calendarID: String, eventID: String, title: String, start: Date, end: Date, isAllDay: Bool,
         response: GoogleCalendarRSVP?) {
        self.calendarID = calendarID
        self.eventID = eventID
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.response = response
    }

    init?(_ event: GoogleEvent, calendarID: String) {
        let copiedFor = event.extendedProperties?.private?[Self.copyMarker]?.lowercased()
        guard let id = event.id, event.status != "cancelled",
              let me = event.attendees?.first(where: { $0.selfAttendee == true })
                ?? copiedFor.flatMap({ address in event.attendees?.first { $0.email?.lowercased() == address } }),
              let range = GoogleCalendarDates.range(of: event) else { return nil }
        self.calendarID = calendarID
        eventID = id
        title = event.summary ?? ""
        start = range.start
        end = range.end
        isAllDay = range.isAllDay
        response = me.responseStatus.flatMap(GoogleCalendarRSVP.init(rawValue:))
        isCopy = copiedFor != nil
    }

    static func isCopy(_ event: GoogleEvent) -> Bool {
        event.extendedProperties?.private?[copyMarker] != nil
    }

    static func pick(_ events: [GoogleEvent], calendarID: String) -> MailInviteEvent? {
        let found = events.filter { $0.recurringEventId == nil } + events.filter { $0.recurringEventId != nil }
        return found.lazy.compactMap { MailInviteEvent($0, calendarID: calendarID) }.first
    }

    static func lookupQueryItems(iCalUID: String, pageToken: String? = nil) -> [URLQueryItem] {
        var items = [
            URLQueryItem(name: "iCalUID", value: iCalUID),
            URLQueryItem(name: "showHiddenInvitations", value: "true"),
        ]
        if let pageToken {
            items.append(URLQueryItem(name: "pageToken", value: pageToken))
        }
        return items
    }
}

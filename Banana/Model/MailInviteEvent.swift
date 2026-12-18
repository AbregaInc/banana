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
    var isCancelled = false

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

    static func cancelled(calendarID: String, eventID: String) -> MailInviteEvent {
        var event = MailInviteEvent(calendarID: calendarID, eventID: eventID, title: "", start: .distantPast,
                                    end: .distantPast, isAllDay: false, response: nil)
        event.isCancelled = true
        return event
    }

    static func isCopy(_ event: GoogleEvent) -> Bool {
        event.extendedProperties?.private?[copyMarker] != nil
    }

    static func candidates(_ events: [GoogleEvent], recurrenceID: String?) -> [GoogleEvent] {
        guard let recurrenceID else {
            return events.filter { $0.recurringEventId == nil } + events.filter { $0.recurringEventId != nil }
        }
        return events.filter { $0.recurringEventId != nil && isOccurrence($0, recurrenceID) }
    }

    static func cancellation(_ events: [GoogleEvent], recurrenceID: String?) -> GoogleEvent? {
        let series = events.filter { $0.recurringEventId == nil }
        let relevant = recurrenceID == nil ? series : candidates(events, recurrenceID: recurrenceID) + series
        return relevant.first { $0.status == "cancelled" && !isCopy($0) && $0.id != nil }
    }

    static func cancels(_ cancellation: GoogleEvent, sequence: Int) -> Bool {
        cancellation.sequence.map { $0 > sequence } ?? false
    }

    static func isOccurrence(_ event: GoogleEvent, _ recurrenceID: String) -> Bool {
        guard let original = event.originalStartTime, let value = recurrenceID.split(separator: ":").last else { return false }
        if recurrenceID.hasPrefix("RECURRENCE-ID;VALUE=DATE:") {
            return original.date?.replacingOccurrences(of: "-", with: "") == String(value)
        }
        let digits = Array(value)
        guard recurrenceID.hasPrefix("RECURRENCE-ID:"), digits.count == 16, digits[8] == "T", digits[15] == "Z" else { return false }
        let text = String(digits[0..<4]) + "-" + String(digits[4..<6]) + "-" + String(digits[6..<8]) + "T"
            + String(digits[9..<11]) + ":" + String(digits[11..<13]) + ":" + String(digits[13..<15]) + "Z"
        guard let wanted = GoogleCalendarDates.parseRFC3339(text) else { return false }
        return original.dateTime.flatMap(GoogleCalendarDates.parseRFC3339) == wanted
    }

    static func pick(_ events: [GoogleEvent], calendarID: String, recurrenceID: String?, sequence: Int) -> MailInviteEvent? {
        if let live = candidates(events, recurrenceID: recurrenceID).lazy
            .compactMap({ MailInviteEvent($0, calendarID: calendarID) }).first { return live }
        guard let removal = cancellation(events, recurrenceID: recurrenceID), let id = removal.id,
              cancels(removal, sequence: sequence) else { return nil }
        return cancelled(calendarID: calendarID, eventID: id)
    }

    static func lookupQueryItems(iCalUID: String, pageToken: String? = nil) -> [URLQueryItem] {
        var items = [
            URLQueryItem(name: "iCalUID", value: iCalUID),
            URLQueryItem(name: "showHiddenInvitations", value: "true"),
            URLQueryItem(name: "showDeleted", value: "true"),
        ]
        if let pageToken {
            items.append(URLQueryItem(name: "pageToken", value: pageToken))
        }
        return items
    }
}

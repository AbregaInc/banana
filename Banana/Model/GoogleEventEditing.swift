import Foundation

enum GoogleCalendarReminderSelection: Equatable, Codable, Sendable {
    case calendarDefault
    case none
    case custom([Int])
}

enum GoogleEventEditAccess: String, Equatable, Codable, Sendable {
    case full
    case personalOnly
    case readOnly
}

enum GoogleEventEditPolicy {
    static let managedEventTypes: Set<String> = ["birthday", "workingLocation", "fromGmail", "outOfOffice", "focusTime"]

    static func access(calendarWritable: Bool, locked: Bool, organizerIsSelf: Bool?, guestsCanModify: Bool,
                       eventType: String?, isBananaBlock: Bool) -> GoogleEventEditAccess {
        guard !isBananaBlock, calendarWritable else { return .readOnly }
        if let eventType, managedEventTypes.contains(eventType) { return .readOnly }
        if locked { return .personalOnly }
        if organizerIsSelf != false || guestsCanModify { return .full }
        return .personalOnly
    }

    static func notifiesGuests(organizerIsSelf: Bool?, otherGuestCount: Int) -> Bool {
        organizerIsSelf != false && otherGuestCount > 0
    }

    static func notifiesGuests(organizerIsSelf: Bool?, otherGuestCount: Int, guests: GoogleGuestChange) -> Bool {
        !guests.isEmpty || notifiesGuests(organizerIsSelf: organizerIsSelf, otherGuestCount: otherGuestCount)
    }

    static func organizerIsSelf(_ organizer: GoogleEvent.Organizer?) -> Bool? {
        organizer.map { $0.selfOrganizer == true }
    }

    static func isBananaBlock(_ privateProperties: [String: String]?) -> Bool {
        privateProperties?[GoogleBusyBlocks.variantKey] != nil
    }
}

enum GoogleEventEditQuestion: Equatable {
    case none
    case thisOrAll
    case thisFollowingOrAll
    case endSeries
}

enum GoogleEventEditScope {
    static func question(isRecurring: Bool, repeatChanged: Bool, repeatTurnedOff: Bool,
                         otherGuestCount: Int, usesCount: Bool) -> GoogleEventEditQuestion {
        guard isRecurring else { return .none }
        if repeatTurnedOff { return .endSeries }
        if repeatChanged { return .none }
        return otherGuestCount == 0 && !usesCount ? .thisFollowingOrAll : .thisOrAll
    }

    static func scope(forRepeatChangeOnRecurring isRecurring: Bool) -> GoogleCalendarEventScope {
        isRecurring ? .series : .occurrence
    }
}

enum GoogleRecurrenceChange: Equatable, Codable, Sendable {
    case unchanged
    case setRule(String)
    case restore([String])
    case endAfterOccurrence
}

enum GoogleEventPatch {
    struct Fields: Equatable {
        var title: String
        var start: Date
        var end: Date
        var isAllDay: Bool
        var location: String
        var notes: String
        var availability: CalendarEventAvailability
        var reminders: GoogleCalendarReminderSelection?
        var timeZoneID: String?

        func landed(in current: Fields) -> Bool {
            func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
            return trimmed(title) == trimmed(current.title) && start == current.start && end == current.end
                && isAllDay == current.isAllDay && trimmed(location) == trimmed(current.location)
                && trimmed(notes) == trimmed(current.notes) && availability == current.availability
                && (reminders == nil || reminders == current.reminders)
        }
    }

    static func body(_ fields: Fields, access: GoogleEventEditAccess, recurrence: [String]?,
                     isRecurring: Bool, fallbackTimeZoneID: String = TimeZone.current.identifier) -> [String: Any] {
        var body: [String: Any] = [
            "transparency": fields.availability == .free ? "transparent" : "opaque"
        ]
        if let reminders = fields.reminders { body["reminders"] = remindersJSON(reminders) }
        guard access == .full else { return body }

        let repeating = isRecurring || recurrence?.isEmpty == false
        let zone = fields.timeZoneID ?? (repeating ? fallbackTimeZoneID : nil)
        let location = fields.location.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = fields.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        body["summary"] = fields.title.trimmingCharacters(in: .whitespacesAndNewlines)
        body["start"] = dateJSON(fields.start, allDay: fields.isAllDay, timeZoneID: zone)
        body["end"] = dateJSON(fields.end, allDay: fields.isAllDay, timeZoneID: zone)
        body["location"] = location.isEmpty ? NSNull() : location
        body["description"] = notes.isEmpty ? NSNull() : notes
        if let recurrence, !recurrence.isEmpty { body["recurrence"] = recurrence }
        return body
    }

    static func remindersJSON(_ reminders: GoogleCalendarReminderSelection) -> [String: Any] {
        switch reminders {
        case .calendarDefault:
            return ["useDefault": true]
        case .none:
            return ["useDefault": false, "overrides": [[String: Any]]()]
        case .custom(let minutes):
            var seen = Set<Int>()
            let unique = minutes.filter { seen.insert($0).inserted }
            return ["useDefault": false, "overrides": unique.map { ["method": "popup", "minutes": $0] }]
        }
    }

    static func dateJSON(_ date: Date, allDay: Bool, timeZoneID: String?) -> [String: String] {
        if allDay { return ["date": GoogleCalendarDates.dateString(date)] }
        var value = ["dateTime": GoogleCalendarDates.rfc3339(date)]
        if let timeZoneID { value["timeZone"] = timeZoneID }
        return value
    }

    static func canCarryRecurrence(eventID: String, recurringEventID: String?) -> Bool {
        recurringEventID == nil && !eventID.contains("_")
    }

    static func followingSeriesBody(master: [String: Any], fields: Fields, rule: [String],
                                    fallbackTimeZoneID: String = TimeZone.current.identifier) -> [String: Any] {
        let dropped: Set<String> = ["id", "iCalUID", "etag", "htmlLink", "created", "updated", "recurringEventId",
                                    "originalStartTime", "sequence", "organizer", "creator", "attendees",
                                    "conferenceData", "hangoutLink", "kind", "status", "privateCopy", "locked",
                                    "recurrence", "start", "end", "extendedProperties"]
        var body = master.filter { !dropped.contains($0.key) }
        for (key, value) in Self.body(fields, access: .full, recurrence: rule, isRecurring: true,
                                      fallbackTimeZoneID: fallbackTimeZoneID) where !(value is NSNull) {
            body[key] = value
        }
        return body
    }
}

struct GoogleGuestChange: Equatable, Codable, Sendable {
    var adding: [String] = []
    var removing: [String] = []

    var isEmpty: Bool { adding.isEmpty && removing.isEmpty }

    static func savedSuffix(invited: [String], removed: [String]) -> String {
        var parts: [String] = []
        if !invited.isEmpty { parts.append("invited " + ListFormatter.localizedString(byJoining: invited)) }
        if !removed.isEmpty { parts.append("removed " + ListFormatter.localizedString(byJoining: removed)) }
        return parts.isEmpty ? "" : " \u{00B7} " + parts.joined(separator: ", ")
    }
}

enum GoogleGuestPatch {
    static func attendees(_ current: [[String: Any]], change: GoogleGuestChange) -> [[String: Any]]? {
        func address(_ value: Any?) -> String? {
            guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !text.isEmpty else { return nil }
            return text
        }
        let removing = Set(change.removing.compactMap(address))
        var kept: [[String: Any]] = []
        var present = Set<String>()
        var changed = false
        for attendee in current {
            let email = address(attendee["email"])
            let fixed = attendee["organizer"] as? Bool == true || attendee["self"] as? Bool == true
            if let email, removing.contains(email), !fixed {
                changed = true
                continue
            }
            if let email { present.insert(email) }
            kept.append(attendee)
        }
        for email in change.adding.compactMap(address) where isAddress(email) && present.insert(email).inserted {
            kept.append(["email": email])
            changed = true
        }
        return changed ? kept : nil
    }

    static func isAddress(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !text.contains(" ")
    }
}

enum GoogleOwnWrites {
    static func writtenAt(_ id: String, in ownWrites: [String: Date]) -> Date? {
        if let exact = ownWrites[id] { return exact }
        guard let separator = id.lastIndex(of: "_") else { return nil }
        return ownWrites[String(id[..<separator])]
    }
}

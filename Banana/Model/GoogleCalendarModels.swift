import Foundation
import CoreLocation

enum GoogleCalendarEventScope: String, Codable, Sendable, Equatable {
    case occurrence
    case series
    case thisAndFollowing
}

struct GoogleCalendar: Decodable, Identifiable, Hashable {
    var accountEmail: String = ""

    private enum CodingKeys: String, CodingKey {
        case id, summary, summaryOverride, backgroundColor, accessRole, primary, hidden, deleted, dataOwner, conferenceProperties
    }

    let id: String
    let summary: String?
    let summaryOverride: String?
    let backgroundColor: String?
    let accessRole: String?
    let primary: Bool?
    let hidden: Bool?
    let deleted: Bool?
    var dataOwner: String? = nil
    struct ConferenceProperties: Decodable, Hashable {
        let allowedConferenceSolutionTypes: [String]?
    }
    var conferenceProperties: ConferenceProperties? = nil
    var supportsGoogleMeet: Bool {
        isWritable && conferenceProperties?.allowedConferenceSolutionTypes?.contains("hangoutsMeet") == true
    }

    var isOwnedByAccount: Bool {
        if isPrimary { return true }
        let viewer = accountEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let owner = dataOwner?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !owner.isEmpty, !viewer.isEmpty else { return false }
        return owner == viewer
    }

    var reconciliationOwner: String? {
        let owner = dataOwner?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let owner, !owner.isEmpty { return owner }
        guard id.contains("@"), !id.hasSuffix(".calendar.google.com") else { return nil }
        return id.lowercased()
    }

    func blocksTime(overrides: [String: Bool]) -> Bool {
        overrides[id] ?? isOwnedByAccount
    }

    func isVisible(for account: String, excluding excludedIDs: Set<String>) -> Bool {
        !isDeleted && !isHidden && accountEmail.lowercased() == account.lowercased() &&
            !excludedIDs.contains(GoogleCalendarIDs.calendarInfoID(id))
    }

    static func displayOrder(_ first: GoogleCalendar, _ second: GoogleCalendar) -> Bool {
        let order = first.accountEmail.localizedCaseInsensitiveCompare(second.accountEmail)
        if order != .orderedSame { return order == .orderedAscending }
        if first.isPrimary != second.isPrimary { return first.isPrimary }
        return first.displayTitle.localizedCaseInsensitiveCompare(second.displayTitle) == .orderedAscending
    }

    static func availabilitySources(in calendars: [GoogleCalendar], account: String,
                                    excluding excludedIDs: Set<String>, overrides: [String: Bool]) -> [GoogleCalendar] {
        let address = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !address.isEmpty else { return [] }
        return onePerCalendar(calendars.filter {
            $0.isVisible(for: address, excluding: excludedIDs) && $0.blocksTime(overrides: overrides)
        })
    }

    static func onePerCalendar(_ calendars: [GoogleCalendar]) -> [GoogleCalendar] {
        var kept: [String: GoogleCalendar] = [:]
        var order: [String] = []
        for calendar in calendars {
            guard let existing = kept[calendar.id] else {
                kept[calendar.id] = calendar
                order.append(calendar.id)
                continue
            }
            if !existing.isOwnedByAccount && calendar.isOwnedByAccount { kept[calendar.id] = calendar }
        }
        return order.compactMap { kept[$0] }
    }

    var displayTitle: String { summaryOverride?.nilIfEmpty ?? summary?.nilIfEmpty ?? "Calendar" }
    var isPrimary: Bool { primary == true }
    var isHidden: Bool { hidden == true }
    var isDeleted: Bool { deleted == true }
    var isWritable: Bool { accessRole == "owner" || accessRole == "writer" }
}

struct GoogleCalendarListResponse: Decodable {
    let nextPageToken: String?
    let items: [GoogleCalendar]?
}

struct GoogleEventsResponse: Codable {
    let nextPageToken: String?
    let nextSyncToken: String?
    let items: [GoogleEvent]?
}

struct GoogleEvent: Codable {
    struct EventDate: Codable { let date: String?; let dateTime: String?; let timeZone: String? }
    struct Attendee: Codable {
        let email: String?
        let displayName: String?
        let selfAttendee: Bool?
        let organizer: Bool?
        let responseStatus: String?

        private enum CodingKeys: String, CodingKey {
            case email, displayName, organizer
            case selfAttendee = "self"
            case responseStatus
        }
    }
    struct ConferenceData: Codable {
        struct EntryPoint: Codable { let entryPointType: String?; let uri: String? }
        let entryPoints: [EntryPoint]?
        struct CreateRequest: Codable {
            struct Status: Codable { let statusCode: String? }
            let status: Status?
        }
        var createRequest: CreateRequest? = nil
    }
    struct Reminders: Codable {
        struct Override: Codable { let method: String?; let minutes: Int? }
        let useDefault: Bool?
        let overrides: [Override]?
    }

    struct ExtendedProperties: Codable {
        let `private`: [String: String]?
        var shared: [String: String]? = nil
    }

    let id: String?
    let iCalUID: String?
    let extendedProperties: ExtendedProperties?
    let status: String?
    let summary: String?
    let description: String?
    let location: String?
    let transparency: String?
    let hangoutLink: String?
    let start: EventDate?
    let end: EventDate?
    let attendees: [Attendee]?
    let conferenceData: ConferenceData?
    let reminders: Reminders?
    let recurrence: [String]?
    let recurringEventId: String?
    let htmlLink: String?
    let updated: String?
    let locked: Bool?
    let organizer: Organizer?
    let guestsCanModify: Bool?
    let eventType: String?
    let etag: String?
    let originalStartTime: EventDate?
    var creator: Organizer? = nil
    var sequence: Int? = nil

    struct Organizer: Codable {
        let email: String?
        let displayName: String?
        let selfOrganizer: Bool?

        private enum CodingKeys: String, CodingKey {
            case email, displayName
            case selfOrganizer = "self"
        }
    }
}

struct GoogleAPIErrorEnvelope: Decodable {
    struct APIError: Decodable { let message: String? }
    let error: APIError
}

enum GoogleCalendarRSVP: String, Codable, Sendable, Equatable {
    case accepted, declined, tentative

    func confirmation(title: String) -> String {
        let name = title.isEmpty ? "the invitation" : "\u{201C}\(title)\u{201D}"
        switch self {
        case .accepted: return "Going to \(name)"
        case .tentative: return "Maybe for \(name)"
        case .declined: return "Declined \(name)"
        }
    }
}

enum GoogleRSVPPatch {
    static func attendees(_ attendees: [[String: Any]], replying response: GoogleCalendarRSVP) -> [[String: Any]]? {
        guard attendees.contains(where: { $0["self"] as? Bool == true }) else { return nil }
        return attendees.map { attendee in
            guard attendee["self"] as? Bool == true else { return attendee }
            var mine = attendee
            mine["responseStatus"] = response.rawValue
            return mine
        }
    }

    static func attendees(_ attendees: [[String: Any]], address: String,
                          replying response: GoogleCalendarRSVP) -> [[String: Any]]? {
        let address = address.lowercased()
        func isMine(_ attendee: [String: Any]) -> Bool {
            attendee["self"] as? Bool == true || (attendee["email"] as? String)?.lowercased() == address
        }
        guard attendees.contains(where: isMine) else { return nil }
        return attendees.map { attendee in
            guard isMine(attendee) else { return attendee }
            var mine = attendee
            mine["responseStatus"] = response.rawValue
            return mine
        }
    }
}

enum GoogleCalendarIDs {
    static let calendarPrefix = "google-calendar:"
    static let eventPrefix = "google-event:"

    static func calendarInfoID(_ rawID: String) -> String {
        calendarPrefix + Data(rawID.utf8).base64EncodedString()
    }

    static func rawCalendarID(from infoID: String) -> String? {
        guard infoID.hasPrefix(calendarPrefix) else { return nil }
        let encoded = String(infoID.dropFirst(calendarPrefix.count))
        guard let data = Data(base64Encoded: encoded) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func eventInfoID(calendarID: String, eventID: String) -> String {
        eventPrefix
            + Data(calendarID.utf8).base64EncodedString()
            + ":"
            + Data(eventID.utf8).base64EncodedString()
    }

    static func rawEventRoute(from infoID: String) -> (calendarID: String, eventID: String)? {
        guard infoID.hasPrefix(eventPrefix) else { return nil }
        let encoded = infoID.dropFirst(eventPrefix.count)
        guard let separator = encoded.firstIndex(of: ":"),
              let calendarData = Data(base64Encoded: String(encoded[..<separator])),
              let eventData = Data(base64Encoded: String(encoded[encoded.index(after: separator)...])),
              let calendarID = String(data: calendarData, encoding: .utf8),
              let eventID = String(data: eventData, encoding: .utf8) else { return nil }
        return (calendarID, eventID)
    }

    static func isCalendarInfoID(_ id: String?) -> Bool { id?.hasPrefix(calendarPrefix) == true }
    static func isEventInfoID(_ id: String?) -> Bool { id?.hasPrefix(eventPrefix) == true }

    static func recurringMasterEventInfoID(from eventInfoID: String) -> String? {
        guard let route = rawEventRoute(from: eventInfoID),
              let separator = route.eventID.lastIndex(of: "_") else { return nil }
        let master = route.eventID[..<separator]
        let suffix = route.eventID[route.eventID.index(after: separator)...]
        guard !master.isEmpty, isRecurrenceInstanceSuffix(suffix) else { return nil }
        return Self.eventInfoID(calendarID: route.calendarID, eventID: String(master))
    }

    private static func isRecurrenceInstanceSuffix(_ suffix: Substring) -> Bool {
        var remainder = suffix
        if remainder.first == "R" { remainder = remainder.dropFirst() }
        let bytes = Array(remainder.utf8)
        let isDigit: (UInt8) -> Bool = { $0 >= 48 && $0 <= 57 }
        if bytes.count == 8 {
            return bytes.allSatisfy(isDigit)
        }
        if bytes.count == 16 {
            return bytes[0..<8].allSatisfy(isDigit)
                && bytes[8] == UInt8(ascii: "T")
                && bytes[9..<15].allSatisfy(isDigit)
                && bytes[15] == UInt8(ascii: "Z")
        }
        return false
    }
}

enum GoogleCalendarDates {
    static func rfc3339(_ date: Date) -> String {
        fractionalFormatter.string(from: date)
    }

    static func parseRFC3339(_ value: String) -> Date? {
        fastRFC3339(value) ?? fractionalFormatter.date(from: value) ?? wholeSecondFormatter.date(from: value)
    }

    static func fastRFC3339(_ value: String) -> Date? {
        let bytes = Array(value.utf8)
        guard bytes.count <= 40 else { return nil }
        func digits(_ at: Int, _ count: Int) -> Int? {
            guard at + count <= bytes.count else { return nil }
            var n = 0
            for i in at..<(at + count) {
                let d = Int(bytes[i]) - 48
                guard d >= 0, d <= 9 else { return nil }
                n = n * 10 + d
            }
            return n
        }
        func byte(_ at: Int, is options: String) -> Bool {
            at < bytes.count && options.utf8.contains(bytes[at])
        }
        guard bytes.count >= 20,
              let year = digits(0, 4), byte(4, is: "-"),
              let month = digits(5, 2), byte(7, is: "-"),
              let day = digits(8, 2), byte(10, is: "T"),
              let hour = digits(11, 2), byte(13, is: ":"),
              let minute = digits(14, 2), byte(16, is: ":"),
              let second = digits(17, 2),
              (1...12).contains(month), hour < 24, minute < 60, second < 60,
              day >= 1, day <= daysIn(month: month, year: year)
        else { return nil }

        var at = 19
        var fraction = 0.0
        if byte(at, is: ".") {
            at += 1
            var scale = 0.1
            let first = at
            while at < bytes.count, let d = digits(at, 1) {
                fraction += Double(d) * scale
                scale /= 10
                at += 1
            }
            guard at > first else { return nil }
        }
        var offset = 0
        if byte(at, is: "Z") {
            at += 1
        } else if byte(at, is: "+-") {
            let sign = bytes[at] == UInt8(ascii: "-") ? -1 : 1
            guard let offsetHours = digits(at + 1, 2), byte(at + 3, is: ":"),
                  let offsetMinutes = digits(at + 4, 2), offsetHours < 24, offsetMinutes < 60
            else { return nil }
            offset = sign * (offsetHours * 3_600 + offsetMinutes * 60)
            at += 6
        } else {
            return nil
        }
        guard at == bytes.count else { return nil }

        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        let seconds = days * 86_400 + hour * 3_600 + minute * 60 + second - offset
        return Date(timeIntervalSince1970: Double(seconds) + fraction)
    }

    private static func daysIn(month: Int, year: Int) -> Int {
        switch month {
        case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    static func parseDate(_ value: String) -> Date? {
        dateOnlyFormatter.date(from: value)
    }

    static func dateString(_ date: Date) -> String {
        dateOnlyFormatter.string(from: date)
    }

    static func range(of event: GoogleEvent) -> (start: Date, end: Date, isAllDay: Bool)? {
        if let startValue = event.start?.dateTime,
           let endValue = event.end?.dateTime,
           let start = parseRFC3339(startValue),
           let end = parseRFC3339(endValue),
           end > start {
            return (start, end, false)
        }
        if let startValue = event.start?.date,
           let endValue = event.end?.date,
           let start = parseDate(startValue),
           let end = parseDate(endValue),
           end > start {
            return (start, end, true)
        }
        return nil
    }

    private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let wholeSecondFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let dateOnlyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

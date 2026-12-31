import Foundation
import CoreLocation

enum CalendarEventCreationError: LocalizedError {
    case accessDenied
    case noDefaultCalendar
    case calendarUnavailable
    case emptyTitle
    case invalidDuration
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "Banana needs Calendar access to create events. Enable it in Settings and try again."
        case .noDefaultCalendar:
            return "No writable Google calendar found. Check your Google account in Settings, then try again."
        case .calendarUnavailable:
            return "That calendar is no longer available or writable. Choose another calendar and try again."
        case .emptyTitle:
            return "Enter an event name."
        case .invalidDuration:
            return "The event must end after it starts."
        case .saveFailed(let detail):
            return "The calendar couldn’t save this event: \(detail)"
        }
    }
}

enum CalendarEventAvailability: String, CaseIterable, Identifiable, Codable {
    case busy, free, tentative, unavailable

    var id: String { rawValue }
    var title: String {
        switch self {
        case .busy: return "Busy"
        case .free: return "Free"
        case .tentative: return "Tentative"
        case .unavailable: return "Out of office"
        }
    }
}

enum CalendarItemRecurrence: String, CaseIterable, Identifiable, Hashable, Codable {
    case never, daily, weekly, monthly, yearly

    var id: String { rawValue }
    var title: String {
        switch self {
        case .never: return "Never"
        case .daily: return "Every day"
        case .weekly: return "Every week"
        case .monthly: return "Every month"
        case .yearly: return "Every year"
        }
    }
}

struct CalendarEventLocation: Codable, Hashable, Sendable {
    var title: String
    var latitude: Double
    var longitude: Double
    var placeID: String?
}

struct EventAlertPresentation {
    static let newFirstChoices = [-1, 0, 5, 10, 15, 30, 60]
    static let secondChoices = newFirstChoices + [1_440]
    static let editFirstChoices = [-2] + secondChoices

    static func title(for minutes: Int, empty: String = "None") -> String {
        switch minutes {
        case -2: return "Calendar default"
        case -1: return empty
        case 0: return "At start"
        case 60: return "1 hour before"
        case 1_440: return "1 day before"
        default: return "\(minutes) minutes before"
        }
    }

    let first: Int
    let second: Int

    var emptyFirstChoice: String { second < 0 ? "Calendar default" : "None" }
    var hasMatchingTimes: Bool { first >= 0 && first == second }
    var showsSecondInEditor: Bool { first >= 0 || (first == -1 && second >= 0) }

    var notice: String? {
        if hasMatchingTimes { return "Matching times count as one alert." }
        if first == -1 && second >= 0 { return "Only the second alert is set." }
        return nil
    }
}

struct CalendarEventInput: Codable {
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var location: String?
    var notes: String?
    var url: URL?
    var availability: CalendarEventAvailability
    var alertMinutesBefore: Int?
    var structuredLocation: CalendarEventLocation? = nil
    var recurrence: CalendarItemRecurrence = .never
    var recurrenceEnd: Date? = nil
    var secondaryAlertMinutesBefore: Int? = nil
    var recurrenceRules: [String]? = nil
    var attendees: [String]? = nil
    var assistantOperationID: UUID? = nil
    var clientOperationID: UUID? = nil
    var googleMeetRequestID: UUID? = nil
}

struct MeetingInfo: Identifiable {
    var start: Date
    var end: Date?
    var coordinate: CLLocationCoordinate2D?
    var address: String?
    var isVirtual: Bool
    var title: String = "your meeting"
    var eventID: String?
    var joinURL: URL?
    var platform: MeetingPlatform?
    var calendarID: String? = nil
    var showsAsFree: Bool = false
    var isRecurring: Bool = false
    var myResponse: MeetingResponse? = nil
    var othersAllDeclined: Bool = false
    var alsoOnCalendarIDs: [String] = []
    var isAllDay: Bool = false
    var isAvailabilityOnly: Bool = false
    var calendarBlocksTime: Bool = true
    var shouldMirrorBusyTime: Bool { calendarBlocksTime && !showsAsFree && !isAvailabilityOnly }
    var startTimeZone: String? = nil
    var endTimeZone: String? = nil
    var copySources: [String] = []
    var blockingCalendarIDs: [String] = []
    var searchDetails: String? = nil
    var attendees: [MeetingAttendee] = []

    var id: String { eventID ?? "\(Int(start.timeIntervalSince1970))-\(title)" }
    var hasPhysicalLocation: Bool {
        guard !isVirtual else { return false }
        if coordinate != nil { return true }
        guard let address, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !Self.isDialIn(address) && !Self.isNonPhysicalPlaceholder(address)
    }

    var hasDialInLocation: Bool {
        coordinate == nil && address.map(Self.isDialIn) == true
    }

    private static let nonPhysicalExact: Set<String> = [
        "tbd", "tba", "tbc", "n/a", "na", "none", "online", "remote", "virtual",
        "phone", "phone call", "call", "video", "video call", "zoom", "zoom meeting",
        "google meet", "meet", "teams", "microsoft teams", "microsoft teams meeting",
        "facetime", "slack", "slack huddle", "whatsapp", "webex", "skype", "discord"
    ]
    private static let internalRoomPattern = try! NSRegularExpression(
        pattern: #"(?i)^(?:(?:conf(?:erence)?|meeting|board)\s+)?(?:room|desk|cubicle|booth)\s+[a-z0-9][a-z0-9\-/ .]{0,16}$|^(?:call|zoom|meet|teams|phone)\s+[a-z][a-z .'-]{1,32}$"#
    )

    static func isNonPhysicalPlaceholder(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 120 else { return false }
        guard value.contains(where: { $0.isLetter || $0.isNumber }) else { return true }
        let lower = value.lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        if nonPhysicalExact.contains(lower) { return true }
        let range = NSRange(value.startIndex..., in: value)
        return internalRoomPattern.firstMatch(in: value, range: range) != nil
    }

    private static let dialInPattern = try! NSRegularExpression(
        pattern: #"(?i)^(?:(?:tel(?:ephone)?|phone|call|dial[ -]?in)\s*:?\s*)?(\+?[\p{Nd}(][\p{Nd}()\s.\-–‑]*)(?:\s*(?:x|ext\.?|;ext=|,|#)\s*[\p{Nd},#*]+)?$"#
    )
    private static let numericPlacePattern = try! NSRegularExpression(
        pattern: #"^(?:\d{5}[- ]\d{4}|[+-]?\d{1,2}\.\d+\s*,?\s+[+-]?\d{1,3}\.\d+)$"#
    )

    static func isDialIn(_ text: String) -> Bool {
        guard text.utf8.count <= 160, text.contains(where: \.isNumber) else { return false }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(value.startIndex..., in: value)
        guard let match = dialInPattern.firstMatch(in: value, range: range),
              let number = Range(match.range(at: 1), in: value),
              numericPlacePattern.firstMatch(in: value, range: range) == nil else { return false }
        let digits = value[number].reduce(0) { $0 + ($1.isNumber ? 1 : 0) }
        return digits >= 7 && (digits >= 10 || !value.allSatisfy(\.isNumber))
    }
}

struct MeetingAttendee: Codable, Hashable, Sendable {
    var email: String
    var name: String? = nil
    var responseStatus: String? = nil
    var isOrganizer: Bool = false
    var isCurrentUser: Bool = false
}

enum MeetingResponse: String, Codable, Hashable, Sendable {
    case accepted, tentative, needsAction

    init?(googleStatus: String?) {
        switch googleStatus {
        case "accepted": self = .accepted
        case "tentative": self = .tentative
        case "needsAction": self = .needsAction
        default: return nil
        }
    }
}

extension MeetingInfo: Codable {
    private enum CodingKeys: String, CodingKey {
        case start, end, lat, lon, address, isVirtual, title, eventID, joinURL, platform, calendarID
        case calendarBlocksTime, showsAsFree, isRecurring, myResponse, othersAllDeclined, alsoOnCalendarIDs, isAllDay, isAvailabilityOnly, startTimeZone, endTimeZone
        case copySources, blockingCalendarIDs, searchDetails, attendees
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let lat = try c.decodeIfPresent(Double.self, forKey: .lat)
        let lon = try c.decodeIfPresent(Double.self, forKey: .lon)
        self.init(start: try c.decode(Date.self, forKey: .start),
                  end: try c.decodeIfPresent(Date.self, forKey: .end),
                  coordinate: (lat != nil && lon != nil) ? CLLocationCoordinate2D(latitude: lat!, longitude: lon!) : nil,
                  address: try c.decodeIfPresent(String.self, forKey: .address),
                  isVirtual: try c.decode(Bool.self, forKey: .isVirtual),
                  title: try c.decodeIfPresent(String.self, forKey: .title) ?? "your meeting",
                  eventID: try c.decodeIfPresent(String.self, forKey: .eventID),
                  joinURL: try c.decodeIfPresent(URL.self, forKey: .joinURL),
                  platform: try c.decodeIfPresent(MeetingPlatform.self, forKey: .platform),
                  calendarID: try c.decodeIfPresent(String.self, forKey: .calendarID),
                  showsAsFree: try c.decodeIfPresent(Bool.self, forKey: .showsAsFree) ?? false,
                  isRecurring: try c.decodeIfPresent(Bool.self, forKey: .isRecurring) ?? false,
                  myResponse: try c.decodeIfPresent(MeetingResponse.self, forKey: .myResponse),
                  othersAllDeclined: try c.decodeIfPresent(Bool.self, forKey: .othersAllDeclined) ?? false,
                  alsoOnCalendarIDs: try c.decodeIfPresent([String].self, forKey: .alsoOnCalendarIDs) ?? [],
                  isAllDay: try c.decodeIfPresent(Bool.self, forKey: .isAllDay) ?? false,
                  isAvailabilityOnly: try c.decodeIfPresent(Bool.self, forKey: .isAvailabilityOnly) ?? false,
                  calendarBlocksTime: try c.decodeIfPresent(Bool.self, forKey: .calendarBlocksTime) ?? true,
                  startTimeZone: try c.decodeIfPresent(String.self, forKey: .startTimeZone),
                  endTimeZone: try c.decodeIfPresent(String.self, forKey: .endTimeZone),
                  copySources: try c.decodeIfPresent([String].self, forKey: .copySources) ?? [],
                  blockingCalendarIDs: try c.decodeIfPresent([String].self, forKey: .blockingCalendarIDs) ?? [],
                  searchDetails: try c.decodeIfPresent(String.self, forKey: .searchDetails),
                  attendees: try c.decodeIfPresent([MeetingAttendee].self, forKey: .attendees) ?? [])
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(start, forKey: .start)
        try c.encodeIfPresent(end, forKey: .end)
        try c.encodeIfPresent(coordinate?.latitude, forKey: .lat)
        try c.encodeIfPresent(coordinate?.longitude, forKey: .lon)
        try c.encodeIfPresent(address, forKey: .address)
        try c.encode(isVirtual, forKey: .isVirtual)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(eventID, forKey: .eventID)
        try c.encodeIfPresent(joinURL, forKey: .joinURL)
        try c.encodeIfPresent(platform, forKey: .platform)
        try c.encodeIfPresent(calendarID, forKey: .calendarID)
        try c.encode(calendarBlocksTime, forKey: .calendarBlocksTime)
        try c.encode(showsAsFree, forKey: .showsAsFree)
        try c.encode(isRecurring, forKey: .isRecurring)
        try c.encodeIfPresent(myResponse, forKey: .myResponse)
        if othersAllDeclined { try c.encode(othersAllDeclined, forKey: .othersAllDeclined) }
        if !alsoOnCalendarIDs.isEmpty { try c.encode(alsoOnCalendarIDs, forKey: .alsoOnCalendarIDs) }
        if isAllDay { try c.encode(isAllDay, forKey: .isAllDay) }
        if isAvailabilityOnly { try c.encode(isAvailabilityOnly, forKey: .isAvailabilityOnly) }
        try c.encodeIfPresent(startTimeZone, forKey: .startTimeZone)
        try c.encodeIfPresent(endTimeZone, forKey: .endTimeZone)
        if !copySources.isEmpty { try c.encode(copySources, forKey: .copySources) }
        try c.encodeIfPresent(searchDetails, forKey: .searchDetails)
        if !blockingCalendarIDs.isEmpty { try c.encode(blockingCalendarIDs, forKey: .blockingCalendarIDs) }
        if !attendees.isEmpty { try c.encode(attendees, forKey: .attendees) }
    }
}

extension MeetingInfo: Hashable {
    static func == (a: MeetingInfo, b: MeetingInfo) -> Bool {
        a.start == b.start && a.end == b.end
            && a.coordinate?.latitude == b.coordinate?.latitude
            && a.coordinate?.longitude == b.coordinate?.longitude
            && a.address == b.address && a.isVirtual == b.isVirtual && a.title == b.title
            && a.eventID == b.eventID && a.joinURL == b.joinURL && a.platform == b.platform
            && a.calendarID == b.calendarID && a.showsAsFree == b.showsAsFree
            && a.calendarBlocksTime == b.calendarBlocksTime
            && a.isRecurring == b.isRecurring
            && a.myResponse == b.myResponse && a.othersAllDeclined == b.othersAllDeclined
            && a.alsoOnCalendarIDs == b.alsoOnCalendarIDs && a.isAllDay == b.isAllDay && a.isAvailabilityOnly == b.isAvailabilityOnly
            && a.startTimeZone == b.startTimeZone && a.endTimeZone == b.endTimeZone
            && a.searchDetails == b.searchDetails
            && a.copySources == b.copySources && a.blockingCalendarIDs == b.blockingCalendarIDs
            && a.attendees == b.attendees
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(start); hasher.combine(end)
        hasher.combine(coordinate?.latitude); hasher.combine(coordinate?.longitude)
        hasher.combine(address); hasher.combine(isVirtual); hasher.combine(title)
        hasher.combine(eventID); hasher.combine(joinURL); hasher.combine(platform)
        hasher.combine(calendarBlocksTime); hasher.combine(calendarID); hasher.combine(showsAsFree); hasher.combine(isRecurring)
        hasher.combine(myResponse); hasher.combine(othersAllDeclined); hasher.combine(alsoOnCalendarIDs)
        hasher.combine(isAllDay); hasher.combine(isAvailabilityOnly)
        hasher.combine(startTimeZone); hasher.combine(endTimeZone)
        hasher.combine(searchDetails); hasher.combine(copySources); hasher.combine(blockingCalendarIDs)
        hasher.combine(attendees)
    }
}

struct TravelEvent {
    let title: String
    let location: String?
    let notes: String?
    let coordinate: CLLocationCoordinate2D?
    let start: Date
    let end: Date
    let isAllDay: Bool
    let timeZone: TimeZone?
}

struct CalendarBusyInterval {
    let calendarID: String
    let start: Date
    let end: Date
    let isAppWritten: Bool
    let appMarkerScheme: String?
    let appItemID: String?
}

struct CalendarSyncedTravelBlock {
    let appItemID: String
    let title: String
    let start: Date
    let end: Date
    var spansByVariant: [String: DateInterval] = [:]
}

struct CalendarEventWindow {
    let meetings: [MeetingInfo]
    let busyIntervals: [CalendarBusyInterval]
    let travelEvents: [TravelEvent]
    let syncedTravelBlocks: [CalendarSyncedTravelBlock]
    var allDayEvents: [MeetingInfo] = []

    static let empty = CalendarEventWindow(
        meetings: [], busyIntervals: [], travelEvents: [], syncedTravelBlocks: [])
}

struct CalendarSourceInfo: Identifiable, Hashable {
    enum Provider: String, Hashable {
        case apple
        case google
    }

    let id: String
    let title: String
    let colorHex: String?
    let sourceID: String
    let sourceTitle: String
    let isDefault: Bool
    let provider: Provider
    var supportsGoogleMeet: Bool = false
}

struct CalendarEventTemplate: Identifiable, Codable, Hashable, Sendable {
    let title: String
    let durationMinutes: Int
    let location: String?
    let structuredLocation: CalendarEventLocation?
    let calendarID: String
    let useCount: Int

    var id: String { title.lowercased() }

    static func build(from meetings: [MeetingInfo], writableCalendarIDs: Set<String>,
                      limit: Int = 60) -> [CalendarEventTemplate] {
        struct Aggregate {
            var template: CalendarEventTemplate
            var latest: Date
            var count: Int
        }
        var byTitle: [String: Aggregate] = [:]
        for meeting in meetings {
            guard let calendarID = meeting.calendarID, writableCalendarIDs.contains(calendarID),
                  let end = meeting.end, end > meeting.start else { continue }
            let title = meeting.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let key = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            let template = CalendarEventTemplate(
                title: title,
                durationMinutes: max(15, Int(end.timeIntervalSince(meeting.start) / 60)),
                location: meeting.address,
                structuredLocation: nil,
                calendarID: calendarID,
                useCount: 1)
            if var existing = byTitle[key] {
                existing.count += 1
                if meeting.start > existing.latest {
                    existing.template = template
                    existing.latest = meeting.start
                }
                byTitle[key] = existing
            } else {
                byTitle[key] = Aggregate(template: template, latest: meeting.start, count: 1)
            }
        }
        return byTitle.values
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.latest > $1.latest
            }
            .prefix(limit)
            .map {
                CalendarEventTemplate(
                    title: $0.template.title,
                    durationMinutes: $0.template.durationMinutes,
                    location: $0.template.location,
                    structuredLocation: $0.template.structuredLocation,
                    calendarID: $0.template.calendarID,
                    useCount: $0.count)
            }
    }
}

enum CalendarEditSpan: String, Codable, Sendable, Equatable {
    case thisEvent
    case futureEvents
    case allEvents

    var googleScope: GoogleCalendarEventScope {
        switch self {
        case .thisEvent: return .occurrence
        case .futureEvents: return .thisAndFollowing
        case .allEvents: return .series
        }
    }
}

#if DEBUG
extension MeetingInfo {
    static var detailPreview: MeetingInfo {
        let start = Date().addingTimeInterval(3_600)
        var meeting = MeetingInfo(start: start, end: start.addingTimeInterval(45 * 60), coordinate: nil,
                                  address: "Chelsea Piers Fitness, 62 Chelsea Piers, New York, NY 10011",
                                  isVirtual: false, title: "Design review with Sam",
                                  joinURL: URL(string: "https://meet.google.com/abc-defg-hij"), platform: .meet)
        meeting.myResponse = .needsAction
        return meeting
    }
}
#endif

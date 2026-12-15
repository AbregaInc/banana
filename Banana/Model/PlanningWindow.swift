import Foundation

struct PlanningWindow<Row: Codable & Equatable, Meeting: Codable & Equatable>: Codable {
    var start: Date
    var end: Date
    var base: [Row]
    var localMeetings: [Meeting] = []
    var googleMeetings: [Meeting] = []
    var localExtras: [Row] = []
    var googleExtras: [Row] = []
    var googleAllDay: [Meeting]?
    var localUpdatedAt: Date?
    var googleUpdatedAt: Date?
    var googleReadSequence: UInt64 = 0

    private enum CodingKeys: String, CodingKey {
        case start, end, base, localMeetings, googleMeetings, localExtras, googleExtras, googleAllDay
        case localUpdatedAt, googleUpdatedAt
    }

    static func opening(from start: Date, to end: Date, base: [Row], keeping known: Self?) -> Self {
        var window = known ?? Self(start: start, end: end, base: base)
        window.start = start
        window.end = end
        window.base = base
        return window
    }

    func hasSameContent(as other: Self) -> Bool {
        start == other.start && end == other.end && base == other.base
            && localMeetings == other.localMeetings && googleMeetings == other.googleMeetings
            && localExtras == other.localExtras && googleExtras == other.googleExtras
            && (googleAllDay ?? []) == (other.googleAllDay ?? [])
    }

    var mostRecentUpdate: Date {
        max(localUpdatedAt ?? .distantPast, googleUpdatedAt ?? .distantPast)
    }
}

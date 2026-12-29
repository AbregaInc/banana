import Foundation

enum AllDayEvents {
    static func shows(calendarID: String, isOwner: Bool, hidden: Set<String>, shown: Set<String>) -> Bool {
        !hidden.contains(calendarID)
    }

    struct Choice: Equatable, Sendable {
        var hidden: Set<String> = []
        var shown: Set<String> = []
        var hiddenTitles: Set<String> = []
        var showsBirthdays = true
    }

    static func timeText(from start: Date, to end: Date?, calendar: Calendar = .current) -> String {
        let count = days(from: start, to: end ?? start.addingTimeInterval(86_400), calendar: calendar).count
        return count > 1 ? "All day \u{00B7} \(count) days" : "All day"
    }

    static func lastsADayOrLonger(from start: Date, to end: Date, calendar: Calendar = .current) -> Bool {
        guard end.timeIntervalSince(start) >= 82_800,
              let nextDay = calendar.date(byAdding: .day, value: 1, to: start) else { return false }
        return end >= nextDay
    }

    static func spokenSpan(from start: Date, to end: Date) -> String {
        let style = Date.FormatStyle.dateTime.month().day().hour().minute()
        return "from \(start.formatted(style)) to \(end.formatted(style))"
    }

    static func busyFirst<Event>(_ events: [Event], blocks: (Event) -> Bool) -> [Event] {
        events.filter(blocks) + events.filter { !blocks($0) }
    }

    static func fitting<Event>(_ events: [Event], limit: Int) -> (shown: [Event], more: Int) {
        (Array(events.prefix(limit)), max(0, events.count - limit))
    }

    static func titleKey(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func isHidden(title: String, eventType: String?, choice: Choice) -> Bool {
        (!choice.showsBirthdays && eventType == "birthday") || choice.hiddenTitles.contains(titleKey(title))
    }

    static let statusEventTypes: Set<String> = ["workingLocation"]

    static func isEvent(eventType: String?) -> Bool {
        !statusEventTypes.contains(eventType ?? "default")
    }

    static func days(from start: Date, to end: Date, calendar: Calendar = .current) -> [Date] {
        var days: [Date] = []
        var day = calendar.startOfDay(for: start)
        while day < end, days.count < 62 {
            days.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return days
    }
}

import Foundation

struct AgendaEventTiming {
    let start: Date
    let end: Date
    let now: Date

    var ongoing: Bool { start <= now && now < end }
    var displayDay: Date { ongoing ? now : start }

    func dayLabel(relativeTo reference: Date, calendar: Calendar = .current) -> String? {
        guard !calendar.isDate(displayDay, inSameDayAs: reference) else { return nil }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(displayDay, inSameDayAs: tomorrow) {
            return "Tomorrow"
        }
        var style = Date.FormatStyle().month(.abbreviated).day()
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return displayDay.formatted(style)
    }

    func heading(calendar: Calendar = .current) -> String {
        dayLabel(relativeTo: now, calendar: calendar) ?? (ongoing ? "Now" : "Next")
    }

    func upcomingDeparture(_ leave: Date?) -> Date? {
        guard let leave, now < leave, leave < start else { return nil }
        return leave
    }
}

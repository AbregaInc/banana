import Foundation

enum ReminderRollover {
    static func current(storedDue: Date, recurrence: CalendarItemRecurrence, now: Date,
                        calendar: Calendar = .current) -> (due: Date, missed: Int) {
        guard let component = recurrence.calendarComponent else { return (storedDue, 0) }
        func instance(_ k: Int) -> Date? { calendar.date(byAdding: component, value: k, to: storedDue) }
        func begun(_ date: Date) -> Bool { calendar.startOfDay(for: date) <= now }
        var k = 0
        let behind = calendar.dateComponents([component], from: storedDue, to: now).value(for: component) ?? 0
        if behind > 1 { k = behind - 1 }
        if let due = instance(k), !begun(due) { k = 0 }
        while let next = instance(k + 1), begun(next) { k += 1 }
        return (instance(k) ?? storedDue, k)
    }

    static func occurrenceID(reminder: String, instanceDue: Date?) -> String {
        instanceDue.map { "task:\(reminder):\(Int($0.timeIntervalSinceReferenceDate))" } ?? "task:\(reminder)"
    }

    static func instanceDue(occurrenceID id: String) -> Date? {
        let parts = id.split(separator: ":")
        guard parts.count == 3, parts[0] == "task", let seconds = Int(parts[2]) else { return nil }
        return Date(timeIntervalSinceReferenceDate: TimeInterval(seconds))
    }

    static func next(after instanceDue: Date, recurrence: CalendarItemRecurrence,
                     calendar: Calendar = .current) -> Date? {
        recurrence.calendarComponent.flatMap { calendar.date(byAdding: $0, value: 1, to: instanceDue) }
    }
}

extension CalendarItemRecurrence {
    var calendarComponent: Calendar.Component? {
        switch self {
        case .never: return nil
        case .daily: return .day
        case .weekly: return .weekOfYear
        case .monthly: return .month
        case .yearly: return .year
        }
    }
}

struct ReminderMissed: Hashable, Codable {
    var count: Int
    var every: CalendarItemRecurrence

    var text: String {
        switch (every, count) {
        case (.daily, 1): return "Missed yesterday"
        case (.daily, _): return "Missed \(count) days"
        case (.weekly, 1): return "Missed last week"
        case (.weekly, _): return "Missed \(count) weeks"
        case (.monthly, 1): return "Missed last month"
        case (.monthly, _): return "Missed \(count) months"
        case (.yearly, 1): return "Missed last year"
        case (.yearly, _): return "Missed \(count) years"
        case (.never, _): return "Missed"
        }
    }
}

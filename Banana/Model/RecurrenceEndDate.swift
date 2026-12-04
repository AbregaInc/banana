import Foundation

enum RecurrenceEndDate {

    static func firstExcludedInstant(lastDayIncluded: Date, calendar: Calendar = .current) -> Date {
        let startOfDay = calendar.startOfDay(for: lastDayIncluded)
        return calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? startOfDay
    }

    static func lastIncludedInstant(lastDayIncluded: Date, calendar: Calendar = .current) -> Date {
        firstExcludedInstant(lastDayIncluded: lastDayIncluded, calendar: calendar)
            .addingTimeInterval(-1)
    }
}

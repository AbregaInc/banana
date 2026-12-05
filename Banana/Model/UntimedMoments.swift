import Foundation

enum UntimedMoments {
    static func isDue(start: Date, done: Bool, skipped: Bool, now: Date = Date(),
                      calendar: Calendar = .current) -> Bool {
        !done && !skipped && calendar.isDate(start, inSameDayAs: now) && start <= now
    }

    static func shows(start: Date, completed: Bool, skipped: Bool, workedOut: Bool,
                      now: Date = Date(), calendar: Calendar = .current) -> Bool {
        isDue(start: start, done: completed || workedOut, skipped: skipped, now: now, calendar: calendar)
    }
}

import Foundation

enum MorningBriefingSchedule {
    static let lastShownKey = "morningBriefing.lastShownDay"

    static let beforeWake: TimeInterval = 30 * 60
    static let afterWake: TimeInterval = 5 * 60 * 60
    static let fallbackStartHour = 4
    static let fallbackEndHour = 12

    static func shouldShow(now: Date, plannedWake: Date?, lastShownDay: String?,
                           hasContent: @autoclosure () -> Bool,
                           calendar: Calendar = .current) -> Bool {
        guard dayKey(now, calendar: calendar) != lastShownDay else { return false }
        let (start, end) = window(for: now, plannedWake: plannedWake, calendar: calendar)
        return now >= start && now < end && hasContent()
    }

    static func window(for now: Date, plannedWake: Date?, calendar: Calendar = .current) -> (Date, Date) {
        if let wake = plannedWake, calendar.isDate(wake, inSameDayAs: now) {
            return (wake.addingTimeInterval(-beforeWake), wake.addingTimeInterval(afterWake))
        }
        let day = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .hour, value: fallbackStartHour, to: day) ?? day
        let end = calendar.date(byAdding: .hour, value: fallbackEndHour, to: day) ?? day
        return (start, end)
    }

    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    static func lastShownDay(_ defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: lastShownKey)
    }

    static func markShown(_ date: Date, calendar: Calendar = .current, defaults: UserDefaults = .standard) {
        defaults.set(dayKey(date, calendar: calendar), forKey: lastShownKey)
    }
}

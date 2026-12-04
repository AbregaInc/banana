import Foundation

enum OutstandingReminders {
    static func line<Item>(untimed: [Item], overdue: [Item], isToday: Bool,
                           id: (Item) -> String, due: (Item) -> Date) -> [Item] {
        guard isToday else { return untimed }
        let late = overdue.sorted { due($0) < due($1) }
        let lateIDs = Set(late.map(id))
        return late + untimed.filter { !lateIDs.contains(id($0)) }
    }

    static func leavesTheGrid(overdueReminder: Bool, onToday: Bool, lineIsTodays: Bool) -> Bool {
        overdueReminder && onToday && lineIsTodays
    }

    static func since(_ due: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: due),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ...0: return "Overdue"
        case 1: return "since yesterday"
        case 2...6:
            var style = Date.FormatStyle.dateTime.weekday(.abbreviated)
            style.calendar = calendar
            style.timeZone = calendar.timeZone
            return "since \(due.formatted(style))"
        default:
            var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
            style.calendar = calendar
            style.timeZone = calendar.timeZone
            return "since \(due.formatted(style))"
        }
    }
}

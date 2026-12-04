import Foundation

enum RoutineEditorValues {
    static func date(hour: Int, minute: Int, on day: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    static func clock(of date: Date, calendar: Calendar = .current) -> (hour: Int, minute: Int) {
        (calendar.component(.hour, from: date), calendar.component(.minute, from: date))
    }

    static func days(_ weekdays: [Int]) -> Set<EventRepeat.Weekday> {
        Set(weekdays.compactMap(EventRepeat.Weekday.init(rawValue:)))
    }

    static func weekdays(_ days: Set<EventRepeat.Weekday>) -> [Int] {
        days.map(\.rawValue).sorted()
    }
}

import Foundation

enum WakeFollowing {
    typealias Clock = (hour: Int, minute: Int)

    static func start(on day: Date, plannedWake: Date?, wakeRoutine: Clock?, own: Clock,
                      minutesAfter: Int, calendar: Calendar = .current) -> Date? {
        let wake = plannedWake
            ?? wakeRoutine.flatMap { calendar.date(bySettingHour: $0.hour, minute: $0.minute, second: 0, of: day) }
        if let wake { return wake.addingTimeInterval(TimeInterval(max(0, minutesAfter) * 60)) }
        return calendar.date(bySettingHour: own.hour, minute: own.minute, second: 0, of: day)
    }

    static func describe(minutesAfter: Int) -> String {
        minutesAfter > 0 ? "\(minutesAfter) min after you wake up" : "When you wake up"
    }

    static let minuteChoices = [5, 10, 15, 20, 30, 45, 60, 90]
}

import Foundation

enum TimeSlot {
    static let stepMinutes = 15
    static let count = (24 * 60) / stepMinutes

    static let all: [Int] = Array(stride(from: 0, to: 24 * 60, by: stepMinutes))

    static func hour(_ minutesOfDay: Int) -> Int { minutesOfDay / 60 }
    static func minute(_ minutesOfDay: Int) -> Int { minutesOfDay % 60 }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    static func formatted(_ minutesOfDay: Int) -> String {
        var comps = DateComponents()
        comps.hour = hour(minutesOfDay)
        comps.minute = minute(minutesOfDay)
        let date = Calendar.current.date(from: comps) ?? Date()
        return formatter.string(from: date)
    }

    static func isHourStart(_ minutesOfDay: Int) -> Bool { minute(minutesOfDay) == 0 }
}

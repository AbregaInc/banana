import Foundation

enum CalendarRefreshPace {
    static let inFront: TimeInterval = 2 * 60
    static let away: TimeInterval = 5 * 60
    static let awayInLowPower: TimeInterval = 25 * 60
    static let fullPassAge: TimeInterval = 2 * 3_600

    static func interval(inFront: Bool, lowPower: Bool) -> TimeInterval {
        if inFront { return Self.inFront }
        return lowPower ? awayInLowPower : away
    }

    static func remaining(last: Date?, now: Date, inFront: Bool, lowPower: Bool) -> TimeInterval {
        guard let last else { return 0 }
        return max(0, interval(inFront: inFront, lowPower: lowPower) - now.timeIntervalSince(last))
    }

    enum Look: Equatable { case nothing, fullPass }

    static func afterLook(changed: Bool?, lastFullPass: Date?, now: Date) -> Look {
        guard let changed else { return .nothing }
        if changed { return .fullPass }
        guard let lastFullPass else { return .fullPass }
        return now.timeIntervalSince(lastFullPass) >= fullPassAge ? .fullPass : .nothing
    }

    struct Seen: Equatable {
        private(set) var serial = 0
        mutating func isNews(_ current: Int) -> Bool {
            defer { serial = current }
            return current != serial
        }
    }

    static let lastFullPassKey = "calendarLastFullPassAt"
}

import Foundation

enum BookingGrid {
    static let startStepMinutes = 30

    static let dragStepMinutes = 15

    static func snappedEndMinutes(_ rawMinutes: Double) -> Int {
        let step = Double(dragStepMinutes)
        return Int(ceil(max(0, rawMinutes) / step) * step)
    }

    static func snappedEnd(on day: Date,
                           atY y: CGFloat,
                           hourHeight: CGFloat,
                           calendar: Calendar = .current) -> Date {
        guard hourHeight > 0 else { return calendar.startOfDay(for: day) }
        let minutes = min(24 * 60, snappedEndMinutes(Double(max(0, y) / hourHeight) * 60))
        return CalendarDayClockGeometry(day: day, calendar: calendar, startHour: 0, hourHeight: hourHeight)
            .date(forWallMinutes: minutes)
    }

    static let lastStartMinuteOfDay = 23 * 60 + 30

    enum Rounding {
        case nearest
        case down
    }

    static func snappedStartMinutes(_ rawMinutes: Double, rounding: Rounding) -> Int {
        let step = Double(startStepMinutes)
        let slots = max(0, rawMinutes) / step
        let snapped = rounding == .down ? floor(slots) : slots.rounded()
        return min(lastStartMinuteOfDay, Int(snapped * step))
    }

    static func snappedStartMinutes(atY y: CGFloat, hourHeight: CGFloat, rounding: Rounding) -> Int {
        guard hourHeight > 0 else { return 0 }
        return snappedStartMinutes(Double(max(0, y) / hourHeight) * 60, rounding: rounding)
    }

    static func snappedStart(on day: Date,
                             atY y: CGFloat,
                             hourHeight: CGFloat,
                             rounding: Rounding,
                             calendar: Calendar = .current) -> Date {
        let minutes = snappedStartMinutes(atY: y, hourHeight: hourHeight, rounding: rounding)
        guard hourHeight > 0 else { return calendar.startOfDay(for: day) }
        return CalendarDayClockGeometry(day: day, calendar: calendar, startHour: 0, hourHeight: hourHeight)
            .date(forWallMinutes: minutes)
    }
}

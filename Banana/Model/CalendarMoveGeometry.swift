import Foundation

enum CalendarMoveGeometry {
    static func start(original: Date, dayShift: Int, minutes: Double,
                      calendar: Calendar) -> Date? {
        guard minutes.isFinite else { return nil }
        guard let base = dayShift == 0 ? original
            : calendar.date(byAdding: .day, value: dayShift, to: original) else { return nil }
        return base.addingTimeInterval((minutes / 5).rounded() * 5 * 60)
    }

    static func end(originalStart: Date, originalEnd: Date, displayedStart: Date) -> Date {
        originalEnd.addingTimeInterval(displayedStart.timeIntervalSince(originalStart))
    }
}

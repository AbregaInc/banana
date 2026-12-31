import Foundation
import CoreGraphics

struct CalendarDayClockGeometry {
    let calendar: Calendar
    let start: Date
    let end: Date
    let startHour: Int
    let hourHeight: CGFloat

    init(day: Date, calendar: Calendar, startHour: Int, hourHeight: CGFloat) {
        precondition((0...24).contains(startHour) && hourHeight.isFinite && hourHeight > 0)
        self.calendar = calendar
        start = calendar.startOfDay(for: day)
        end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        self.startHour = startHour
        self.hourHeight = hourHeight
    }

    func boundary(_ hour: Int) -> Date {
        precondition((0...24).contains(hour))
        if hour == 24 { return end }
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: start) ?? start
    }

    func y(_ date: Date) -> CGFloat {
        if date <= start { return -CGFloat(startHour) * hourHeight }
        if date >= end { return CGFloat(24 - startHour) * hourHeight }
        let components = calendar.dateComponents([.hour, .minute, .second], from: date)
        let hours = CGFloat(components.hour ?? 0)
            + CGFloat(components.minute ?? 0) / 60
            + CGFloat(components.second ?? 0) / 3_600
        return (hours - CGFloat(startHour)) * hourHeight
    }

    func date(forWallMinutes minutes: Int) -> Date {
        let clamped = max(0, min(24 * 60, minutes))
        if clamped == 24 * 60 { return end }
        let hour = clamped / 60
        let minute = clamped % 60
        if let exact = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: start) {
            return exact
        }
        var components = calendar.dateComponents([.year, .month, .day], from: start)
        components.hour = hour
        components.minute = minute
        components.second = 0
        return calendar.date(from: components) ?? start.addingTimeInterval(TimeInterval(clamped * 60))
    }

    func date(atY y: CGFloat, stepMinutes: Int = 1, maxMinutes: Int = 23 * 60 + 55) -> Date {
        let raw = Double(y / hourHeight) * 60 + Double(startHour * 60)
        let step = max(1, stepMinutes)
        let snapped = Int((max(0, raw) / Double(step)).rounded()) * step
        return date(forWallMinutes: min(maxMinutes, snapped))
    }
}

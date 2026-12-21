import Foundation

enum CueTimeText {
    static func occurrenceTime(_ time: Date?) -> String {
        time?.formatted(date: .omitted, time: .shortened) ?? "No fixed time"
    }

    typealias Slot = (id: String, weekdays: [Int], hour: Int, minute: Int)

    static func schedule(at start: Date, slotID: String?, slots: [Slot], weekdayLabel: ([Int]) -> String,
                         calendar: Calendar = .current) -> (heading: String?, detail: String)? {
        let match = slots.first { $0.id == slotID }
        guard let slot = match ?? slots.first else { return nil }
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: start)
        let daily = slot.weekdays.isEmpty || Set(slot.weekdays) == Set(1...7)
        let days = daily ? "Every day" : weekdayLabel(slot.weekdays).capitalized
        let sameTime = parts.hour == slot.hour && parts.minute == slot.minute
        let sameDay = daily || slot.weekdays.contains(parts.weekday ?? 0)
        if match != nil, sameTime, sameDay { return (nil, days) }
        let heading = slotID?.hasPrefix("extra:") == true ? "Additional occurrence" : "This occurrence"
        if sameTime { return (heading, "Regular schedule\n\(days)") }
        let clock = Date(timeIntervalSinceReferenceDate: TimeInterval(slot.hour * 3600 + slot.minute * 60))
        let time = clock.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: .gmt))
        return (heading, "Regular schedule\n\(days) at \(time)")
    }

    static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow, \(date.formatted(.dateTime.weekday(.wide)))"
        }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    static func wakeReason(on date: Date, firstMeeting: Date?, hasWake: Bool) -> String? {
        guard hasWake else { return nil }
        if let firstMeeting {
            return "Set by your wake plan, to be ready for your first meeting at \(firstMeeting.formatted(date: .omitted, time: .shortened))."
        }
        return "Set by your wake plan: no meetings that morning, so your usual wake time."
    }
}

extension CueTimeText {
    static func reason(triggerIsWakePlan: Bool, ruleDescription: String, date: Date, plan: WakePlan?,
                       calendar: Calendar = .current) -> String {
        if triggerIsWakePlan,
           let day = plan?.days.first(where: { calendar.isDate($0.date, inSameDayAs: date) }),
           let text = wakeReason(on: date, firstMeeting: day.firstMeeting, hasWake: day.wake != nil) {
            return text
        }
        return ruleDescription
    }
}

extension CueTimeText {
    static func when(_ date: Date, hasTime: Bool, now: Date = Date(), calendar: Calendar = .current) -> String {
        let day = day(date, now: now, calendar: calendar)
        return hasTime ? "\(day) at \(date.formatted(date: .omitted, time: .shortened))" : day
    }

    static func skipped(_ title: String, at date: Date, hasTime: Bool, now: Date = Date(),
                        calendar: Calendar = .current) -> String {
        "Skipped \(title) \u{00B7} \(when(date, hasTime: hasTime, now: now, calendar: calendar))"
    }

    static func restored(_ title: String, at date: Date, hasTime: Bool, now: Date = Date(),
                         calendar: Calendar = .current) -> String {
        "\(title) is back \u{00B7} \(when(date, hasTime: hasTime, now: now, calendar: calendar))"
    }
}

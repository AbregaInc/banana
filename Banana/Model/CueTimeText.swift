import Foundation

enum CueTimeText {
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

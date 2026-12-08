import Foundation

enum AnchoredTiming {
    static func todaysWorkouts(_ spans: [(start: Date, end: Date)], now: Date,
                               calendar: Calendar = .current) -> [(start: Date, end: Date)] {
        let dayStart = calendar.startOfDay(for: now)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
        let todays = spans.filter { $0.end >= dayStart && $0.end < dayEnd && $0.end <= now && $0.end > $0.start }
            .sorted { $0.start < $1.start }
        var out: [(start: Date, end: Date)] = []
        for span in todays {
            if let last = out.last, abs(last.start.timeIntervalSince(span.start)) < 120 {
                out[out.count - 1].end = max(last.end, span.end)
            } else {
                out.append(span)
            }
        }
        return out
    }

    static func tickedWorkouts(_ ticks: [(start: Date?, done: Date)]) -> [(start: Date, end: Date)] {
        ticks.map { tick in
            let start = tick.start.flatMap { $0 < tick.done ? $0 : nil } ?? tick.done.addingTimeInterval(-60)
            return (start, tick.done)
        }
    }

    struct Signals: Sendable {
        var workouts: [(start: Date, end: Date)] = []
        var workoutStarted: Date?
        var plannedWorkout: Date?
        var wake: Date?
        var meals: [(date: Date, part: MealTextPart?)] = []
        var usualMeals: [MealTextPart: Int] = [:]
        var ticked: [String: Date] = [:]
        var reminderTimes: [String: Date] = [:]
        var taken: [UUID: Date] = [:]
        var doseTimes: [UUID: Date] = [:]
        var events: [(title: String, start: Date, end: Date)] = []

        init() {}
    }

    enum Due: Equatable, Sendable {
        case at(Date)
        case waiting(String)
        case skipped
    }

    static func due(_ anchor: TimingAnchor, usual: Date, signals: Signals, now: Date = Date(),
                    calendar: Calendar = .current) -> Due {
        if let moment = momentTime(anchor, signals: signals, now: now, calendar: calendar) {
            let offset = TimeInterval(anchor.minutes * 60)
            return .at(anchor.relation == .before ? moment.addingTimeInterval(-offset) : moment.addingTimeInterval(offset))
        }
        switch anchor.fallback {
        case .usualTime:
            return now >= usual ? .at(usual) : .waiting(label(anchor))
        case .skip:
            let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: usual)) ?? usual
            return now >= endOfDay ? .skipped : .waiting(label(anchor))
        }
    }

    static func momentTime(_ anchor: TimingAnchor, signals: Signals, now: Date, calendar: Calendar) -> Date? {
        let before = anchor.relation == .before
        switch anchor.moment {
        case .workout:
            if before {
                return signals.plannedWorkout ?? signals.workoutStarted ?? signals.workouts.map(\.start).min()
            }
            return signals.workouts.map(\.end).min()
        case .wake:
            return signals.wake
        case .meal(let raw):
            let part = raw.flatMap(MealTextPart.init(rawValue:))
            if before {
                if let part {
                    let minutes = signals.usualMeals[part] ?? (part.clock.hour * 60 + part.clock.minute)
                    return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: now)
                }
                return signals.meals.map(\.date).min()
            }
            let meals = signals.meals.filter { part == nil || $0.part == part }
            return meals.map(\.date).min()
        case .reminder(let id, let title):
            let keys = [id, title.lowercased()]
            if before { return keys.lazy.compactMap { signals.reminderTimes[$0] }.first }
            return keys.lazy.compactMap { signals.ticked[$0] }.first
        case .dose(let id, _):
            return before ? signals.doseTimes[id] : signals.taken[id]
        case .event(let words):
            let wanted = words.map { $0.lowercased() }.filter { !$0.isEmpty }
            let matching = signals.events.filter { event in wanted.contains { event.title.lowercased().contains($0) } }
            guard let first = matching.min(by: { $0.start < $1.start }) else { return nil }
            if before { return first.start }
            return first.end <= now ? first.end : nil
        }
    }

    struct TaskTiming: Equatable, Sendable {
        var start: Date
        var deadline: Date
        var hasScheduledTime: Bool
        var overdue: Bool
        var waitingFor: String?
        var skipped = false
    }

    static func taskTiming(due: Date, hasTime: Bool, completed: Bool, anchored: Due?, now: Date,
                           calendar: Calendar = .current) -> TaskTiming {
        var deadline = due
        var waitingFor: String?
        var skipped = false
        switch anchored {
        case .at(let date)?: deadline = date
        case .waiting(let label)?: waitingFor = label
        case .skipped?: skipped = true
        case nil: break
        }
        let timed = hasTime || anchored.map { if case .at = $0 { return true } else { return false } } == true
        var start = timed ? deadline : (calendar.date(bySettingHour: 9, minute: 0, second: 0, of: deadline) ?? deadline)
        if waitingFor != nil || skipped {
            return TaskTiming(start: max(start, now), deadline: deadline, hasScheduledTime: false, overdue: false,
                              waitingFor: waitingFor, skipped: skipped)
        }
        let pastDue = !completed && start < now
        if pastDue { start = now }
        return TaskTiming(start: start, deadline: deadline, hasScheduledTime: timed && !pastDue, overdue: pastDue)
    }

    static func reminderMove(storedDue: Date, hasTime: Bool, usualMinutes: Int?, today: Due?, now: Date,
                             calendar: Calendar = .current) -> Date? {
        guard hasTime else { return nil }
        if calendar.isDate(storedDue, inSameDayAs: now), case .at(let moment)? = today {
            return abs(moment.timeIntervalSince(storedDue)) >= 60 ? moment : nil
        }
        guard let usualMinutes,
              let back = calendar.date(bySettingHour: usualMinutes / 60, minute: usualMinutes % 60, second: 0,
                                       of: storedDue) else { return nil }
        return abs(back.timeIntervalSince(storedDue)) >= 60 ? back : nil
    }

    static func label(_ anchor: TimingAnchor) -> String {
        let what: String
        switch anchor.moment {
        case .workout: what = "your workout"
        case .wake: what = "waking"
        case .meal(let raw):
            what = raw.flatMap(MealTextPart.init(rawValue:)).map { $0.title.lowercased() } ?? "your first meal"
        case .reminder(_, let title): what = title
        case .dose(_, let name): what = name
        case .event(let words): what = words.first.map { "\u{201C}\($0)\u{201D}" } ?? "the event"
        }
        let side = anchor.relation == .before ? "before" : "after"
        guard anchor.minutes > 0 else {
            return anchor.relation == .before ? "Just before \(what)" : "After \(what)"
        }
        return "\(duration(anchor.minutes)) \(side) \(what)"
    }

    static func duration(_ minutes: Int) -> String {
        DS.duration(minutes: Double(minutes))
    }

    static func fallbackText(_ anchor: TimingAnchor, usual: Date) -> String {
        switch anchor.fallback {
        case .usualTime: return "Otherwise at \(usual.formatted(date: .omitted, time: .shortened))"
        case .skip: return "Otherwise not that day"
        }
    }

    static func mealPart(at date: Date, calendar: Calendar = .current) -> MealTextPart {
        let minutes = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        switch minutes {
        case ..<(10 * 60 + 30): return .breakfast
        case ..<(15 * 60): return .lunch
        case ..<(17 * 60): return .snack
        case ..<(21 * 60 + 30): return .dinner
        default: return .lateNight
        }
    }
}

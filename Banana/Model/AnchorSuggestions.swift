import Foundation

enum AnchorSuggestions {
    static let days = 21
    static let window: TimeInterval = 60 * 60
    static let share = 0.6
    static let minimumDays = 4
    static let sameSitting: TimeInterval = 3 * 60

    struct Item: Hashable, Sendable {
        enum Subject: Hashable, Sendable {
            case taken(UUID)
            case reminder(externalID: String?, title: String)

            var isTaken: Bool {
                if case .taken = self { return true }
                return false
            }
        }

        var subject: Subject
        var name: String
        var done: [Date]
        var anchored = false
    }

    struct Moment: Sendable {
        var moment: TimingAnchor.Moment
        var times: [Date]
        var anchoredTo: TimingAnchor.Moment?

        init(_ moment: TimingAnchor.Moment, times: [Date], anchoredTo: TimingAnchor.Moment? = nil) {
            self.moment = moment
            self.times = times
            self.anchoredTo = anchoredTo
        }
    }

    struct Suggestion: Hashable, Identifiable, Sendable {
        var subject: Item.Subject
        var name: String
        var anchor: TimingAnchor
        var followed: Int
        var together: Int
        var spread: Double

        var id: String { AnchorSuggestions.key(subject) + "|" + AnchorSuggestions.key(anchor.moment) }
        var question: String { AnchorSuggestions.question(self) }
        var sentence: String { AnchorSuggestions.sentence(self) }
    }

    static func suggestions(_ items: [Item], moments: [Moment], now: Date = Date(),
                            calendar: Calendar = .current) -> [Suggestion] {
        items.compactMap { best(for: $0, moments: moments, now: now, calendar: calendar) }
            .sorted { ($0.followed, -$0.spread) > ($1.followed, -$1.spread) }
    }

    static func best(for item: Item, moments: [Moment], now: Date = Date(),
                     calendar: Calendar = .current) -> Suggestion? {
        guard !item.anchored else { return nil }
        let since = calendar.date(byAdding: .day, value: -(days - 1), to: calendar.startOfDay(for: now)) ?? now
        let done = firstEachDay(item.done, since: since, now: now, calendar: calendar)
        guard done.count >= minimumDays else { return nil }
        var best: Suggestion?
        for candidate in moments {
            guard !isItself(candidate.moment, item) else { continue }
            if let follows = candidate.anchoredTo, isItself(follows, item) { continue }
            let came = firstEachDay(candidate.times, since: since, now: now, calendar: calendar)
            let earliest = candidate.moment.isTick ? sameSitting : 0
            var together = 0
            var gaps: [Double] = []
            for (day, at) in done {
                guard let moment = came[day] else { continue }
                together += 1
                let gap = at.timeIntervalSince(moment)
                if gap >= earliest, gap <= window { gaps.append(gap / 60) }
            }
            guard gaps.count >= minimumDays, Double(gaps.count) >= share * Double(together) else { continue }
            let typical = median(gaps)
            let suggestion = Suggestion(
                subject: item.subject, name: item.name,
                anchor: TimingAnchor(moment: candidate.moment, relation: .after, minutes: rounded(typical),
                                     fallback: .usualTime),
                followed: gaps.count, together: together,
                spread: median(gaps.map { abs($0 - typical) }))
            if let current = best {
                if (suggestion.followed, -suggestion.spread) > (current.followed, -current.spread) { best = suggestion }
            } else {
                best = suggestion
            }
        }
        return best
    }

    static func firstEachDay(_ times: [Date], since: Date, now: Date, calendar: Calendar) -> [Date: Date] {
        var first: [Date: Date] = [:]
        for time in times where time >= since && time <= now {
            let day = calendar.startOfDay(for: time)
            if first[day].map({ time < $0 }) ?? true { first[day] = time }
        }
        return first
    }

    static func rounded(_ minutes: Double) -> Int {
        TimingAnchor.minuteChoices.min { abs(Double($0) - minutes) < abs(Double($1) - minutes) } ?? 0
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    static func isItself(_ moment: TimingAnchor.Moment, _ item: Item) -> Bool {
        switch (moment, item.subject) {
        case (.dose(let id, _), .taken(let own)):
            return id == own
        case (.reminder(let id, let title), .reminder(let externalID, let own)):
            return id == externalID || normalized(title) == normalized(own)
        case (.workout, .reminder(_, let title)):
            return isWorkout(title)
        case (.meal, .reminder(_, let title)):
            let meals = MealTextPart.allCases.flatMap(\.words)
            return names(meals, in: title) && !readsAsTaken(title)
        case (.wake, .reminder(_, let title)):
            return names(wakeWords, in: title)
        default:
            return false
        }
    }

    static let workoutWords = ["workout", "gym", "training", "run", "yoga", "lift", "swim", "spin", "pilates", "crossfit"]

    static func isWorkout(_ title: String) -> Bool {
        names(workoutWords, in: title) && !readsAsTaken(title)
    }

    private static func readsAsTaken(_ title: String) -> Bool {
        #if BANANA_MODULE_FOOD
        ReminderToTaken.readsAsTaken(title)
        #else
        false
        #endif
    }
    static let wakeWords = ["wake", "get up", "out of bed"]

    private static func names(_ words: [String], in title: String) -> Bool {
        let text = normalized(title)
        return words.contains { text.range(of: "\\b\($0)", options: .regularExpression) != nil }
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func question(_ suggestion: Suggestion) -> String {
        let moment: String
        switch suggestion.anchor.moment {
        case .workout: moment = "workouts"
        default: moment = phrase(suggestion.anchor.moment)
        }
        return "\(suggestion.name) after \(moment)?"
    }

    static func sentence(_ suggestion: Suggestion) -> String {
        let gap = suggestion.anchor.minutes == 0
            ? "right after"
            : "about \(AnchoredTiming.duration(suggestion.anchor.minutes)) after"
        return "\(suggestion.name) usually follows \(phrase(suggestion.anchor.moment)) \u{2014} \(gap), "
            + "on \(suggestion.followed) of the last \(suggestion.together) days."
    }

    static func phrase(_ moment: TimingAnchor.Moment) -> String {
        switch moment {
        case .workout: return "your workout"
        case .wake: return "waking up"
        case .meal(let raw): return raw.flatMap(MealTextPart.init(rawValue:)).map { $0.title.lowercased() } ?? "your first meal"
        case .reminder(_, let title): return title
        case .dose(_, let name): return name
        case .event(let words): return words.first.map { "\u{201C}\($0)\u{201D}" } ?? "the event"
        }
    }

    static func key(_ subject: Item.Subject) -> String {
        switch subject {
        case .taken(let id): return "taken:" + id.uuidString
        case .reminder(let externalID, let title): return "reminder:" + (externalID ?? "title:" + normalized(title))
        }
    }

    static func key(_ moment: TimingAnchor.Moment) -> String {
        switch moment {
        case .workout: return "workout"
        case .wake: return "wake"
        case .meal(let raw): return "meal:" + (raw ?? "first")
        case .reminder(_, let title): return "reminder:" + normalized(title)
        case .dose(let id, _): return "dose:" + id.uuidString
        case .event(let words): return "event:" + words.map(normalized).joined(separator: ",")
        }
    }

    #if BANANA_MODULE_FOOD
    static func observed(_ logs: [SupplementLog], for supplement: SupplementSchedule,
                         calendar: Calendar = .current) -> [Date] {
        logs.filter { log in
            guard log.supplementID == supplement.id, log.status == .taken else { return false }
            let scheduled = calendar.date(bySettingHour: supplement.safeHour, minute: supplement.safeMinute,
                                          second: 0, of: log.date)
            return log.date != scheduled
        }.map(\.date)
    }
    #endif
}

extension TimingAnchor {
    static let minuteChoices = [0, 5, 10, 15, 30, 45, 60, 90, 120]
}

extension TimingAnchor.Moment {
    var isTick: Bool {
        switch self {
        case .reminder, .dose: return true
        default: return false
        }
    }
}

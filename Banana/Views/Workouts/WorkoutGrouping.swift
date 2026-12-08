#if BANANA_MODULE_WORKOUTS
import Foundation

struct WorkoutGroup: Identifiable {
    let key: Date
    let title: String
    let entries: [WorkoutEntry]
    var id: Date { key }
}

enum WorkoutGrouping {
    static func grouped(_ entries: [WorkoutEntry], granularity: RhythmGranularity,
                         calendar: Calendar = .app, now: Date = Date()) -> [WorkoutGroup] {
        guard !entries.isEmpty else { return [] }

        var order: [Date] = []
        var buckets: [Date: [WorkoutEntry]] = [:]
        for entry in entries {
            let key = bucketKey(for: entry.start, granularity: granularity, calendar: calendar)
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(entry)
        }

        return order
            .sorted(by: >)
            .map { key in
                WorkoutGroup(key: key,
                             title: title(for: key, granularity: granularity, calendar: calendar, now: now),
                             entries: buckets[key] ?? [])
            }
    }

    private static func bucketKey(for date: Date, granularity: RhythmGranularity, calendar: Calendar) -> Date {
        switch granularity {
        case .week:
            return calendar.startOfDay(for: date)
        case .month, .quarter:
            return calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
        case .year:
            return calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
        }
    }

    private static func title(for key: Date, granularity: RhythmGranularity, calendar: Calendar, now: Date) -> String {
        switch granularity {
        case .week:
            if calendar.isDate(key, inSameDayAs: now) { return "Today" }
            let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))
            if let yesterday, calendar.isDate(key, inSameDayAs: yesterday) { return "Yesterday" }
            return key.formatted(.dateTime.weekday(.wide))
        case .month, .quarter:
            let f = DateFormatter(); f.dateFormat = "MMM d"
            return "Week of \(f.string(from: key))"
        case .year:
            let f = DateFormatter(); f.dateFormat = "MMMM"
            return f.string(from: key)
        }
    }
}
#endif

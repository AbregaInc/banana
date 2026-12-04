import Foundation

enum WakeFollow {
    struct Change: Equatable {
        var new: Date
        var replacing: Date?
    }

    static let tolerance: TimeInterval = 60

    static func changes(armed: [Date], computed: [Date], sourcesHealthy: Bool, now: Date,
                        calendar: Calendar = .current) -> [Change] {
        guard sourcesHealthy else { return [] }
        var earliestArmed: [Date: Date] = [:]
        for date in armed where date > now {
            let day = calendar.startOfDay(for: date)
            earliestArmed[day] = min(earliestArmed[day] ?? date, date)
        }
        var wanted: [Date: Date] = [:]
        for date in computed where date > now {
            let day = calendar.startOfDay(for: date)
            wanted[day] = min(wanted[day] ?? date, date)
        }
        return wanted.keys.sorted().compactMap { day in
            guard let new = wanted[day] else { return nil }
            guard let existing = earliestArmed[day] else { return Change(new: new, replacing: nil) }
            return new < existing.addingTimeInterval(-tolerance) ? Change(new: new, replacing: existing) : nil
        }
    }
}

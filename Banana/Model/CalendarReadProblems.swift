import Foundation

/// What an incomplete calendar read tells the person: each distinct problem once, then the
/// calendars it affects, rather than one sentence per calendar ("Signed out of Banana. …: Work,
/// Family, Fitness" where six calendars each repeated it).
enum CalendarReadProblems {
    /// `failures` in read order, as (calendar, message). A message every calendar shares is shown
    /// alone; the others name their calendars.
    static func summary(_ failures: [(calendar: String, message: String)], calendars total: Int) -> [String] {
        var order: [String] = []
        var names: [String: [String]] = [:]
        for failure in failures {
            if names[failure.message] == nil { order.append(failure.message) }
            names[failure.message, default: []].append(failure.calendar)
        }
        return order.map { message in
            let affected = names[message] ?? []
            return affected.count >= total && total > 1 ? message : message + " (" + affected.joined(separator: ", ") + ")"
        }
    }
}

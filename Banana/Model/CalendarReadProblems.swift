import Foundation

enum CalendarReadProblems {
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

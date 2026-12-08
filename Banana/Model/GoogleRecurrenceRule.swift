import Foundation

enum GoogleRecurrenceRule {
static func truncated(_ recurrence: [String], before cutoff: Date, allDay: Bool = false,
                      calendar: Calendar = .current) -> [String] {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    if allDay {
        formatter.dateFormat = "yyyyMMdd"
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = calendar.timeZone
    } else {
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
    }
    let until = formatter.string(from: cutoff.addingTimeInterval(-1))

    return recurrence.map { line in
        guard line.uppercased().hasPrefix("RRULE:") else { return line }
        let body = String(line.dropFirst("RRULE:".count))
        let parts = body
            .split(separator: ";")
            .map(String.init)
            .filter {
                let key = $0.uppercased()
                return !key.hasPrefix("UNTIL=") && !key.hasPrefix("COUNT=")
            }
        return "RRULE:" + (parts + ["UNTIL=\(until)"]).joined(separator: ";")
    }
}
}

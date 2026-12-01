import Foundation

/// Pure RFC 5545 `RRULE` builder and validator for assistant calendar event drafts and edits.
/// Kept Foundation-only so standalone unit runners and CLI drivers can execute it directly.
enum AssistantCalendarRecurrence {
    enum Frequency: String, Equatable, Sendable {
        case daily, weekdays, weekly, monthly, yearly
    }

    struct Spec: Equatable, Codable, Sendable {
        let frequency: String
        let interval: Int
        let weekdays: [String]
        let untilDay: String?
        let count: Int?
        let rrule: String
        let summary: String
    }

    private static let weekdayOrder = ["MO", "TU", "WE", "TH", "FR", "SA", "SU"]
    private static let weekdayLabels: [String: String] = [
        "SU": "Sun", "MO": "Mon", "TU": "Tue", "WE": "Wed", "TH": "Thu", "FR": "Fri", "SA": "Sat",
    ]
    private static let weekdayAliases: [String: String] = [
        "SU": "SU", "SUN": "SU", "SUNDAY": "SU",
        "MO": "MO", "MON": "MO", "MONDAY": "MO",
        "TU": "TU", "TUE": "TU", "TUES": "TU", "TUESDAY": "TU",
        "WE": "WE", "WED": "WE", "WEDNESDAY": "WE",
        "TH": "TH", "THU": "TH", "THUR": "TH", "THURS": "TH", "THURSDAY": "TH",
        "FR": "FR", "FRI": "FR", "FRIDAY": "FR",
        "SA": "SA", "SAT": "SA", "SATURDAY": "SA",
    ]

    /// Returns `nil` when `args["recurrence"]` is omitted or `"none"` and no recurrence sub-fields exist.
    static func parse(
        _ args: [String: Any],
        start: Date,
        isAllDay: Bool,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) throws -> Spec? {
        let rawFreq = (args["recurrence"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawInterval = args["recurrenceInterval"]
        let rawWeekdays = args["recurrenceWeekdays"]
        let rawUntil = (args["recurrenceUntil"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawCount = args["recurrenceCount"]

        if rawFreq == nil || rawFreq == "" || rawFreq == "none" {
            let hasSubfields = (rawInterval != nil && !(rawInterval is NSNull))
                || (rawWeekdays != nil && !(rawWeekdays is NSNull))
                || (rawUntil != nil && !rawUntil!.isEmpty)
                || (rawCount != nil && !(rawCount is NSNull))
            if rawFreq == "none" {
                guard !hasSubfields else {
                    throw AssistantFailure(message: "Choose a repeat frequency or omit repeat end and day options.")
                }
                return nil
            }
            if hasSubfields {
                if let list = rawWeekdays as? [String], !list.isEmpty {
                    // Explicit weekdays imply weekly recurrence.
                    var updated = args
                    updated["recurrence"] = "weekly"
                    return try parse(updated, start: start, isAllDay: isAllDay, now: now, calendar: calendar)
                }
                throw AssistantFailure(message: "Specify a repeat frequency (daily, weekdays, weekly, monthly, or yearly).")
            }
            return nil
        }

        guard let freq = Frequency(rawValue: rawFreq!) else {
            throw AssistantFailure(message: "Choose a supported repeat frequency: daily, weekdays, weekly, monthly, or yearly.")
        }

        let interval: Int
        if let rawInterval, !(rawInterval is NSNull) {
            guard let num = rawInterval as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID(),
                  floor(num.doubleValue) == num.doubleValue else {
                throw AssistantFailure(message: "Use a whole number for the repeat interval.")
            }
            interval = num.intValue
        } else {
            interval = 1
        }
        guard (1...99).contains(interval) else {
            throw AssistantFailure(message: "Choose a repeat interval between 1 and 99.")
        }
        if freq == .weekdays && interval != 1 {
            throw AssistantFailure(message: "Weekday repeats always run every weekday (interval 1).")
        }

        var normalizedDays: [String] = []
        if let rawWeekdays, !(rawWeekdays is NSNull) {
            guard let rawList = rawWeekdays as? [String] else {
                throw AssistantFailure(message: "Use weekday codes like MO, TU, WE, TH, FR.")
            }
            if freq != .weekly && !rawList.isEmpty {
                throw AssistantFailure(message: "Weekday selections apply only to weekly repeats.")
            }
            var seen = Set<String>()
            for entry in rawList {
                let key = entry.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                guard let code = weekdayAliases[key] else {
                    throw AssistantFailure(message: "Use valid weekday codes (SU, MO, TU, WE, TH, FR, SA).")
                }
                seen.insert(code)
            }
            normalizedDays = weekdayOrder.filter { seen.contains($0) }
        }

        if freq == .weekdays {
            normalizedDays = ["MO", "TU", "WE", "TH", "FR"]
        } else if freq == .weekly && normalizedDays.isEmpty {
            let startWeekdayIndex = calendar.component(.weekday, from: start) // 1 = Sun ... 7 = Sat
            let codesByCalendar = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
            let fallback = (1...7).contains(startWeekdayIndex) ? codesByCalendar[startWeekdayIndex - 1] : "MO"
            normalizedDays = [fallback]
        }

        let cleanUntil = (rawUntil?.isEmpty == false) ? rawUntil : nil
        let count: Int?
        if let rawCount, !(rawCount is NSNull) {
            guard let num = rawCount as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID(),
                  floor(num.doubleValue) == num.doubleValue else {
                throw AssistantFailure(message: "Use a whole number for recurrenceCount.")
            }
            let val = num.intValue
            guard (1...365).contains(val) else {
                throw AssistantFailure(message: "Choose between 1 and 365 occurrences.")
            }
            count = val
        } else {
            count = nil
        }

        guard !(cleanUntil != nil && count != nil) else {
            throw AssistantFailure(message: "Choose either an end date or an occurrence count for the repeat rule, not both.")
        }

        var untilDayKey: String? = nil
        var untilDate: Date? = nil
        if let cleanUntil {
            let resolvedKey = AssistantLocalDay.key(cleanUntil, now: now, calendar: calendar)
            let parsedUntil = try AssistantCalendarQuery.parseDay(resolvedKey, calendar: calendar)
            let startDay = calendar.startOfDay(for: start)
            guard parsedUntil >= startDay else {
                throw AssistantFailure(message: "The repeat end date must be on or after the event start date.")
            }
            untilDayKey = resolvedKey
            untilDate = parsedUntil
        }

        let rruleFreq: String = switch freq {
        case .daily: "DAILY"
        case .weekdays, .weekly: "WEEKLY"
        case .monthly: "MONTHLY"
        case .yearly: "YEARLY"
        }

        var parts = ["FREQ=\(rruleFreq)"]
        if interval > 1 { parts.append("INTERVAL=\(interval)") }
        if !normalizedDays.isEmpty {
            parts.append("BYDAY=\(normalizedDays.joined(separator: ","))")
        }
        if let count {
            parts.append("COUNT=\(count)")
        } else if let untilDayKey, let untilDate {
            if isAllDay {
                parts.append("UNTIL=" + untilDayKey.replacingOccurrences(of: "-", with: ""))
            } else {
                let startOfNext = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: untilDate)) ?? untilDate
                let lastInstant = startOfNext.addingTimeInterval(-1)
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
                parts.append("UNTIL=" + formatter.string(from: lastInstant))
            }
        }

        let summary = formatSummary(
            freq: freq,
            interval: interval,
            weekdays: normalizedDays,
            untilDay: untilDayKey,
            count: count
        )

        return Spec(
            frequency: freq.rawValue,
            interval: interval,
            weekdays: normalizedDays,
            untilDay: untilDayKey,
            count: count,
            rrule: "RRULE:" + parts.joined(separator: ";"),
            summary: summary
        )
    }

    static func formatSummary(
        freq: Frequency,
        interval: Int,
        weekdays: [String],
        untilDay: String?,
        count: Int?
    ) -> String {
        var base: String
        switch freq {
        case .daily:
            base = interval == 1 ? "Every day" : "Every \(interval) days"
        case .weekdays:
            base = "Every weekday"
        case .weekly:
            let dayText = weekdays.compactMap { weekdayLabels[$0] }.joined(separator: ", ")
            let prefix = interval == 1 ? "Every week" : "Every \(interval) weeks"
            base = dayText.isEmpty ? prefix : "\(prefix) on \(dayText)"
        case .monthly:
            base = interval == 1 ? "Every month" : "Every \(interval) months"
        case .yearly:
            base = interval == 1 ? "Every year" : "Every \(interval) years"
        }
        if let count {
            base += " · \(count) \(count == 1 ? "time" : "times")"
        } else if let untilDay {
            base += " · until \(untilDay)"
        }
        return base
    }
}

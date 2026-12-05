#if !BANANA_PUBLIC
import Foundation

enum MailTimePhrase {

    enum Reading: Equatable, Sendable {
        case at(Date)
        case past(Date)
    }

    static let morningHour = 8

    static func parse(_ text: String, now: Date, calendar: Calendar = .current) -> Reading? {
        let words = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        guard !words.isEmpty else { return nil }
        let date = span(words, now: now, calendar: calendar)
            ?? fixedWord(words, now: now, calendar: calendar)
            ?? detected(words, now: now, calendar: calendar)
        guard let date else { return nil }
        return date > now ? .at(date) : .past(date)
    }

    private static func span(_ words: String, now: Date, calendar: Calendar) -> Date? {
        let pattern = #"^(?:in )?(\d+(?:\.\d+)?|an?) ?(minutes?|mins?|m|hours?|hrs?|h|days?|d|weeks?|wks?|w)$"#
        guard let match = words.range(of: pattern, options: .regularExpression) else { return nil }
        let parts = words[match].replacingOccurrences(of: "in ", with: "")
        let amountText = parts.prefix { $0.isNumber || $0 == "." || $0 == "a" || $0 == "n" }
        let unit = parts.dropFirst(amountText.count).trimmingCharacters(in: .whitespaces)
        let amount = Double(amountText) ?? 1
        switch unit.first {
        case "m": return now.addingTimeInterval(amount * 60)
        case "h": return now.addingTimeInterval(amount * 3_600)
        case "d", "w":
            let days = Int((unit.first == "w" ? amount * 7 : amount).rounded())
            guard let day = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)) else { return nil }
            return calendar.date(bySettingHour: morningHour, minute: 0, second: 0, of: day)
        default: return nil
        }
    }

    private static func fixedWord(_ words: String, now: Date, calendar: Calendar) -> Date? {
        switch words {
        case "noon":
            let today = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
            return today > now ? today : calendar.date(byAdding: .day, value: 1, to: today)
        case "next week":
            return MailTimePresets.nextMonday(after: now, calendar: calendar)
        case "weekend", "this weekend":
            return MailTimePresets.weekend(after: now, calendar: calendar)
        default:
            return nil
        }
    }

    private static let weekdayPattern = "(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*"

    private static func detected(_ words: String, now: Date, calendar: Calendar) -> Date? {
        var rest = " " + words.replacingOccurrences(
            of: "^(\(weekdayPattern)) (\\d{1,2}(?::\\d\\d)?)$", with: "$1 at $2", options: .regularExpression) + " "
        guard let found = EventPhrase.takeDate(&rest, now: now, calendar: calendar) else { return nil }
        let left = rest.replacingOccurrences(of: #"\b(at|on|by|the|of)\b"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
        guard left.isEmpty else { return nil }
        guard !found.hasTime else { return found.date }
        return calendar.date(bySettingHour: morningHour, minute: 0, second: 0, of: found.date)
    }
}

#endif

import Foundation

enum CommandMenuDateParser {
    static func date(in query: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        else { return nil }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard let match = detector.firstMatch(in: trimmed, options: [], range: range),
              let date = match.date,
              Double(match.range.length) >= Double(range.length) * 0.6
        else { return nil }
        return calendar.startOfDay(for: date)
    }
}

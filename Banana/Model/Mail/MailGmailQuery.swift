#if !BANANA_PUBLIC
import Foundation

enum MailGmailQuery {
    static func translate(_ text: String, filters: Set<MailFilter>, now: Date = Date(),
                          calendar: Calendar = .current) -> String? {
        var parts: [String] = []
        var searchable = false
        if let filter = LiveFilter.fromSearchExpression(text, scope: "mail") {
            guard filter.canRun else { return nil }
            for term in filter.terms {
                switch term.field {
                case "text":
                    let words = term.value.split(whereSeparator: \.isWhitespace).compactMap { word(String($0)) }
                    parts += words; searchable = searchable || !words.isEmpty
                case "person":
                    guard let value = phrase(term.value) else { continue }
                    parts.append("from:" + value); searchable = true
                case "unread": parts.append(term.value == "true" ? "is:unread" : "-is:unread")
                case "starred": parts.append(term.value == "true" ? "is:starred" : "-is:starred")
                case "important": parts.append(term.value == "true" ? "is:important" : "-is:important")
                default: break
                }
            }
            if let interval = filter.interval(now: now, calendar: calendar) {
                parts.append("after:\(Int64(interval.start.timeIntervalSince1970) - 1)")
                parts.append("before:\(Int64(interval.end.timeIntervalSince1970))")
                searchable = true
            }
        } else {
            let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard typed.count >= 2, typed.count <= 1_500 else { return nil }
            parts.append(typed); searchable = true
        }
        guard searchable else { return nil }
        for (filter, op) in [(MailFilter.unread, "is:unread"), (.starred, "is:starred"), (.important, "is:important")]
        where filters.contains(filter) && !parts.contains(op) {
            parts.append(op)
        }
        return parts.joined(separator: " ")
    }

    static func word(_ raw: String) -> String? {
        if raw.range(of: #"^-?[a-z_]+:[^\s"(){}]+$"#, options: .regularExpression) != nil { return raw }
        var value = raw.filter { !"\"(){}".contains($0) }
        while value.hasPrefix("-") { value.removeFirst() }
        guard !value.isEmpty else { return nil }
        return value.contains(":") ? "\"" + value + "\"" : value
    }

    static func phrase(_ raw: String) -> String? {
        let value = raw.filter { !"\"(){}".contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let plain = value.allSatisfy { $0.isLetter || $0.isNumber || "@._+".contains($0) }
        return plain ? value : "\"" + value + "\""
    }
}

#endif

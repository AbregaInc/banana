import Foundation

enum ReportScrubber {
    static let hidden = "‹›"

    static let open: Character = "\u{2068}"
    static let close: Character = "\u{2069}"

    static func mark(_ value: String) -> String {
        let clean = value.replacingOccurrences(of: String(open), with: "").replacingOccurrences(of: String(close), with: "")
        return "\(open)\(clean.components(separatedBy: .newlines).joined(separator: "↵"))\(close)"
    }

    private static let patterns: [NSRegularExpression] = [
        #""[^"\n]*""#,
        #"“[^”\n]*”"#,
        #"‘[^’\n]*’"#,
        #"«[^»\n]*»"#,
        #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#,
        #"(?<=[a-z]://)[^/\s]+(/[^\s]*)"#,
        #"\b[A-Fa-f0-9]{24,}\b"#,
        #"\b[A-Za-z0-9_\-]{40,}\b"#,
        #"(?<![\d.])\+?\d(?:[\d \-().]{5,}\d)(?![\d.])"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    static func scrub(_ line: String) -> String {
        var text = removeMarked(line)
        for (index, pattern) in patterns.enumerated() {
            let range = NSRange(text.startIndex..., in: text)
            if index == 5 {
                var out = text
                for match in pattern.matches(in: text, range: range).reversed() {
                    if let path = Range(match.range(at: 1), in: text) { out.replaceSubrange(path, with: "/" + hidden) }
                }
                text = out
                continue
            }
            if index == patterns.count - 1 {
                var out = text
                for match in pattern.matches(in: text, range: range).reversed() {
                    guard let found = Range(match.range, in: text), looksLikeAPhoneOrAccount(text, found) else { continue }
                    out.replaceSubrange(found, with: hidden)
                }
                text = out
                continue
            }
            text = pattern.stringByReplacingMatches(in: text, range: range, withTemplate: hidden)
        }
        return text
    }

    private static func looksLikeAPhoneOrAccount(_ text: String, _ range: Range<String.Index>) -> Bool {
        let match = text[range]
        let digits = match.filter(\.isNumber).count
        guard digits >= 7 else { return false }
        if range.lowerBound > text.startIndex, ["=", ":"].contains(text[text.index(before: range.lowerBound)]) { return false }
        if match.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil { return false }
        let separated = match.contains { " -().".contains($0) }
        return separated || match.hasPrefix("+") || digits >= 10
    }

    static func scrub(lines: [String], limit: Int = 200) -> [String] {
        lines.suffix(limit).map(scrub)
    }

    private static func removeMarked(_ line: String) -> String {
        guard line.contains(open) || line.contains(close) else { return line }
        var out = ""
        var inside = false
        for character in line {
            if character == open { if !inside { out += hidden }; inside = true; continue }
            if character == close { inside = false; continue }
            if !inside { out.append(character) }
        }
        return out
    }
}

protocol ReportConversationMessage {
    var id: String { get }
    var role: String { get }
    var text: String { get }
}

struct ReportedAssistantTurn {
    var id: String
    var prompt: String
    var answer: String

    static func select<Message: ReportConversationMessage>(_ messages: [Message], answerID: String?) -> Self? {
        let index: Int?
        if let answerID { index = messages.firstIndex { $0.id == answerID && $0.role == "assistant" } }
        else { index = messages.lastIndex { $0.role == "assistant" } }
        guard let index, let prompt = messages[..<index].last(where: { $0.role == "user" }) else { return nil }
        let reply = messages[index]
        return Self(id: reply.id, prompt: ReportScrubber.scrub(prompt.text), answer: ReportScrubber.scrub(reply.text))
    }
}

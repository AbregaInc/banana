#if BANANA_MODULE_PODCASTS
import Foundation

enum NarratorCredit {

    private static let pattern = try! NSRegularExpression(
        pattern: "Narrator:\\s*(.{2,60}?)\\s*(?=\\p{Regional_Indicator}|Writer:|Sound|Music|<|$)",
        options: [.caseInsensitive])

    static func name(in summary: String?) -> String? {
        guard let summary, !summary.isEmpty else { return nil }
        let range = NSRange(summary.startIndex..., in: summary)
        guard let match = pattern.firstMatch(in: summary, range: range),
              let captured = Range(match.range(at: 1), in: summary) else { return nil }
        return tidy(String(summary[captured]))
    }

    private static func tidy(_ raw: String) -> String? {
        var text = raw.replacingOccurrences(of: "&nbsp;", with: " ")
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        text = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        text.unicodeScalars.removeAll { scalar in
            if scalar.properties.isDefaultIgnorableCodePoint { return true }
            return !(CharacterSet.letters.contains(scalar)
                     || CharacterSet.whitespaces.contains(scalar)
                     || "'’-.".unicodeScalars.contains(scalar))
        }
        text = text.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-–—\t\n\r"))
        guard trimmed.count >= 2, trimmed.rangeOfCharacter(from: .letters) != nil else { return nil }
        return trimmed
    }

    static func canonical(_ name: String, among known: some Collection<String>) -> String {
        let full = known.filter { $0.contains(" ") }.sorted { $0.count > $1.count }
        let lowered = name.lowercased()
        let candidates = full.filter { $0.lowercased() == lowered || $0.lowercased().hasPrefix(lowered + " ") }
        let people = Dictionary(grouping: candidates, by: { $0.lowercased() })
        guard people.count == 1, let spellings = people.values.first else { return name }
        return spellings.count == 1 ? spellings[0] : preferredSpelling(spellings)
    }

    private static func preferredSpelling(_ variants: some Collection<String>) -> String {
        variants.sorted {
            let a = $0.filter(\.isUppercase).count, b = $1.filter(\.isUppercase).count
            return a == b ? $0 < $1 : a > b
        }.first ?? ""
    }

    static func roster(for summaries: some Sequence<String?>) -> [(name: String, episodes: Int)] {
        let raw = summaries.compactMap { name(in: $0) }
        let known = Set(raw)
        var byFold: [String: (spellings: Set<String>, count: Int)] = [:]
        for credit in raw {
            let resolved = canonical(credit, among: known)
            let key = resolved.lowercased()
            var entry = byFold[key] ?? (spellings: [], count: 0)
            entry.spellings.insert(resolved)
            entry.count += 1
            byFold[key] = entry
        }
        return byFold.values.map { (name: preferredSpelling($0.spellings), episodes: $0.count) }
            .sorted { $0.episodes == $1.episodes ? $0.name < $1.name : $0.episodes > $1.episodes }
    }
}
#endif

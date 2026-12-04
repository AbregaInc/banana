#if BANANA_MODULE_FOOD
import Foundation

enum TakenVocabulary {
    struct Lists: Sendable {
        var medications: Set<String> = []
        var supplements: Set<String> = []

        var isEmpty: Bool { medications.isEmpty && supplements.isEmpty }
    }

    static let bundled: Lists = load(Bundle.main.url(forResource: "TakenVocabulary", withExtension: "json"))

    static func load(_ url: URL?) -> Lists {
        struct File: Decodable {
            var medications: [String]
            var supplements: [String]
        }
        guard let url, let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return Lists() }
        return Lists(medications: Set(file.medications), supplements: Set(file.supplements))
    }

    static func kind(of title: String, in lists: Lists = bundled) -> SupplementSchedule.Kind? {
        guard !lists.isEmpty else { return nil }
        let asWritten = self.words(title)
        let split = asWritten.flatMap { $0.split(separator: "-").map(String.init) }
        var supplement = false
        for words in split == asWritten ? [asWritten] : [asWritten, split] {
            switch kind(words, in: lists) {
            case .medication?: return .medication
            case .supplement?: supplement = true
            case nil: break
            }
        }
        return supplement ? .supplement : nil
    }

    private static func kind(_ words: [String], in lists: Lists) -> SupplementSchedule.Kind? {
        var supplement = false
        for length in stride(from: min(4, words.count), through: 1, by: -1) {
            for start in 0...(words.count - length) {
                let phrase = words[start..<(start + length)].joined(separator: " ")
                for candidate in [phrase, singular(phrase)] {
                    if lists.medications.contains(candidate) { return .medication }
                    if lists.supplements.contains(candidate) { supplement = true }
                }
            }
        }
        return supplement ? .supplement : nil
    }

    static func words(_ title: String) -> [String] {
        title.lowercased()
            .replacingOccurrences(of: "[^a-z0-9+\\- ]", with: " ", options: .regularExpression)
            .split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-")) }
            .filter { !$0.isEmpty }
    }

    private static func singular(_ phrase: String) -> String {
        guard phrase.count > 4, phrase.hasSuffix("s"), !phrase.hasSuffix("ss") else { return phrase }
        return String(phrase.dropLast())
    }
}
#endif

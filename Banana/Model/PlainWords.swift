import Foundation

enum PlainWords {
    static let fillers: Set<String> = ["a", "an", "and", "the", "of", "with", "in", "on", "some", "plain"]

    static func stemmed(_ word: String) -> String {
        word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
    }

    static func ordered(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .map(stemmed)
    }

    static func words(_ text: String) -> Set<String> {
        Set(ordered(text).filter { !fillers.contains($0) && !$0.allSatisfy(\.isNumber) })
    }
}

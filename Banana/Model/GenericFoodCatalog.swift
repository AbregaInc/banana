#if BANANA_MODULE_FOOD
import Foundation

struct GenericFood: Codable, Hashable, Sendable {
    var names: [String]
    var unitLabel: String
    var unitMacros: NutritionMacros
}

struct GenericFoodTable: Codable, Sendable {
    var source: String
    var foods: [GenericFood]
}

enum GenericFoodCatalog {
    static var source: String { defaultTable?.source ?? "unavailable" }

    private static let defaultTable: GenericFoodTable? = loadTable(from: .main)

    static func match(name: String) -> GenericFood? {
        match(name: name, in: defaultTable)
    }

    static func loadTable(from bundle: Bundle) -> GenericFoodTable? {
        guard let url = bundle.url(forResource: "GenericFoods", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(GenericFoodTable.self, from: data)
    }

    static func match(name: String, in table: GenericFoodTable?) -> GenericFood? {
        let needle = words(name)
        guard !needle.isEmpty, let table else { return nil }
        var best: (food: GenericFood, words: Int, letters: Int)?
        for food in table.foods {
            for candidate in food.names {
                let wanted = words(candidate)
                guard !wanted.isEmpty, contains(needle, wanted) else { continue }
                let letters = wanted.reduce(0) { $0 + $1.count }
                if best == nil || (wanted.count, letters) > (best!.words, best!.letters) {
                    best = (food, wanted.count, letters)
                }
            }
        }
        return best?.food
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter }.map { singular(String($0)) }
    }

    static func nameFilter(_ query: String) -> (String) -> Bool {
        func tokens(_ text: String) -> [String] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
                .split { !$0.isLetter && !$0.isNumber }.map { singular(String($0)) }
        }
        let phrase = tokens(query)
        return { !phrase.isEmpty && contains(tokens($0), phrase) }
    }

    private static func singular(_ word: String) -> String {
        guard word.count > 3 else { return word }
        if word.hasSuffix("ies") { return String(word.dropLast(3)) + "y" }
        if word.hasSuffix("oes") { return String(word.dropLast(2)) }
        for ending in ["ches", "shes", "sses", "xes", "zes"] where word.hasSuffix(ending) {
            return String(word.dropLast(2))
        }
        if word.hasSuffix("s"), !word.hasSuffix("ss") { return String(word.dropLast()) }
        return word
    }

    private static func contains(_ words: [String], _ run: [String]) -> Bool {
        guard run.count <= words.count else { return false }
        return (0...(words.count - run.count)).contains { Array(words[$0..<($0 + run.count)]) == run }
    }
}

extension GenericFood {
    var unitGrams: Double? {
        guard let match = unitLabel.range(of: #"\((\d+(?:\.\d+)?)\s*g\)"#, options: .regularExpression) else { return nil }
        return Double(unitLabel[match].filter { $0.isNumber || $0 == "." })
    }

    var unitQuantity: FoodQuantity? {
        let bare = unitLabel.replacingOccurrences(of: #"\s*\(.*\)"#, with: "", options: .regularExpression)
        return FoodPhrase.quantity(bare) ?? FoodPhrase.split(bare).quantity
    }

    func units(in quantity: FoodQuantity?) -> Double? {
        guard let quantity else { return 1 }
        let label = unitQuantity
        let labelAmount = max(label?.amount ?? 1, 0.000_1)
        switch quantity.unit {
        case .mass(let grams):
            guard let unitGrams, unitGrams > 0 else { return nil }
            return quantity.amount * grams / unitGrams
        case .volume(let volume):
            guard case .volume(let labelVolume)? = label?.unit else { return nil }
            return quantity.amount * volume.milliliters / (labelAmount * labelVolume.milliliters)
        case .count:
            if let label, Self.countsLike(label.unit) { return quantity.amount / labelAmount }
            return quantity.amount
        case .measure(let name) where name == "serving" || name == "portion":
            return quantity.amount
        case .measure, .size:
            guard let label else { return quantity.amount }
            guard Self.countsLike(label.unit) else { return nil }
            if case .measure(let said) = quantity.unit, case .measure(let labelled) = label.unit, said != labelled {
                return nil
            }
            return quantity.amount / labelAmount
        }
    }

    private static func countsLike(_ unit: FoodQuantity.Unit) -> Bool {
        switch unit {
        case .count, .size, .measure: return true
        case .mass, .volume: return false
        }
    }
}
#endif

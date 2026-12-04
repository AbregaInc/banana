#if BANANA_MODULE_FOOD
import Foundation

enum PortionScaling {
    static let factors: [Double] = [0.5, 1, 1.5, 2]

    static func label(_ factor: Double) -> String {
        switch factor {
        case 0.5: "\u{00BD}\u{00D7}"
        case 1.5: "1\u{00BD}\u{00D7}"
        default: "\(Int(factor))\u{00D7}"
        }
    }

    static func scaled(_ macros: NutritionMacros, by factor: Double) -> NutritionMacros {
        NutritionMacros(calories: macros.calories * factor,
                        proteinGrams: macros.proteinGrams * factor,
                        carbohydrateGrams: macros.carbohydrateGrams * factor,
                        fatGrams: macros.fatGrams * factor)
    }

    static func serving(_ base: String, factor: Double) -> String {
        let base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard factor != 1 else { return base }
        let amount = factor == 0.5 ? "\u{00BD}" : factor == 1.5 ? "1\u{00BD}" : "\(Int(factor))"
        return base.isEmpty ? "\(amount) serving" : "\(amount) \u{00D7} \(base)"
    }

    static let implausibleCalories: Double = 2_000

    static func isImplausible(_ macros: NutritionMacros) -> Bool {
        macros.calories > implausibleCalories
    }
}

enum NutritionText {
    static func macroLine(_ m: NutritionMacros) -> String {
        "P\u{00A0}\(grams(m.proteinGrams)) \u{00B7} C\u{00A0}\(grams(m.carbohydrateGrams)) \u{00B7} F\u{00A0}\(grams(m.fatGrams))"
    }

    static func kcal(_ m: NutritionMacros) -> String { kcal(m.calories) }

    static func kcal(_ calories: Double) -> String {
        "\(Int(calories.rounded()).formatted())\u{00A0}kcal"
    }

    static func grams(_ grams: Double) -> String { "\(Int(grams.rounded()))\u{00A0}g" }

    static func measure(_ label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("1 "), trimmed.dropFirst(2).first?.isNumber == true else { return trimmed }
        return String(trimmed.dropFirst(2))
    }

    static func serving(_ label: String, grams: Double?) -> String {
        GroundedFoodEstimate.serving(measure(label), grams: grams)
    }

    static func mealTitle(_ meal: MealEntry) -> String {
        let trimmedName = meal.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { return trimmedName }
        let names = meal.items.map(\.name)
        guard names.count > 3 else { return names.joined(separator: ", ") }
        return "\(names.prefix(2).joined(separator: ", ")) +\(names.count - 2) more"
    }
}
#endif

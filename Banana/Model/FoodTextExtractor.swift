#if BANANA_MODULE_FOOD
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

struct ExtractedFoodItem: Hashable, Sendable {
    var name: String
    var quantityPhrase: String
    var estimatedCalories: Double
    var estimatedProteinGrams: Double
    var estimatedCarbGrams: Double
    var estimatedFatGrams: Double
}

struct ResolvedFoodItem: Hashable, Identifiable, Sendable {
    enum Source: Hashable, Sendable {
        case learned
        case catalog
        case database
        case aiEstimate
        case manual
        case saved
    }

    var id = UUID()
    var name: String
    var serving: String
    var macros: NutritionMacros
    var confidence: Double
    var source: Source
    var grams: Double? = nil
    var reference: FoodReference? = nil

    var isConfident: Bool { confidence >= 0.9 }

    var badgeText: String {
        switch source {
        case .learned: return "From your past entries"
        case .catalog: return "From catalog"
        case .database: return "\(reference?.sourceName ?? "USDA") \u{00B7} check the portion"
        case .aiEstimate: return "AI estimate — check this"
        case .manual: return "Enter manually"
        case .saved: return "Already saved"
        }
    }

    func asMealItem() -> MealItem {
        MealItem(id: id, name: name, serving: serving, macros: macros, confidence: confidence,
                 grams: grams, reference: reference)
    }

}

extension ResolvedFoodItem {
    init(grounded item: MealItem, serving fallback: String) {
        self.init(name: item.name, serving: item.serving.isEmpty ? fallback : item.serving, macros: item.macros,
                  confidence: item.confidence ?? GroundedFoodEstimate.guessConfidence,
                  source: item.reference == nil ? .aiEstimate : .database,
                  grams: item.grams, reference: item.reference)
    }
}

enum FoodTextExtractor {
    static var available: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            return SystemLanguageModel.default.availability == .available
        }
        #endif
        return false
    }

    static func extract(_ phrase: String,
                        learned: @Sendable (String) -> FoodCorrection? = { _ in nil },
                        myFoods: [MyFood] = []) async -> [ResolvedFoodItem] {
        await extract(phrase, catalogMatch: GenericFoodCatalog.match(name:), learned: learned,
                      mine: { MyFoods.item(name: $0, quantity: $1, in: myFoods) })
    }

    static func extract(_ phrase: String,
                        catalogMatch: (String) -> GenericFood?,
                        learned: @Sendable (String) -> FoodCorrection? = { _ in nil },
                        mine: @Sendable (String, String) -> MealItem? = { _, _ in nil },
                        groundedItem: @escaping @Sendable (String, String, Intelligence.Availability) async -> MealItem? = {
                            await GroundedFoodEstimate.item(name: $0, quantity: $1, availability: $2)
                        }) async -> [ResolvedFoodItem] {
        let trimmed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard available else { return [manualFallback(trimmed)] }

        let availability = Intelligence.current
        let parts = await splitIntoItems(trimmed, availability: availability)
        guard !parts.isEmpty else { return [manualFallback(trimmed)] }

        let needsEstimate = parts.indices.filter {
            learned(parts[$0].name) == nil && mine(parts[$0].name, parts[$0].quantity) == nil
                && catalogUnits(parts[$0].name, parts[$0].quantity, catalogMatch) == nil
        }
        var estimates: [Int: ExtractedFoodItem] = [:]
        var grounded: [Int: MealItem] = [:]
        if !needsEstimate.isEmpty {
            (estimates, grounded) = await withTaskGroup(of: (Int, ExtractedFoodItem?, MealItem?).self) { group in
                var found: [Int: ExtractedFoodItem] = [:]
                var foundGrounded: [Int: MealItem] = [:]
                var pending = needsEstimate[...]
                func submit() {
                    guard let index = pending.popFirst() else { return }
                    let part = parts[index]
                    group.addTask {
                        if let item = await groundedItem(part.name, part.quantity, availability) {
                            return (index, nil, item)
                        }
                        return (index, await estimateNutrition(name: part.name, quantity: part.quantity,
                                                                availability: availability), nil)
                    }
                }
                submit(); submit()
                while let (index, item, groundedItem) = await group.next() {
                    found[index] = item
                    foundGrounded[index] = groundedItem
                    submit()
                }
                return (found.compactMapValues { $0 }, foundGrounded)
            }
        }

        return parts.indices.map { index in
            let part = parts[index]
            if learned(part.name) == nil, let item = mine(part.name, part.quantity) {
                return ResolvedFoodItem(grounded: item, serving: part.quantity)
            }
            if let item = grounded[index], learned(part.name) == nil {
                return ResolvedFoodItem(grounded: item, serving: part.quantity)
            }
            let extracted = estimates[index]
                ?? ExtractedFoodItem(name: part.name, quantityPhrase: part.quantity,
                                     estimatedCalories: 0, estimatedProteinGrams: 0,
                                     estimatedCarbGrams: 0, estimatedFatGrams: 0)
            return resolve(extracted, catalogMatch: catalogMatch, learned: learned)
        }
    }

    struct SplitItem: Hashable, Sendable {
        var name: String
        var quantity: String
    }

    static func splitIntoItems(_ phrase: String,
                               availability: Intelligence.Availability = Intelligence.current) async -> [SplitItem] {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            guard let (session, route) = Intelligence.session(for: .structuring,
                                                          instructions: splitInstructions,
                                                          availability: availability) else { return [] }
            do {
                return try await Intelligence.withTimeout(seconds: 8, route: route) {
                    let response = try await session.respond(
                        to: phrase, generating: GeneratedItemList.self,
                        options: .init(temperature: 0.2, maximumResponseTokens: 400))
                    return response.content.items.compactMap { item in
                        let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return nil }
                        let quantity = item.quantity.trimmingCharacters(in: .whitespacesAndNewlines)
                        return SplitItem(name: name, quantity: quantity.isEmpty ? "1 serving" : quantity)
                    }
                }
            } catch {
                return []
            }
        }
        #endif
        return []
    }

    static func estimateNutrition(name: String, quantity: String,
                                  availability: Intelligence.Availability = Intelligence.current) async -> ExtractedFoodItem? {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            guard let (session, route) = Intelligence.session(for: .knowledge,
                                                              instructions: nutritionInstructions,
                                                              availability: availability) else { return nil }
            let timeout: UInt64 = route == .cloud ? 20 : 8
            do {
                return try await Intelligence.withTimeout(seconds: timeout, route: route) {
                    let response = try await session.respond(
                        to: "\(quantity) \(name)", generating: GeneratedNutrition.self,
                        options: .init(temperature: 0.3, maximumResponseTokens: 200))
                    let n = response.content
                    return ExtractedFoodItem(
                        name: name, quantityPhrase: quantity,
                        estimatedCalories: n.estimatedCalories,
                        estimatedProteinGrams: n.estimatedProteinGrams,
                        estimatedCarbGrams: n.estimatedCarbGrams,
                        estimatedFatGrams: n.estimatedFatGrams)
                }
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    static func resolve(_ item: ExtractedFoodItem,
                        catalogMatch: (String) -> GenericFood? = GenericFoodCatalog.match(name:),
                        learned: (String) -> FoodCorrection? = { _ in nil }) -> ResolvedFoodItem {
        let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let quantity = item.quantityPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let serving = quantity.isEmpty ? "1 serving" : quantity

        if let correction = learned(name) {
            return .init(name: name, serving: correction.serving.isEmpty ? serving : correction.serving,
                        macros: correction.macros, confidence: 1.0, source: .learned)
        }
        if let food = catalogMatch(name), let count = food.units(in: FoodPhrase.quantity(quantity)) {
            let scaled = NutritionMacros(
                calories: food.unitMacros.calories * count,
                proteinGrams: food.unitMacros.proteinGrams * count,
                carbohydrateGrams: food.unitMacros.carbohydrateGrams * count,
                fatGrams: food.unitMacros.fatGrams * count)
            return .init(name: name, serving: serving, macros: scaled, confidence: 1.0, source: .catalog)
        }
        let estimate = NutritionMacros(
            calories: item.estimatedCalories, proteinGrams: item.estimatedProteinGrams,
            carbohydrateGrams: item.estimatedCarbGrams, fatGrams: item.estimatedFatGrams
        ).sanitized
        return .init(name: name, serving: serving, macros: estimate, confidence: 0.35, source: .aiEstimate)
    }

    static func catalogUnits(_ name: String, _ quantity: String, _ catalogMatch: (String) -> GenericFood?) -> Double? {
        catalogMatch(name)?.units(in: FoodPhrase.quantity(quantity.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private static func manualFallback(_ phrase: String) -> ResolvedFoodItem {
        .init(name: phrase, serving: "1 serving", macros: .init(), confidence: 0, source: .manual)
    }

    private static let splitInstructions = """
    You break a short, casual description of food or drink into the distinct items someone is
    logging. Only list what the person actually named or clearly implied — never invent an extra
    item, and never drop one they named. Give each item a specific generic name and the quantity
    they implied. Do not estimate nutrition; that is asked separately.
    """

    private static let nutritionInstructions = """
    You give real-world nutrition figures for one specific quantity of one food or drink. Answer
    for exactly the quantity given, not a standard serving. Do not refuse or leave fields at zero
    because you are unsure — give your best estimate; the app shows it to the person as an estimate
    to check and never logs it silently.
    """

}

#if canImport(FoundationModels)
@available(iOS 26, macOS 26, *)
@Generable
private struct GeneratedItemList {
    @Guide(description: "One entry per distinct food or drink, split on 'and' or a comma. Keep a food together with a preparation or minor addition in the same phrase — 'toast with butter' is one item, not two.")
    var items: [GeneratedItem]
}

@available(iOS 26, macOS 26, *)
@Generable
private struct GeneratedItem {
    @Guide(description: "A specific, generic food or drink name, singular, lowercase. No brand names unless one was stated. E.g. 'egg', 'wheat toast', 'black coffee'.")
    var name: String
    @Guide(description: "The quantity exactly as implied, as a short phrase: '2 large', '1 slice', '1 cup'. Default to '1 serving' if no amount was stated.")
    var quantity: String
}

@available(iOS 26, macOS 26, *)
@Generable
private struct GeneratedNutrition {
    @Guide(description: "Your best honest estimate of calories for this exact quantity, in kcal. Estimate rather than refuse; this will be shown to the person as an estimate to check, not a fact.")
    var estimatedCalories: Double
    @Guide(description: "Estimated protein in grams for this exact quantity.")
    var estimatedProteinGrams: Double
    @Guide(description: "Estimated carbohydrates in grams for this exact quantity.")
    var estimatedCarbGrams: Double
    @Guide(description: "Estimated fat in grams for this exact quantity.")
    var estimatedFatGrams: Double
}

#endif

extension FoodTextExtractor {
    static func estimate(_ parsed: [ResolvedFoodItem]) -> MealEstimate? {
        guard !parsed.isEmpty, !parsed.contains(where: { $0.source == .manual }) else { return nil }
        return MealEstimate(estimator: GroundedFoodEstimate.version, from: .typed,
                            foods: parsed.map { EstimatedFood($0.asMealItem(), amount: .typed) })
    }
}
#endif

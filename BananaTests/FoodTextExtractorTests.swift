import XCTest

final class FoodTextExtractorTests: XCTestCase {
    private lazy var catalog: GenericFoodTable! = GenericFoodCatalog.loadTable(from: Bundle(for: Self.self))

    private func catalogMatch(_ name: String) -> GenericFood? {
        GenericFoodCatalog.match(name: name, in: catalog)
    }

    private func fixture(name: String, quantity: String, calories: Double = 999,
                         protein: Double = 999, carbs: Double = 999, fat: Double = 999) -> ExtractedFoodItem {
        .init(name: name, quantityPhrase: quantity, estimatedCalories: calories,
              estimatedProteinGrams: protein, estimatedCarbGrams: carbs, estimatedFatGrams: fat)
    }

    func testCatalogHitYieldsExactMacrosAndHighConfidence() throws {
        let egg = try XCTUnwrap(catalogMatch("egg"))
        let item = fixture(name: "egg", quantity: "2 large")

        let resolved = FoodTextExtractor.resolve(item, catalogMatch: catalogMatch)

        XCTAssertEqual(resolved.source, .catalog)
        XCTAssertEqual(resolved.confidence, 1.0)
        XCTAssertEqual(resolved.macros.calories, egg.unitMacros.calories * 2, accuracy: 0.01)
        XCTAssertEqual(resolved.macros.proteinGrams, egg.unitMacros.proteinGrams * 2, accuracy: 0.01)
        XCTAssertEqual(resolved.serving, "2 large")
    }

    func testCatalogMissFallsThroughToTheModelsOwnEstimateWithLowConfidence() {
        let item = fixture(name: "xyz-not-a-real-food-123", quantity: "1 bowl",
                           calories: 250, protein: 10, carbs: 20, fat: 5)

        let resolved = FoodTextExtractor.resolve(item, catalogMatch: catalogMatch)

        XCTAssertEqual(resolved.source, .aiEstimate)
        XCTAssertEqual(resolved.confidence, 0.35)
        XCTAssertEqual(resolved.macros.calories, 250)
        XCTAssertEqual(resolved.macros.proteinGrams, 10)
        XCTAssertEqual(resolved.macros.carbohydrateGrams, 20)
        XCTAssertEqual(resolved.macros.fatGrams, 5)
        XCTAssertFalse(resolved.isConfident)
    }

    func testLearnedCorrectionOutranksACatalogMatch() throws {
        XCTAssertNotNil(catalogMatch("egg"))
        let correction = FoodCorrection(
            macros: .init(calories: 999, proteinGrams: 40, carbohydrateGrams: 1, fatGrams: 2),
            serving: "3 large, my usual", observedCount: 2)

        let resolved = FoodTextExtractor.resolve(fixture(name: "egg", quantity: "2 large"),
                                                  catalogMatch: catalogMatch,
                                                  learned: { $0 == "egg" ? correction : nil })

        XCTAssertEqual(resolved.source, .learned)
        XCTAssertEqual(resolved.confidence, 1.0)
        XCTAssertEqual(resolved.macros, correction.macros)
        XCTAssertEqual(resolved.serving, "3 large, my usual")
    }

    private func calories(_ name: String, _ quantity: String) -> (calories: Double, source: ResolvedFoodItem.Source) {
        let resolved = FoodTextExtractor.resolve(fixture(name: name, quantity: quantity), catalogMatch: catalogMatch)
        return (resolved.macros.calories, resolved.source)
    }

    func testAWeightIsDividedByWhatTheUnitWeighs() throws {
        let rice = try XCTUnwrap(catalogMatch("rice"))
        let said = calories("rice", "200 g")
        XCTAssertEqual(said.source, .catalog)
        XCTAssertEqual(said.calories, rice.unitMacros.calories * 200 / 158, accuracy: 0.5)
        let chicken = try XCTUnwrap(catalogMatch("chicken breast"))
        XCTAssertEqual(calories("chicken breast", "6 oz").calories, chicken.unitMacros.calories * 2, accuracy: 1)
    }

    func testAFractionIsAFraction() throws {
        let rice = try XCTUnwrap(catalogMatch("rice"))
        XCTAssertEqual(calories("rice", "1/2 cup").calories, rice.unitMacros.calories / 2, accuracy: 0.5)
        XCTAssertEqual(calories("rice", "1.5 cups").calories, rice.unitMacros.calories * 1.5, accuracy: 0.5)
    }

    func testOneVolumeIsConvertedToAnother() throws {
        let butter = try XCTUnwrap(catalogMatch("butter"))
        XCTAssertEqual(calories("butter", "2 tsp").calories, butter.unitMacros.calories * 2 / 3, accuracy: 1)
        let rice = try XCTUnwrap(catalogMatch("rice"))
        XCTAssertEqual(calories("rice", "a bowl").calories, rice.unitMacros.calories * 1.5, accuracy: 1,
                       "a bowl is about a cup and a half")
    }

    func testACountIsDividedByWhatTheUnitCounts() throws {
        let egg = try XCTUnwrap(catalogMatch("egg"))
        XCTAssertEqual(calories("egg", "3").calories, egg.unitMacros.calories * 3, accuracy: 0.01)
        let taco = try XCTUnwrap(catalogMatch("taco"))
        XCTAssertEqual(calories("tacos", "4").calories, taco.unitMacros.calories * 2, accuracy: 0.01)
    }

    func testAnAmountThatCannotBeComparedIsAnEstimateNotAConfidentGuess() {
        XCTAssertEqual(calories("chicken breast", "1 cup").source, .aiEstimate)
        XCTAssertEqual(calories("egg", "100 g").source, .aiEstimate)
        XCTAssertEqual(calories("rice", "2 slices").source, .aiEstimate)
    }

    func testNoAmountIsOneUnit() throws {
        let rice = try XCTUnwrap(catalogMatch("rice"))
        XCTAssertEqual(calories("rice", "").calories, rice.unitMacros.calories, accuracy: 0.01)
        XCTAssertEqual(calories("rice", "1 serving").calories, rice.unitMacros.calories, accuracy: 0.01)
    }

    func testTheCatalogIsConsultedOnlyWhenItCanPriceTheAmount() {
        XCTAssertNotNil(FoodTextExtractor.catalogUnits("rice", "200 g", catalogMatch))
        XCTAssertNil(FoodTextExtractor.catalogUnits("rice", "2 slices", catalogMatch), "this one goes to the model")
        XCTAssertNil(FoodTextExtractor.catalogUnits("dragon fruit smoothie", "1 cup", catalogMatch))
    }

    func testResolveDefaultsServingWhenQuantityIsEmpty() {
        let resolved = FoodTextExtractor.resolve(fixture(name: "xyz-unknown", quantity: ""),
                                                  catalogMatch: catalogMatch)
        XCTAssertEqual(resolved.serving, "1 serving")
    }

    func testSavedSourceBadgeAndConfidence() {
        let saved = ResolvedFoodItem(name: "Egg", serving: "2 large", macros: .init(), confidence: 1.0, source: .saved)
        XCTAssertTrue(saved.isConfident)
        XCTAssertEqual(saved.badgeText, "Already saved")
    }

    func testMealEntrySourceTextRoundTripsThroughCodable() throws {
        let entry = MealEntry(items: [MealItem(name: "Eggs", serving: "2 large", macros: .init())],
                              note: "two eggs", source: .text)

        let data = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(MealEntry.self, from: data)

        XCTAssertEqual(decoded.source, .text)
        XCTAssertEqual(decoded.note, "two eggs")
    }
}

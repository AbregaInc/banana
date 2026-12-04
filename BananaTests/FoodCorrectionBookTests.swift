import XCTest

final class FoodCorrectionBookTests: XCTestCase {
    private func macros(_ calories: Double) -> NutritionMacros {
        .init(calories: calories, proteinGrams: 10, carbohydrateGrams: 5, fatGrams: 2)
    }

    func testOneEditDoesNotTeachAStandingCorrection() {
        var corrections: [String: FoodCorrection] = [:]
        FoodCorrectionBook.recordEdit(name: "egg", macros: macros(150), serving: "2 large", into: &corrections)

        XCTAssertNil(FoodCorrectionBook.lookup("egg", in: corrections))
        XCTAssertEqual(corrections["egg"]?.observedCount, 1)
    }

    func testTwoMatchingEditsPromoteToLearned() {
        var corrections: [String: FoodCorrection] = [:]
        FoodCorrectionBook.recordEdit(name: "egg", macros: macros(150), serving: "2 large", into: &corrections)
        FoodCorrectionBook.recordEdit(name: "egg", macros: macros(155), serving: "2 large", into: &corrections)

        let learned = FoodCorrectionBook.lookup("egg", in: corrections)
        XCTAssertEqual(learned?.macros.calories, 155)
        XCTAssertEqual(learned?.serving, "2 large")
    }

    func testEditOutsideToleranceResetsInsteadOfPromoting() {
        var corrections: [String: FoodCorrection] = [:]
        FoodCorrectionBook.recordEdit(name: "egg", macros: macros(150), serving: "2 large", into: &corrections)
        FoodCorrectionBook.recordEdit(name: "egg", macros: macros(600), serving: "4 large", into: &corrections)

        XCTAssertEqual(corrections["egg"]?.observedCount, 1)
        XCTAssertEqual(corrections["egg"]?.macros.calories, 600)
        XCTAssertNil(FoodCorrectionBook.lookup("egg", in: corrections))
    }

    func testLookupNormalizesCaseAndWhitespace() {
        var corrections: [String: FoodCorrection] = [:]
        FoodCorrectionBook.recordEdit(name: "  Egg ", macros: macros(150), serving: "2 large", into: &corrections)
        FoodCorrectionBook.recordEdit(name: "egg", macros: macros(150), serving: "2 large", into: &corrections)

        XCTAssertNotNil(FoodCorrectionBook.lookup("EGG", in: corrections))
    }

    func testRecordEditIgnoresAnEmptyName() {
        var corrections: [String: FoodCorrection] = [:]
        FoodCorrectionBook.recordEdit(name: "   ", macros: macros(150), serving: "1", into: &corrections)
        XCTAssertTrue(corrections.isEmpty)
    }

    private struct SnapshotShape: Decodable {
        var meals: [MealEntry]
        var foodCorrections: [String: FoodCorrection]

        private enum CodingKeys: String, CodingKey { case meals, foodCorrections }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            meals = try container.decodeIfPresent([MealEntry].self, forKey: .meals) ?? []
            foodCorrections = try container.decodeIfPresent([String: FoodCorrection].self, forKey: .foodCorrections) ?? [:]
        }
    }

    func testSnapshotDecodesAFileWrittenBeforeCorrectionsExisted() throws {
        let oldStyleJSON = """
        {"version":1,"meals":[{"id":"5C9C3B6E-2B1E-4C1A-8B1E-9C1A2B1E2B1E","date":0,
        "items":[{"id":"5C9C3B6E-2B1E-4C1A-8B1E-9C1A2B1E2B12","name":"Oatmeal","serving":"1 cup",
        "macros":{"calories":150,"proteinGrams":5,"carbohydrateGrams":27,"fatGrams":3}}],
        "note":"","source":"manual"}],"supplements":[],"supplementLogs":[],"workoutPlans":[],
        "workoutCompletions":[]}
        """
        let decoded = try JSONDecoder().decode(SnapshotShape.self, from: Data(oldStyleJSON.utf8))

        XCTAssertEqual(decoded.meals.count, 1)
        XCTAssertEqual(decoded.meals.first?.items.first?.name, "Oatmeal")
        XCTAssertTrue(decoded.foodCorrections.isEmpty)
    }

    func testSnapshotDecodesFoodCorrectionsWhenPresent() throws {
        let json = """
        {"meals":[],"foodCorrections":{"egg":{"macros":{"calories":150,"proteinGrams":12,
        "carbohydrateGrams":1,"fatGrams":10},"serving":"2 large","observedCount":2}}}
        """
        let decoded = try JSONDecoder().decode(SnapshotShape.self, from: Data(json.utf8))

        XCTAssertEqual(decoded.foodCorrections["egg"]?.observedCount, 2)
        XCTAssertEqual(decoded.foodCorrections["egg"]?.macros.calories, 150)
    }
}

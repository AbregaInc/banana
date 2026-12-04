import XCTest

final class ProductRecordCleanerTests: XCTestCase {
    func testAllCapsNameIsTitleCasedWithNoRedundantBrandOrPackSize() {
        let cleaned = ProductRecordCleaner.deterministicClean(name: "OPTI-MEN", brand: "Optimum Nutrition", serving: "3 Tablets")

        XCTAssertEqual(cleaned.name, "Opti-Men")
        XCTAssertEqual(cleaned.brand, "Optimum Nutrition")
        XCTAssertFalse(cleaned.usedModel)
    }

    func testRepeatedBrandAndPackCountAreStrippedButDoseIsKept() {
        let raw = "Nature Made Vitamin D3 2000 IU (50 mcg), Bone Health and Immune Support Softgels, USP Verified - 250ct"
        let cleaned = ProductRecordCleaner.deterministicClean(name: raw, brand: "Nature Made", serving: "")

        XCTAssertFalse(cleaned.name.localizedCaseInsensitiveContains("Nature Made"),
                       "the brand is shown separately; it should not also open the name")
        XCTAssertFalse(cleaned.name.contains("250ct"), "pack count must be stripped")
        XCTAssertTrue(cleaned.name.contains("2000 IU"), "a dose amount is not a pack size and must survive")
        XCTAssertTrue(cleaned.name.contains("50 mcg"), "a dose amount is not a pack size and must survive")
    }

    func testGenuinelyGenericNameIsLeftAlone() {
        let cleaned = ProductRecordCleaner.deterministicClean(name: "Fish oil", brand: "Nature Made", serving: "2 softgels")
        XCTAssertEqual(cleaned.name, "Fish oil")
    }

    func testAllCapsBrandOnlyFieldIsFixedTooNotJustTheName() {
        let cleaned = ProductRecordCleaner.deterministicClean(name: "Zinc Picolinate 50 mg", brand: "NOW", serving: "1 capsule")
        XCTAssertEqual(cleaned.brand, "Now")
    }

    func testEmptyBrandLeavesNameUntouchedByBrandStripping() {
        let cleaned = ProductRecordCleaner.deterministicClean(name: "Melatonin 5 mg", brand: "", serving: "1 Tablet")
        XCTAssertEqual(cleaned.name, "Melatonin 5 mg")
        XCTAssertEqual(cleaned.brand, "")
    }

    func testNameThatIsOnlyTheBrandIsNotReducedToEmpty() {
        let cleaned = ProductRecordCleaner.deterministicClean(name: "Solgar", brand: "Solgar", serving: "")
        XCTAssertFalse(cleaned.name.isEmpty)
    }

    func testMultipleUnitCountsAreStrippedFromAVerboseUPCitemdbTitle() {
        let raw = "Optimum Nutrition Opti-Men Multivitamin (150ct)"
        let cleaned = ProductRecordCleaner.deterministicClean(name: raw, brand: "Optimum Nutrition", serving: "")
        XCTAssertFalse(cleaned.name.contains("150ct"))
        XCTAssertFalse(cleaned.name.localizedCaseInsensitiveContains("Optimum Nutrition"))
        XCTAssertTrue(cleaned.name.contains("Opti-Men"))
    }

    func testServingIsTrimmedButOtherwiseUntouched() {
        let cleaned = ProductRecordCleaner.deterministicClean(name: "Magnesium Citrate 200 mg", brand: "NOW", serving: "  1 serving (2 g)  ")
        XCTAssertEqual(cleaned.serving, "1 serving (2 g)")
    }
}

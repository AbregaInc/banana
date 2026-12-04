import XCTest

final class BarcodeDSLDTests: XCTestCase {

    func testUPCA12DigitBarcodeRegroupsToDocumentedForm() {
        XCTAssertEqual(BarcodeProductLookup.dsldSearchQuery(forBarcode: "031604026783"), "\"0 31604 02678 3\"")
    }

    func testZeroPaddedEAN13BarcodeStripsToUPCA12BeforeRegrouping() {
        XCTAssertEqual(BarcodeProductLookup.dsldSearchQuery(forBarcode: "0031604026783"), "\"0 31604 02678 3\"")
    }

    func testAnotherRealBarcodeRegroupsCorrectly() {
        XCTAssertEqual(BarcodeProductLookup.dsldSearchQuery(forBarcode: "0733739003737"), "\"7 33739 00373 7\"")
        XCTAssertEqual(BarcodeProductLookup.dsldSearchQuery(forBarcode: "733739003737"), "\"7 33739 00373 7\"")
    }

    func testGenuineEAN13NotStartingWithZeroIsNotAttempted() {
        XCTAssertNil(BarcodeProductLookup.dsldSearchQuery(forBarcode: "4250752201910"))
    }

    func testNonNumericOrWrongLengthBarcodeIsNotAttempted() {
        XCTAssertNil(BarcodeProductLookup.dsldSearchQuery(forBarcode: "12345678"))
        XCTAssertNil(BarcodeProductLookup.dsldSearchQuery(forBarcode: "12ab34567890"))
    }

    func testSearchURLQuotesAndPercentEncodesTheGroupedQuery() throws {
        let url = try XCTUnwrap(BarcodeProductLookup.dsldSearchURL(forBarcode: "031604026783"))
        XCTAssertEqual(url.absoluteString, "https://api.ods.od.nih.gov/dsld/v9/search-filter?q=%220%2031604%2002678%203%22&status=2")
    }

    func testMatchingUpcSkuAccepted() {
        XCTAssertTrue(BarcodeProductLookup.matchesDSLDUpcSku("0 31604 01277 9", barcode: "031604012779"))
        XCTAssertTrue(BarcodeProductLookup.matchesDSLDUpcSku("0 31604 01277 9", barcode: "0031604012779"))
    }

    func testMismatchedUpcSkuRejected() {
        XCTAssertFalse(BarcodeProductLookup.matchesDSLDUpcSku("0 31604 01277 9", barcode: "999999999999"))
    }

    func testEmptyOrUnparseableUpcSkuRejected() {
        XCTAssertFalse(BarcodeProductLookup.matchesDSLDUpcSku("", barcode: "031604012779"))
        XCTAssertFalse(BarcodeProductLookup.matchesDSLDUpcSku("not a upc", barcode: "031604012779"))
    }

    private func fixture(_ key: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "DSLDFixtures", withExtension: "json"))
        let all = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
        return Data(try XCTUnwrap(all[key]).utf8)
    }

    func testMatchingLabelResponseParsesWithCleanFields() throws {
        let fields = try XCTUnwrap(
            BarcodeProductLookup.parseDSLDLabelResponse(try fixture("natureMadeZinc"), barcode: "031604012779"))

        XCTAssertEqual(fields.source, .dsld)
        XCTAssertEqual(fields.name, "Zinc 30 mg")
        XCTAssertEqual(fields.brand, "Nature Made")
        XCTAssertEqual(fields.serving, "1 Tablet(s)")
        XCTAssertNil(fields.macros, "DSLD never carries a Nutrition Facts panel")
    }

    func testMatchingLabelResponseAlsoParsesForTheZeroPaddedBarcodeForm() throws {
        let fields = try XCTUnwrap(
            BarcodeProductLookup.parseDSLDLabelResponse(try fixture("natureMadeZinc"), barcode: "0031604012779"))
        XCTAssertEqual(fields.name, "Zinc 30 mg")
    }

    func testLabelResponseRejectedWhenBarcodeDoesNotMatchUpcSku() throws {
        XCTAssertNil(BarcodeProductLookup.parseDSLDLabelResponse(try fixture("natureMadeZinc"), barcode: "111111111111"))
    }

    func testSecondRealLabelResponseParsesWithMultiPartServing() throws {
        let fields = try XCTUnwrap(
            BarcodeProductLookup.parseDSLDLabelResponse(try fixture("nowB12"), barcode: "733739004680"))
        XCTAssertEqual(fields.name, "B-12 1,000 mcg")
        XCTAssertEqual(fields.brand, "NOW")
    }

    func testMalformedLabelResponseParsesAsNilRatherThanCrashing() {
        XCTAssertNil(BarcodeProductLookup.parseDSLDLabelResponse(Data("not json".utf8), barcode: "031604012779"))
        XCTAssertNil(BarcodeProductLookup.parseDSLDLabelResponse(Data(), barcode: "031604012779"))
    }

    func testIngredientPanelIsParsedFromARealLabel() throws {
        let fields = BarcodeProductLookup.parseDSLDLabelResponse(try fixture("natureMadeZinc"),
                                                                barcode: "031604012779")
        XCTAssertEqual(fields?.ingredients, ["Zinc"])
    }

    func testNormalisedGroupNameBeatsTheLabelsOwnWording() {
        let rows = [
            BarcodeProductLookup.DSLDLabelResponse.IngredientRow(
                name: "Ferrous Fumarate", ingredientGroup: "Iron", category: "mineral", nestedRows: nil),
            BarcodeProductLookup.DSLDLabelResponse.IngredientRow(
                name: "Proprietary Herb Blend", ingredientGroup: nil, category: "blend", nestedRows: nil),
        ]
        XCTAssertEqual(BarcodeProductLookup.dsldIngredients(rows), ["Iron", "Proprietary Herb Blend"])
    }

    func testBlendRowsAreWalkedSoAMultivitaminsMineralsAreVisible() {
        let rows = [
            BarcodeProductLookup.DSLDLabelResponse.IngredientRow(
                name: "Mineral Blend", ingredientGroup: nil, category: "blend",
                nestedRows: [
                    .init(name: "Ferrous Fumarate", ingredientGroup: "Iron", category: "mineral", nestedRows: nil),
                    .init(name: "Calcium Carbonate", ingredientGroup: "Calcium", category: "mineral", nestedRows: nil),
                ]),
        ]
        let ingredients = BarcodeProductLookup.dsldIngredients(rows)
        XCTAssertEqual(ingredients, ["Mineral Blend", "Iron", "Calcium"])
        let found = SupplementInteractions.substances(in: ingredients.joined(separator: " "))
        XCTAssertTrue(found.isSuperset(of: [.iron, .calcium]))
    }

    func testALabelWithNoIngredientPanelYieldsNoIngredientsRatherThanFailing() {
        XCTAssertEqual(BarcodeProductLookup.dsldIngredients(nil), [])
    }
}

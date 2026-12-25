import XCTest

final class FoodCaptureDraftTests: XCTestCase {
    private struct TestRow: Equatable {
        let id: UUID
        var name: String
        var provenance: FoodRowProvenance
        var isEdited: Bool
    }

    private func resolved(_ name: String, id: UUID = UUID(), confidence: Double = 1.0,
                          source: ResolvedFoodItem.Source = .catalog) -> ResolvedFoodItem {
        ResolvedFoodItem(id: id, name: name, serving: "1 serving",
                         macros: NutritionMacros(calories: 120, proteinGrams: 10, carbohydrateGrams: 12, fatGrams: 4),
                         confidence: confidence, source: source)
    }

    func testMergePreservesCuratedAndEditedRowsWhileReplacingUneditedExtractedRows() {
        let usualID = UUID()
        let searchedID = UUID()
        let scannedID = UUID()
        let manualID = UUID()
        let editedExtractedID = UUID()
        let uneditedExtractedID = UUID()

        let existing = [
            TestRow(id: usualID, name: "Greek yogurt", provenance: .usual, isEdited: false),
            TestRow(id: uneditedExtractedID, name: "Old toast", provenance: .extracted, isEdited: false),
            TestRow(id: searchedID, name: "Protein bar", provenance: .searched, isEdited: false),
            TestRow(id: scannedID, name: "Oat milk", provenance: .scanned, isEdited: false),
            TestRow(id: manualID, name: "Homemade salsa", provenance: .manual, isEdited: false),
            TestRow(id: editedExtractedID, name: "Edited eggs", provenance: .extracted, isEdited: true)
        ]
        let existingParsed = [
            resolved("Greek yogurt", id: usualID, source: .saved),
            resolved("Old toast", id: uneditedExtractedID, source: .catalog),
            resolved("Edited eggs", id: editedExtractedID, source: .aiEstimate)
        ]

        let freshItem = resolved("Avocado", confidence: 0.35, source: .aiEstimate)
        let freshRow = TestRow(id: freshItem.id, name: freshItem.name, provenance: .extracted, isEdited: false)

        let merged = FoodCaptureMerge.merge(
            existing: existing,
            existingParsedItems: existingParsed,
            existingOpenRows: [manualID, uneditedExtractedID],
            newExtracted: [freshRow],
            newResolvedItems: [freshItem],
            id: \.id,
            provenance: \.provenance,
            isEdited: \.isEdited
        )

        XCTAssertEqual(merged.rows.map(\.id), [usualID, searchedID, scannedID, manualID, editedExtractedID, freshItem.id])
        XCTAssertEqual(merged.parsedItems.map(\.id), [usualID, editedExtractedID, freshItem.id])
        XCTAssertEqual(merged.openRows, [manualID, freshItem.id])
    }

    func testMergePreservesExistingRowsAndOpensOnlyFirstUnconfidentNewRow() {
        let existingID = UUID()
        let existing = [TestRow(id: existingID, name: "Saved oatmeal", provenance: .existing, isEdited: false)]
        let confident = resolved("Banana", confidence: 1.0)
        let firstGuess = resolved("Smoothie", confidence: 0.35, source: .aiEstimate)
        let secondGuess = resolved("Granola", confidence: 0.35, source: .aiEstimate)
        let newRows = [confident, firstGuess, secondGuess].map {
            TestRow(id: $0.id, name: $0.name, provenance: .extracted, isEdited: false)
        }

        let merged = FoodCaptureMerge.merge(
            existing: existing,
            existingParsedItems: [],
            existingOpenRows: [],
            newExtracted: newRows,
            newResolvedItems: [confident, firstGuess, secondGuess],
            id: \.id,
            provenance: \.provenance,
            isEdited: \.isEdited
        )

        XCTAssertEqual(merged.rows.map(\.id), [existingID, confident.id, firstGuess.id, secondGuess.id])
        XCTAssertEqual(merged.openRows, [firstGuess.id])
    }

    func testParseSnapshotRestoresExactPreParseState() {
        let keptID = UUID()
        let oldExtractedID = UUID()
        let oldRows = [
            TestRow(id: keptID, name: "Searched apple", provenance: .searched, isEdited: false),
            TestRow(id: oldExtractedID, name: "2 eggs", provenance: .extracted, isEdited: false)
        ]
        let oldParsed = [resolved("2 eggs", id: oldExtractedID)]
        let snapshot = FoodCaptureParseSnapshot(
            rows: oldRows,
            parsedItems: oldParsed,
            openRows: [keptID],
            parsedPhrase: "2 eggs",
            confirmed: true,
            hasParsed: true
        )

        var rows = oldRows
        var parsedItems = oldParsed
        var openRows: Set<UUID> = [keptID]
        var parsedPhrase = "2 eggs"
        var confirmed = true
        var hasParsed = true

        let replacement = resolved("3 eggs", confidence: 0.4, source: .aiEstimate)
        let merged = FoodCaptureMerge.merge(
            existing: rows,
            existingParsedItems: parsedItems,
            existingOpenRows: openRows,
            newExtracted: [TestRow(id: replacement.id, name: replacement.name, provenance: .extracted, isEdited: false)],
            newResolvedItems: [replacement],
            id: \.id,
            provenance: \.provenance,
            isEdited: \.isEdited
        )
        rows = merged.rows
        parsedItems = merged.parsedItems
        openRows = merged.openRows
        parsedPhrase = "3 eggs"
        confirmed = false
        hasParsed = true

        XCTAssertEqual(rows.map(\.name), ["Searched apple", "3 eggs"])
        XCTAssertEqual(parsedPhrase, "3 eggs")
        XCTAssertFalse(confirmed)

        rows = snapshot.rows
        parsedItems = snapshot.parsedItems
        openRows = snapshot.openRows
        parsedPhrase = snapshot.parsedPhrase
        confirmed = snapshot.confirmed
        hasParsed = snapshot.hasParsed

        XCTAssertEqual(rows, oldRows)
        XCTAssertEqual(parsedItems, oldParsed)
        XCTAssertEqual(openRows, [keptID])
        XCTAssertEqual(parsedPhrase, "2 eggs")
        XCTAssertTrue(confirmed)
        XCTAssertTrue(hasParsed)
    }

    func testToolbarKeepsSaveAfterFirstParseAndShowsInlineEstimateOnPhraseEdit() {
        XCTAssertTrue(FoodCaptureToolbar.showsToolbarEstimate(readsPhrase: true, hasParsed: false))
        XCTAssertFalse(FoodCaptureToolbar.showsToolbarEstimate(readsPhrase: true, hasParsed: true))
        XCTAssertFalse(FoodCaptureToolbar.showsToolbarEstimate(readsPhrase: false, hasParsed: false))

        XCTAssertFalse(FoodCaptureToolbar.showsInlineEstimate(embedded: false, hasParsed: false, phraseChanged: true))
        XCTAssertFalse(FoodCaptureToolbar.showsInlineEstimate(embedded: false, hasParsed: true, phraseChanged: false))
        XCTAssertTrue(FoodCaptureToolbar.showsInlineEstimate(embedded: false, hasParsed: true, phraseChanged: true))
        XCTAssertTrue(FoodCaptureToolbar.showsInlineEstimate(embedded: true, hasParsed: false, phraseChanged: false))
    }

    func testNewMealDirtyStateIgnoresEmptyAndUntouchedBlankManualRow() {
        let blankManual = FoodCaptureRowSnapshot(
            id: UUID(),
            name: "",
            serving: "1 serving",
            macros: NutritionMacros(),
            grams: nil,
            provenance: .manual
        )
        XCTAssertFalse(FoodCaptureDirtyState.hasUnsavedChangesForNewMeal(
            phrase: "   ",
            mealName: "",
            eatenAt: nil,
            rows: []
        ))
        XCTAssertFalse(FoodCaptureDirtyState.hasUnsavedChangesForNewMeal(
            phrase: "",
            mealName: "",
            eatenAt: nil,
            rows: [blankManual]
        ))

        let namedManual = FoodCaptureRowSnapshot(
            id: blankManual.id,
            name: "Toast",
            serving: "1 serving",
            macros: NutritionMacros(),
            grams: nil,
            provenance: .manual
        )
        XCTAssertTrue(FoodCaptureDirtyState.hasUnsavedChangesForNewMeal(
            phrase: "",
            mealName: "",
            eatenAt: nil,
            rows: [namedManual]
        ))
        XCTAssertTrue(FoodCaptureDirtyState.hasUnsavedChangesForNewMeal(
            phrase: "2 eggs",
            mealName: "",
            eatenAt: nil,
            rows: []
        ))
        XCTAssertTrue(FoodCaptureDirtyState.hasUnsavedChangesForNewMeal(
            phrase: "",
            mealName: "Lunch",
            eatenAt: nil,
            rows: []
        ))
        XCTAssertTrue(FoodCaptureDirtyState.hasUnsavedChangesForNewMeal(
            phrase: "",
            mealName: "",
            eatenAt: Date(timeIntervalSince1970: 1_700_000_000),
            rows: []
        ))
    }

    func testExistingMealDirtyStateDetectsEdits() {
        let rowID = UUID()
        let row = FoodCaptureRowSnapshot(
            id: rowID,
            name: "Yogurt",
            serving: "1 cup",
            macros: NutritionMacros(calories: 160, proteinGrams: 18, carbohydrateGrams: 9, fatGrams: 4),
            grams: 245,
            provenance: .existing
        )
        let initial = FoodCaptureDirtySnapshot(mealName: "Breakfast", eatenAt: Date(timeIntervalSince1970: 1000), rows: [row])
        XCTAssertFalse(FoodCaptureDirtyState.hasUnsavedChangesForExistingMeal(current: initial, initial: initial))

        let editedRow = FoodCaptureRowSnapshot(
            id: rowID,
            name: "Yogurt",
            serving: "1 cup",
            macros: NutritionMacros(calories: 200, proteinGrams: 18, carbohydrateGrams: 9, fatGrams: 4),
            grams: 245,
            provenance: .existing
        )
        let edited = FoodCaptureDirtySnapshot(mealName: "Breakfast", eatenAt: Date(timeIntervalSince1970: 1000), rows: [editedRow])
        XCTAssertTrue(FoodCaptureDirtyState.hasUnsavedChangesForExistingMeal(current: edited, initial: initial))
    }

    func testMealDumpDirtyStateChecksPhotosNotesWordsAndActiveLoads() {
        XCTAssertFalse(SheetDraftDirtyState.mealDumpHasUnsavedChanges(
            photoCount: 0,
            notes: ["", "   "],
            words: " \n ",
            readingCount: 0
        ))
        XCTAssertTrue(SheetDraftDirtyState.mealDumpHasUnsavedChanges(
            photoCount: 1,
            notes: [],
            words: "",
            readingCount: 0
        ))
        XCTAssertTrue(SheetDraftDirtyState.mealDumpHasUnsavedChanges(
            photoCount: 0,
            notes: ["Curry"],
            words: "",
            readingCount: 0
        ))
        XCTAssertTrue(SheetDraftDirtyState.mealDumpHasUnsavedChanges(
            photoCount: 0,
            notes: [],
            words: "oatmeal",
            readingCount: 0
        ))
        XCTAssertTrue(SheetDraftDirtyState.mealDumpHasUnsavedChanges(
            photoCount: 0,
            notes: [],
            words: "",
            readingCount: 1
        ))
    }

    func testRoutineDraftDirtyStateComparesCurrentAndInitialValues() {
        struct DraftValue: Equatable {
            var name: String
            var hour: Int
        }
        let initial = DraftValue(name: "Wake", hour: 7)
        XCTAssertFalse(SheetDraftDirtyState.hasUnsavedChanges(current: initial, initial: initial))
        XCTAssertTrue(SheetDraftDirtyState.hasUnsavedChanges(current: DraftValue(name: "Morning", hour: 7), initial: initial))
        XCTAssertTrue(SheetDraftDirtyState.hasUnsavedChanges(current: DraftValue(name: "Wake", hour: 8), initial: initial))
    }
}

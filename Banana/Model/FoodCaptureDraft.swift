#if BANANA_MODULE_FOOD
import Foundation

enum FoodRowProvenance: Equatable, Hashable, Sendable {
    case extracted
    case usual
    case searched
    case scanned
    case manual
    case existing
}

struct FoodCaptureParseSnapshot<Row> {
    let rows: [Row]
    let parsedItems: [ResolvedFoodItem]
    let openRows: Set<UUID>
    let parsedPhrase: String
    let confirmed: Bool
    let hasParsed: Bool
}

struct FoodCaptureMergeResult<Row> {
    let rows: [Row]
    let parsedItems: [ResolvedFoodItem]
    let openRows: Set<UUID>
}

enum FoodCaptureMerge {
    static func shouldPreserve(provenance: FoodRowProvenance, isEdited: Bool) -> Bool {
        switch provenance {
        case .extracted:
            return isEdited
        case .usual, .searched, .scanned, .manual, .existing:
            return true
        }
    }

    static func merge<Row>(
        existing: [Row],
        existingParsedItems: [ResolvedFoodItem],
        existingOpenRows: Set<UUID>,
        newExtracted: [Row],
        newResolvedItems: [ResolvedFoodItem],
        id: (Row) -> UUID,
        provenance: (Row) -> FoodRowProvenance,
        isEdited: (Row) -> Bool
    ) -> FoodCaptureMergeResult<Row> {
        let keptRows = existing.filter { shouldPreserve(provenance: provenance($0), isEdited: isEdited($0)) }
        let keptIDs = Set(keptRows.map(id))
        let mergedRows = keptRows + newExtracted
        let mergedParsedItems = existingParsedItems.filter { keptIDs.contains($0.id) } + newResolvedItems
        var mergedOpenRows = existingOpenRows.intersection(keptIDs)
        if let firstUnconfident = newResolvedItems.first(where: { !$0.isConfident }) {
            mergedOpenRows.insert(firstUnconfident.id)
        }
        return FoodCaptureMergeResult(rows: mergedRows, parsedItems: mergedParsedItems, openRows: mergedOpenRows)
    }
}

enum FoodCaptureToolbar {
    static func showsToolbarEstimate(readsPhrase: Bool, hasParsed: Bool) -> Bool {
        readsPhrase && !hasParsed
    }

    static func showsInlineEstimate(embedded: Bool, hasParsed: Bool, phraseChanged: Bool) -> Bool {
        embedded || (hasParsed && phraseChanged)
    }
}

struct FoodCaptureRowSnapshot: Equatable, Sendable {
    let id: UUID
    let name: String
    let serving: String
    let macros: NutritionMacros
    let grams: Double?
    let provenance: FoodRowProvenance

    var isBlankManualRow: Bool {
        provenance == .manual
            && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && macros.sanitized == NutritionMacros()
            && serving.trimmingCharacters(in: .whitespacesAndNewlines) == "1 serving"
            && grams == nil
    }
}

struct FoodCaptureDirtySnapshot: Equatable, Sendable {
    let mealName: String
    let eatenAt: Date?
    let rows: [FoodCaptureRowSnapshot]
}

enum FoodCaptureDirtyState {
    static func isMeaningfulNewRow(_ row: FoodCaptureRowSnapshot) -> Bool {
        !row.isBlankManualRow
    }

    static func hasUnsavedChangesForNewMeal(
        phrase: String,
        mealName: String,
        eatenAt: Date?,
        rows: [FoodCaptureRowSnapshot]
    ) -> Bool {
        !phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !mealName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || eatenAt != nil
            || rows.contains(where: isMeaningfulNewRow)
    }

    static func hasUnsavedChangesForExistingMeal(
        current: FoodCaptureDirtySnapshot,
        initial: FoodCaptureDirtySnapshot
    ) -> Bool {
        current != initial
    }
}
#endif

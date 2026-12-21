#if BANANA_MODULE_FOOD
import Foundation

struct SupplementEditorDraft: Equatable {
    let existingID: UUID
    let isNew: Bool
    var name: String
    var kind: SupplementSchedule.Kind
    var dose: String
    var time: Date
    var enabled: Bool
    var note: String
    var ingredients: [String]
    var anchor: TimingAnchor?

    init(supplement: SupplementSchedule?, calendar: Calendar = .current) {
        existingID = supplement?.id ?? UUID()
        isNew = supplement == nil
        name = supplement?.name ?? ""
        kind = supplement?.kind ?? .supplement
        dose = supplement?.dose ?? ""
        time = calendar.date(from: .init(hour: supplement?.safeHour ?? 8,
                                         minute: supplement?.safeMinute ?? 0)) ?? Date()
        enabled = supplement?.enabled ?? true
        note = supplement?.note ?? ""
        ingredients = supplement?.ingredients ?? []
        anchor = supplement?.anchor
    }

    var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    mutating func applyCatalogEntry(_ entry: SupplementCatalogEntry) {
        name = entry.displayName
        if !entry.dose.isEmpty { dose = entry.dose }
        if !entry.ingredients.isEmpty { ingredients = entry.ingredients }
    }

    func makeSchedule(calendar: Calendar = .current) -> SupplementSchedule {
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        return SupplementSchedule(
            id: existingID,
            name: name,
            kind: kind,
            dose: dose,
            hour: parts.hour ?? 8,
            minute: parts.minute ?? 0,
            enabled: enabled,
            note: note,
            ingredients: ingredients,
            anchor: anchor
        )
    }
}
#endif

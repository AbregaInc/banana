import Foundation

enum SheetDraftDirtyState {
    static func hasUnsavedChanges<Value: Equatable>(current: Value, initial: Value) -> Bool {
        current != initial
    }

    static func mealDumpHasUnsavedChanges(photoCount: Int, notes: [String], words: String, readingCount: Int) -> Bool {
        photoCount > 0
            || readingCount > 0
            || !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || notes.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

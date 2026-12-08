import Foundation

@MainActor
enum DeleteUndo {
    static func routine(_ id: UUID, in store: RoutineStore) {
        guard let removed = store.delete(id) else { return }
        offer("Deleted \(removed.item.name)") {
            store.restore(removed)
            return nil
        }
    }

    #if BANANA_MODULE_FOOD
    static func workoutPlan(_ id: UUID, in store: WellnessStore) {
        guard let removed = store.deleteWorkoutPlan(id) else { return }
        offer("Deleted \(removed.item.title)") {
            store.restoreWorkoutPlan(removed)
            return nil
        }
    }
    #endif

    static func alarm(_ id: UUID, in store: AlarmStore) {
        guard let alarm = store.cancelOneOff(id) else { return }
        offer("Deleted \(alarm.title)") {
            await store.restoreOneOff(alarm)
        }
    }

    static func extra(_ id: String, named name: String?, changed: @escaping @MainActor () async -> Void) {
        let store = ExceptionStore.shared
        guard let removed = store.removeExtra(id) else { return }
        Task { await changed() }
        offer(name.map { "Deleted extra \($0)" } ?? "Deleted extra") {
            store.restoreExtra(removed)
            await changed()
            return nil
        }
    }

    #if BANANA_MODULE_NOTES
    static func note(_ note: VoiceNote, in store: VoiceNoteStore) {
        let id = note.id
        Task {
            await ToastCenter.shared.deferRemoval(
                id: hidingID(note: id),
                message: "Deleted note",
                failure: { "Couldn\u{2019}t delete: \($0)" }
            ) {
                store.delete(id)
                return nil
            }
        }
    }
    #endif

    #if BANANA_MODULE_PODCASTS
    static func podcast(_ podcast: Podcast, remove: @escaping @MainActor () -> Void) {
        Task {
            await ToastCenter.shared.deferRemoval(
                id: hidingID(podcast: podcast.id),
                message: "Deleted \(podcast.title)",
                failure: { "Couldn\u{2019}t delete: \($0)" }
            ) {
                remove()
                return nil
            }
        }
    }
    #endif

    #if BANANA_MODULE_PODCASTS
    static func listeningHistory(_ store: ListenHistoryStore) {
        Task {
            await ToastCenter.shared.deferRemoval(
                id: listeningHistoryID,
                message: "Cleared history",
                failure: { "Couldn\u{2019}t clear: \($0)" }
            ) {
                store.clear()
                return nil
            }
        }
    }
    #endif

    #if BANANA_MODULE_FOOD
    static func notAMeal(_ id: UUID, in inbox: MealInboxStore) {
        guard let item = inbox.takeOut(id) else { return }
        Task {
            await ToastCenter.shared.deferCommit(
                message: "Deleted meal",
                undo: { inbox.putBack(item) },
                commit: { inbox.discardPhotos(of: item) })
        }
    }
    #endif

    static func hidingID(note id: UUID) -> String { "note|" + id.uuidString }
    static func hidingID(podcast id: UUID) -> String { "podcast|" + id.uuidString }
    static let listeningHistoryID = "listeningHistory"

    private static func offer(_ message: String, undo: @escaping @MainActor () async -> String?) {
        Task { await ToastCenter.shared.offerUndo(message, undo: undo) }
    }
}

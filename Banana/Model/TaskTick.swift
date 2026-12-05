import Foundation

@MainActor
enum TaskTick {
    static func toggle(_ occurrence: Occurrence) {
        guard let id = occurrence.reminderID else { return }
        let store = OccurrenceStore.shared
        if store.hasHeldTick(id) {
            Task { await ToastCenter.shared.performUndo() }
            return
        }
        guard let completed = store.toggleTask(occurrence, holdingWrite: true) else { return }
        let message = TaskTicks.message(title: occurrence.title, completed: completed)
        Task {
            await ToastCenter.shared.deferCommit(message: message,
                                                 undo: { store.undoHeldTick(id) },
                                                 commit: { store.commitHeldTick(id) })
        }
    }
}

#if BANANA_MODULE_WORKOUTS
import Foundation

@MainActor
enum WorkoutRemoval {
    static func visible(_ entries: [WorkoutEntry], hiding hidden: Set<String>) -> [WorkoutEntry] {
        WorkoutEntry.visible(entries, hiding: hidden)
    }

    static func remove(_ entry: WorkoutEntry, fitness: FitnessStore, health: HealthKitStore) {
        guard let summary = entry.summary else { return }
        let start = entry.start
        Task {
            await ToastCenter.shared.deferRemoval(
                id: entry.removalID,
                message: "Deleted \(entry.activity)",
                failure: { "Couldn\u{2019}t delete: \($0)" }
            ) {
                await health.removeHealthHalf(ofWorkoutStarting: start)
                fitness.delete(summary.id)
                return nil
            }
        }
    }
}
#endif

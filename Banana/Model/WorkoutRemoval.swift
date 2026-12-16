#if BANANA_MODULE_WORKOUTS
import Foundation

@MainActor
enum WorkoutRemoval {
    static func visible(_ entries: [WorkoutEntry], hiding hidden: Set<String>) -> [WorkoutEntry] {
        WorkoutEntry.visible(entries, hiding: hidden)
    }

    static func remove(_ entry: WorkoutEntry, fitness: FitnessStore, health: HealthKitStore) {
        guard let removal = entry.removal else { return }
        Task {
            await ToastCenter.shared.deferRemoval(
                id: entry.removalID,
                message: "Deleted \(entry.activity)",
                failure: { "Couldn\u{2019}t delete: \($0)" }
            ) {
                switch removal {
                case .healthOnly(let id):
                    return await health.remove(workoutID: id).failure
                case .recorded(let id, let start):
                    if let failure = await health.removeHealthHalf(ofWorkoutStarting: start) { return failure }
                    fitness.delete(id)
                    return nil
                }
            }
        }
    }
}
#endif

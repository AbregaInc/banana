#if BANANA_MODULE_WORKOUTS
#if DEBUG
import Foundation
import Combine

enum FitnessBatchVerification {
    static func runIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("--verify-fitness-batch") else { return }
        Task { @MainActor in
            await run()
        }
    }

    @MainActor
    private static func run() async {
        let fitness = FitnessStore.shared
        await fitness.whenLoaded()
        let before = fitness.summaries.count

        var publishCount = 0
        let cancellable = fitness.objectWillChange.sink { _ in publishCount += 1 }

        let synthetic: [FitnessSessionSummary] = (0..<50).map { i in
            let session = FitnessSession(
                id: UUID(), start: Date(timeIntervalSinceNow: TimeInterval(-i * 60)), end: nil,
                activity: "verify-fitness-batch", avgHeartRate: nil, totalEnergy: nil,
                totalDistance: nil, samples: [])
            return FitnessSessionSummary(session: session)
        }

        await fitness.applyingCloudBatch {
            for summary in synthetic {
                fitness.adoptCloudSummary(summary)
            }
        }
        cancellable.cancel()

        let after = fitness.summaries.count
        print("[fitness-batch] adopted \(synthetic.count) synthetic summaries inside one applyingCloudBatch scope")
        print("[fitness-batch] objectWillChange fired \(publishCount) time(s) (expect 1)")
        print("[fitness-batch] summaries.count \(before) -> \(after) (expect +\(synthetic.count))")

        for summary in synthetic { fitness.delete(summary.id) }
    }
}
#endif
#endif

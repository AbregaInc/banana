import WatchKit

final class WorkoutRecoveryDelegate: NSObject, WKApplicationDelegate {
    func handleActiveWorkoutRecovery() {
        Task { @MainActor in WorkoutRecorder.shared.recoverActiveWorkout() }
    }

    func applicationDidEnterBackground() {
        DiagnosticJournal.shared.flush()
    }
}

#if BANANA_MODULE_WORKOUTS
import Foundation

enum WorkoutStartDecision: Equatable {
    case proceed
    case refuse(message: String?)
    case endStaleSessionThenProceed
}

enum WorkoutStartGate {
    static let healthKitEndTimeout: TimeInterval = 10

    static func decision(
        isRecording: Bool,
        isRecovering: Bool,
        hasSession: Bool,
        hasBuilder: Bool,
        healthKitEndRequestedAt: Date?,
        now: Date
    ) -> WorkoutStartDecision {
        if isRecording { return .refuse(message: nil) }
        if isRecovering { return .refuse(message: "Still recovering the last workout. Try again in a moment.") }
        if let requested = healthKitEndRequestedAt, now.timeIntervalSince(requested) < healthKitEndTimeout {
            return .refuse(message: "Still closing the last workout. Try again in a moment.")
        }
        if hasSession || hasBuilder { return .endStaleSessionThenProceed }
        return .proceed
    }
}
#endif

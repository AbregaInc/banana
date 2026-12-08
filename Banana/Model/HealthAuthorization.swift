#if BANANA_MODULE_WORKOUTS
import Foundation

enum HealthAuthorization {
    static func read<Status: Sendable>(_ query: @escaping @Sendable () -> Status) async -> Status {
        await Task.detached(priority: .utility, operation: query).value
    }
}
#endif

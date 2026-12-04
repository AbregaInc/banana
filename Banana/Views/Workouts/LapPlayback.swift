#if BANANA_MODULE_WORKOUTS
import Foundation

@MainActor
enum LapPlayback {
    static let stepInterval: Duration = .seconds(1)

    static func run(advance: @escaping () -> Bool) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: stepInterval)
            if Task.isCancelled { return }
            if !advance() { return }
        }
    }
}
#endif

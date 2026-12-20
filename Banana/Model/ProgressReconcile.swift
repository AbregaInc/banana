#if BANANA_MODULE_PODCASTS
import Foundation

enum ProgressTie {
    struct Copy: Equatable {
        var completed: Bool
        var position: Double?
    }

    static func isTie(_ a: Date, _ b: Date) -> Bool {
        abs(a.timeIntervalSince(b)) < 0.001
    }

    static func beats(_ a: Copy, _ b: Copy) -> Bool {
        if a.completed != b.completed { return a.completed }
        if a.completed { return false }
        return (a.position ?? 0) > (b.position ?? 0)
    }
}
#endif

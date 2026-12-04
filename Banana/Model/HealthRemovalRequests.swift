#if BANANA_MODULE_WORKOUTS
import Foundation

struct HealthRemovalRequest: Codable, Hashable, Identifiable, Sendable {
    enum Target: Codable, Hashable, Sendable {
        case pairedWith(start: Date)
        case healthWorkout(UUID)
    }

    var id = UUID()
    var target: Target
    var askedAt: Date

    static let lifetime: TimeInterval = 7 * 24 * 60 * 60

    func isLive(at now: Date) -> Bool { now.timeIntervalSince(askedAt) < Self.lifetime }
}

enum HealthRemovalRequests {
    static let limit = 50

    enum Step: Equatable {
        case wait
        case remove(UUID)
        case expect(Date)
        case drop
    }

    static func step(for request: HealthRemovalRequest, health: [HealthWorkout],
                     summaryStarts: [Date], now: Date) -> Step {
        guard request.isLive(at: now) else { return .drop }
        switch request.target {
        case .healthWorkout(let id):
            return health.contains { $0.id == id } ? .remove(id) : .drop
        case .pairedWith(let start):
            let near: (Date) -> Bool = { abs($0.timeIntervalSince(start)) < WorkoutEntry.matchTolerance }
            if summaryStarts.contains(where: near) { return .wait }
            if let paired = health.first(where: { near($0.start) }) { return .remove(paired.id) }
            return .expect(start)
        }
    }

    static func adding(_ request: HealthRemovalRequest, to list: [HealthRemovalRequest],
                       now: Date) -> [HealthRemovalRequest] {
        var kept = list.filter { $0.isLive(at: now) && $0.target != request.target }
        kept.append(request)
        return Array(kept.suffix(limit))
    }

    static func removedHere(in workouts: [HealthWorkout], tombstones: [PendingRemoval],
                            now: Date) -> Set<UUID> {
        guard !tombstones.isEmpty else { return [] }
        return Set(workouts.filter { workout in
            tombstones.contains { $0.matches(workout.start, workout.end, now: now) }
        }.map(\.id))
    }
}
#endif

#if BANANA_MODULE_WORKOUTS
import Foundation
import Combine

struct WorkoutReviewSubject: Identifiable, Equatable {
    var summary: FitnessSessionSummary?
    var health: HealthWorkout?

    func detailLinkTitle(fromDetail: Bool) -> String? {
        guard !fromDetail else { return nil }
        if summary != nil { return "Full analysis" }
        return health == nil ? nil : "Workout details"
    }

    var id: String { summary.map { "s-\($0.id)" } ?? health.map { "h-\($0.id)" } ?? "none" }
    var activity: String { summary?.activity ?? health?.activity ?? "Workout" }
    var start: Date { summary?.start ?? health?.start ?? .distantPast }
    var end: Date { summary?.end ?? health?.end ?? start }
    var duration: TimeInterval {
        if let summary { return summary.activeDuration }
        if let health { return health.duration > 0 ? health.duration : health.end.timeIntervalSince(health.start) }
        return 0
    }
    var distanceMeters: Double? {
        if let d = summary?.totalDistance, d > 0 { return d }
        if let d = health?.distanceMeters, d > 0 { return d }
        return nil
    }
    var avgHeartRate: Double? {
        if let hr = summary?.avgHeartRate, hr > 0 { return hr }
        if let hr = health?.avgHeartRate, hr > 0 { return hr }
        return nil
    }
    var maxHeartRate: Double? {
        if let hr = health?.maxHeartRate, hr > 0 { return hr }
        if let peak = summary?.heartRateSeries.map(\.bpm).max(), peak > 0 { return peak }
        return nil
    }
    var energyKcal: Double? {
        if let e = summary?.totalEnergy, e > 0 { return e }
        if let e = health?.energyKcal, e > 0 { return e }
        return nil
    }
}

@MainActor
final class WorkoutReviewCoordinator: ObservableObject {
    static let shared = WorkoutReviewCoordinator()

    @Published var pending: WorkoutReviewSubject?

    nonisolated static let freshness: TimeInterval = 36 * 60 * 60
    nonisolated static let matchTolerance: TimeInterval = 90

    private static let lastSeenKey = "workoutReview.lastSeenEnd"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private(set) var lastSeenEnd: Date? {
        get {
            if let date = defaults.object(forKey: Self.lastSeenKey) as? Date { return date }
            let t = defaults.double(forKey: Self.lastSeenKey)
            return t > 0 ? Date(timeIntervalSince1970: t) : nil
        }
        set { defaults.set(newValue, forKey: Self.lastSeenKey) }
    }

    @discardableResult
    func check(summaries: [FitnessSessionSummary], healthWorkouts: [HealthWorkout],
               now: Date = Date()) -> WorkoutReviewSubject? {
        guard pending == nil else { return nil }
        guard let baseline = lastSeenEnd else {
            lastSeenEnd = now
            return nil
        }
        guard let newest = Self.newestWorkout(summaries: summaries, healthWorkouts: healthWorkouts,
                                              after: baseline, now: now) else { return nil }
        lastSeenEnd = newest.end
        pending = newest
        return newest
    }

    nonisolated static func newestWorkout(summaries: [FitnessSessionSummary], healthWorkouts: [HealthWorkout],
                                          after: Date, now: Date) -> WorkoutReviewSubject? {
        let oldest = now.addingTimeInterval(-freshness)
        func isNews(_ end: Date) -> Bool {
            end.timeIntervalSince(after) > 0.001 && end <= now && end >= oldest
        }

        var subjects: [WorkoutReviewSubject] = []
        for summary in summaries {
            guard let end = summary.end, isNews(end) else { continue }
            subjects.append(WorkoutReviewSubject(summary: summary, health: nil))
        }
        for workout in healthWorkouts {
            if let i = subjects.firstIndex(where: { abs($0.start.timeIntervalSince(workout.start)) < matchTolerance }) {
                if subjects[i].health == nil { subjects[i].health = workout }
                continue
            }
            if summaries.contains(where: { abs($0.start.timeIntervalSince(workout.start)) < matchTolerance }) { continue }
            guard isNews(workout.end) else { continue }
            subjects.append(WorkoutReviewSubject(summary: nil, health: workout))
        }
        return subjects.max { $0.end < $1.end }
    }

    nonisolated static func recentPeers(of subject: WorkoutReviewSubject, summaries: [FitnessSessionSummary],
                                        healthWorkouts: [HealthWorkout],
                                        window: TimeInterval = 90 * 24 * 60 * 60) -> [WorkoutReviewSubject] {
        let from = subject.start.addingTimeInterval(-window)
        let activity = subject.activity.lowercased()
        func matches(_ a: String) -> Bool { a.lowercased() == activity }

        var peers: [WorkoutReviewSubject] = []
        for summary in summaries where matches(summary.activity) {
            guard summary.start >= from, summary.start < subject.start,
                  abs(summary.start.timeIntervalSince(subject.start)) >= matchTolerance else { continue }
            peers.append(WorkoutReviewSubject(summary: summary, health: nil))
        }
        for workout in healthWorkouts where matches(workout.activity) {
            guard workout.start >= from, workout.start < subject.start,
                  abs(workout.start.timeIntervalSince(subject.start)) >= matchTolerance else { continue }
            if let i = peers.firstIndex(where: { abs($0.start.timeIntervalSince(workout.start)) < matchTolerance }) {
                if peers[i].health == nil { peers[i].health = workout }
            } else if !summaries.contains(where: { abs($0.start.timeIntervalSince(workout.start)) < matchTolerance }) {
                peers.append(WorkoutReviewSubject(summary: nil, health: workout))
            }
        }
        return peers.sorted { $0.start > $1.start }
    }

    #if DEBUG
    nonisolated static var isSuppressedByLaunchArguments: Bool {
        ProcessInfo.processInfo.arguments.dropFirst().contains { $0.hasPrefix("--") && $0 != "--workout-review" }
    }
    #endif
}
#endif

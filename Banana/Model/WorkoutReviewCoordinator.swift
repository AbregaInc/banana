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

    private nonisolated static func timeBucket(_ date: Date) -> Int {
        Int(floor(date.timeIntervalSinceReferenceDate / matchTolerance))
    }

    private nonisolated static func firstMatchingIndex(near date: Date,
                                                       in subjects: [WorkoutReviewSubject],
                                                       buckets: [Int: [Int]]) -> Int? {
        guard !subjects.isEmpty else { return nil }
        let key = timeBucket(date)
        var best: Int?
        for bucket in (key - 1)...(key + 1) {
            guard let indices = buckets[bucket] else { continue }
            for index in indices {
                if let current = best, index >= current { break }
                if abs(subjects[index].start.timeIntervalSince(date)) < matchTolerance {
                    best = index
                    break
                }
            }
        }
        return best
    }

    private nonisolated static func containsTimestamp(near date: Date, in buckets: [Int: [Date]]) -> Bool {
        let key = timeBucket(date)
        for bucket in (key - 1)...(key + 1) {
            guard let dates = buckets[bucket] else { continue }
            if dates.contains(where: { abs($0.timeIntervalSince(date)) < matchTolerance }) {
                return true
            }
        }
        return false
    }

    nonisolated static func newestWorkout(summaries: [FitnessSessionSummary], healthWorkouts: [HealthWorkout],
                                          after: Date, now: Date) -> WorkoutReviewSubject? {
        let oldest = now.addingTimeInterval(-freshness)
        func isNews(_ end: Date) -> Bool {
            end.timeIntervalSince(after) > 0.001 && end <= now && end >= oldest
        }

        var subjects: [WorkoutReviewSubject] = []
        var subjectBuckets: [Int: [Int]] = [:]
        func appendSubject(_ subject: WorkoutReviewSubject) {
            let index = subjects.count
            subjects.append(subject)
            subjectBuckets[timeBucket(subject.start), default: []].append(index)
        }

        for summary in summaries {
            guard let end = summary.end, isNews(end) else { continue }
            appendSubject(WorkoutReviewSubject(summary: summary, health: nil))
        }

        var summaryStartsByBucket: [Int: [Date]]?
        func hasMatchingSummary(near start: Date) -> Bool {
            if summaryStartsByBucket == nil {
                var indexed: [Int: [Date]] = [:]
                for summary in summaries {
                    indexed[timeBucket(summary.start), default: []].append(summary.start)
                }
                summaryStartsByBucket = indexed
            }
            return containsTimestamp(near: start, in: summaryStartsByBucket!)
        }

        for workout in healthWorkouts {
            if let i = firstMatchingIndex(near: workout.start, in: subjects, buckets: subjectBuckets) {
                if subjects[i].health == nil { subjects[i].health = workout }
                continue
            }
            guard isNews(workout.end) else { continue }
            if hasMatchingSummary(near: workout.start) { continue }
            appendSubject(WorkoutReviewSubject(summary: nil, health: workout))
        }
        return subjects.max { $0.end < $1.end }
    }

    nonisolated static func recentPeers(of subject: WorkoutReviewSubject, summaries: [FitnessSessionSummary],
                                        healthWorkouts: [HealthWorkout],
                                        window: TimeInterval = 90 * 24 * 60 * 60) -> [WorkoutReviewSubject] {
        let from = subject.start.addingTimeInterval(-window)
        let summaryLowerBound = from.addingTimeInterval(-matchTolerance)
        let activity = subject.activity.lowercased()
        func matches(_ a: String) -> Bool { a.lowercased() == activity }

        var peers: [WorkoutReviewSubject] = []
        var peerBuckets: [Int: [Int]] = [:]
        var summaryStartsByBucket: [Int: [Date]] = [:]
        func appendPeer(_ peer: WorkoutReviewSubject) {
            let index = peers.count
            peers.append(peer)
            peerBuckets[timeBucket(peer.start), default: []].append(index)
        }

        for summary in summaries {
            let start = summary.start
            if start >= summaryLowerBound, start <= subject.start {
                summaryStartsByBucket[timeBucket(start), default: []].append(start)
            }
            guard start >= from, start < subject.start,
                  abs(start.timeIntervalSince(subject.start)) >= matchTolerance,
                  matches(summary.activity) else { continue }
            appendPeer(WorkoutReviewSubject(summary: summary, health: nil))
        }
        for workout in healthWorkouts {
            let start = workout.start
            guard start >= from, start < subject.start,
                  abs(start.timeIntervalSince(subject.start)) >= matchTolerance,
                  matches(workout.activity) else { continue }
            if let i = firstMatchingIndex(near: start, in: peers, buckets: peerBuckets) {
                if peers[i].health == nil { peers[i].health = workout }
            } else if !containsTimestamp(near: start, in: summaryStartsByBucket) {
                appendPeer(WorkoutReviewSubject(summary: nil, health: workout))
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

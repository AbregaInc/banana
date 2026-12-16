#if BANANA_MODULE_WORKOUTS
import Foundation

struct WorkoutEntry: Identifiable, Hashable, Sendable {
    let health: HealthWorkout?
    let summary: FitnessSessionSummary?

    var id: String { health.map { "h-\($0.id)" } ?? summary.map { "s-\($0.id)" } ?? "none" }

    func matches(routeID: String) -> Bool {
        routeID == id
            || summary.map { routeID == "s-\($0.id)" } == true
            || health.map { routeID == "h-\($0.id)" } == true
    }
    var start: Date { health?.start ?? summary?.start ?? .distantPast }
    var activity: String { health?.activity ?? summary?.activity ?? "Workout" }
    var duration: TimeInterval { health?.duration ?? summary?.activeDuration ?? 0 }
    var distanceMeters: Double? { health?.distanceMeters ?? summary?.totalDistance }

    static let matchTolerance: TimeInterval = 90

    static func merge(summaries: [FitnessSessionSummary], health: [HealthWorkout],
                      hiddenHealthIDs: Set<UUID> = [],
                      ownBundleID: String? = Bundle.main.bundleIdentifier) -> [WorkoutEntry] {
        let health = hiddenHealthIDs.isEmpty ? health : health.filter { !hiddenHealthIDs.contains($0.id) }
        var buckets: [WorkoutEntry] = []
        var indicesByTimeBucket: [Int: [Int]] = [:]
        func timeBucket(_ date: Date) -> Int {
            Int(floor(date.timeIntervalSinceReferenceDate / matchTolerance))
        }
        func bucket(near date: Date) -> Int? {
            let key = timeBucket(date)
            return ((key - 1)...(key + 1))
                .flatMap { indicesByTimeBucket[$0] ?? [] }
                .filter { abs(buckets[$0].start.timeIntervalSince(date)) < matchTolerance }
                .min { abs(buckets[$0].start.timeIntervalSince(date))
                     < abs(buckets[$1].start.timeIntervalSince(date)) }
        }
        func append(_ entry: WorkoutEntry) {
            let index = buckets.count
            buckets.append(entry)
            indicesByTimeBucket[timeBucket(entry.start), default: []].append(index)
        }
        for summary in summaries where bucket(near: summary.start) == nil {
            append(WorkoutEntry(health: nil, summary: summary))
        }
        for workout in health {
            if let i = bucket(near: workout.start) {
                if let current = buckets[i].health,
                   !WorkoutSourcePreference.prefers(workout, over: current, ownBundleID: ownBundleID) {
                    continue
                }
                buckets[i] = WorkoutEntry(health: workout, summary: buckets[i].summary)
            } else {
                append(WorkoutEntry(health: workout, summary: nil))
            }
        }
        return buckets.sorted { $0.start > $1.start }
    }
}

extension WorkoutEntry {
    enum Detail: Equatable {
        case wide
        case compact
        case healthOnly
    }

    func detail(wide: Bool) -> Detail {
        summary == nil ? .healthOnly : (wide ? .wide : .compact)
    }

    var removalID: String { "workout:" + (summary?.id.uuidString ?? id) }

    enum Removal: Equatable {
        case recorded(UUID, start: Date)
        case healthOnly(UUID)
    }

    var removal: Removal? {
        if let summary { return .recorded(summary.id, start: start) }
        return health.map { .healthOnly($0.id) }
    }

    static func visible(_ entries: [WorkoutEntry], hiding hidden: Set<String>) -> [WorkoutEntry] {
        hidden.isEmpty ? entries : entries.filter { !hidden.contains($0.removalID) }
    }
}

#endif

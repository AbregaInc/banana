#if BANANA_MODULE_WORKOUTS
import Foundation

@MainActor
final class WorkoutMotionCache: ObservableObject {
    static let shared = WorkoutMotionCache()

    private var cache: [UUID: WorkoutMotionCacheEntry] = [:]
    private var inFlight: [UUID: Task<WorkoutMotionCacheEntry, Never>] = [:]
    private var rawCache: [UUID: [FitnessSample]] = [:]
    private var rawInFlight: [UUID: Task<[FitnessSample], Never>] = [:]

    private func rawMotionSamples(for workout: FitnessSessionSummary, fitness: FitnessStore) async -> [FitnessSample] {
        if let cached = rawCache[workout.id] { return cached }
        if let running = rawInFlight[workout.id] { return await running.value }
        let task = Task<[FitnessSample], Never> { @MainActor [weak self] in
            defer { self?.rawInFlight[workout.id] = nil }
            let raw: [FitnessSample]
            if fitness.hasLocalSamples(workout.id) {
                raw = await fitness.samples(for: workout.id, kinds: [.accel, .distance, .strokeCount, .speed, .strideLength])
            } else {
                raw = []
            }
            self?.rawCache[workout.id] = raw
            return raw
        }
        rawInFlight[workout.id] = task
        return await task.value
    }

    func result(for workout: FitnessSessionSummary, fitness: FitnessStore) async -> WorkoutMotionAnalysis.Result? {
        await entry(for: workout, fitness: fitness).result
    }

    func handPath(for workout: FitnessSessionSummary, fitness: FitnessStore) async -> WorkoutHandPath.Analysis? {
        await entry(for: workout, fitness: fitness).handPath
    }

    private func entry(for workout: FitnessSessionSummary, fitness: FitnessStore) async -> WorkoutMotionCacheEntry {
        if let cached = cache[workout.id] { return cached }
        if let running = inFlight[workout.id] { return await running.value }
        let task = Task<WorkoutMotionCacheEntry, Never> { @MainActor [weak self] in
            defer { self?.inFlight[workout.id] = nil }
            let sampleFileSize = fitness.samplesFileSize(workout.id)
            let cacheURL = fitness.motionCacheURL(workout.id)
            if let sampleFileSize {
                let diskLoad = Task.detached(priority: .userInitiated) {
                    WorkoutMotionDiskCache.load(from: cacheURL, sampleFileSize: sampleFileSize)
                }
                if let disk = await diskLoad.value {
                    self?.cache[workout.id] = disk
                    return disk
                }
            }
            guard let self else {
                return WorkoutMotionCacheEntry(version: WorkoutMotionDiskCache.version,
                                               sampleFileSize: sampleFileSize ?? -1,
                                               result: nil, handPath: nil)
            }

            let raw = await self.rawMotionSamples(for: workout, fitness: fitness)
            let accel = raw.filter { $0.kind == .accel }

            let result: WorkoutMotionAnalysis.Result?
            if accel.isEmpty {
                result = nil
            } else {
                let kind = WorkoutActivityKind(activity: workout.activity)
                let boundaries = kind.usesLaps ? Self.lapBoundaries(from: raw) : []
                let hint: WorkoutMotionAnalysis.ActivityHint = kind.isSwim ? .swim : kind.hasFootstepPeriodicity ? .runOrWalk : .other
                let anchor = WorkoutMotionAnalysis.stepRateAnchorHz(from: raw)
                result = await Task.detached(priority: .userInitiated) {
                    WorkoutMotionAnalysis.analyze(accelSamples: accel, lapBoundaries: boundaries, hint: hint,
                                                  cadenceAnchorHz: anchor)
                }.value
            }

            let handPath: WorkoutHandPath.Analysis?
            if raw.isEmpty {
                handPath = nil
            } else {
                let poolLengthMeters = workout.poolLengthMeters
                handPath = await Task.detached(priority: .userInitiated) {
                    WorkoutHandPath.analyze(samples: raw, poolLengthMeters: poolLengthMeters)
                }.value
            }

            let fresh = WorkoutMotionCacheEntry(version: WorkoutMotionDiskCache.version,
                                                 sampleFileSize: sampleFileSize ?? -1,
                                                 result: result, handPath: handPath)
            if let sampleFileSize {
                await Task.detached(priority: .utility) {
                    WorkoutMotionDiskCache.save(fresh, to: cacheURL)
                }.value
            }
            self.cache[workout.id] = fresh
            return fresh
        }
        inFlight[workout.id] = task
        return await task.value
    }

    private static func lapBoundaries(from samples: [FitnessSample]) -> [TimeInterval] {
        [0] + WorkoutHandPath.lapMarks(from: samples)
    }

    func evict(_ id: UUID) {
        cache[id] = nil
        rawCache[id] = nil
    }
}
#endif

#if BANANA_MODULE_WORKOUTS
import Foundation
import HealthKit
import Combine
import CoreLocation

@MainActor
final class HealthKitStore: ObservableObject {
    @Published private(set) var workouts: [HealthWorkout] = [] {
        didSet { workoutsRevision += 1 }
    }
    private(set) var workoutsRevision = 0
    private var allWorkouts: [HealthWorkout] = []
    @Published private(set) var hiddenWorkoutIDs: Set<UUID> = []
    private var pendingRemovals: [PendingRemoval] = []
    private var storedTrends = HealthTrends() { didSet { showTrends() } }
    @Published private(set) var trends = HealthTrends()

    private func showTrends() {
        trends = healthHidden ? HealthTrends() : storedTrends
    }
    @Published private(set) var showsNoHealth = false

    func setShowsNoHealth(_ hidden: Bool) {
        guard hidden != showsNoHealth, !(hidden && DeviceRole.current.isHub) else { return }
        showsNoHealth = hidden
        refreshVisibleWorkouts()
        showTrends()
    }
    @Published private(set) var isImporting = false
    @Published private(set) var didAttemptImport = false
    @Published var errorMessage: String?

    private let deviceAvailable = HKHealthStore.isHealthDataAvailable() && DeviceRole.current.isHub
    private var accessObservation: AnyCancellable?
    private var healthHidden: Bool { showsNoHealth || !FeatureAccessStore.fitnessAllowed }
    var isAvailable: Bool { deviceAvailable && FeatureAccessStore.fitnessAllowed }
    private lazy var store = HKHealthStore()
    private let fileURL: URL
    private var workoutAnchorData: Data?
    private var lastRefreshAt: Date?
    private var refreshTask: Task<Void, Never>?
    private static let maxPendingRemovals = 50
    private struct RangeKey: Hashable, Sendable {
        var start: TimeInterval
        var end: TimeInterval
        var bucket: Int
    }
    private struct MetricRangeKey: Hashable, Sendable {
        var range: RangeKey
        var kind: MetricKind
    }
    private struct Cached<Value> {
        var value: Value
        var fetchedAt: Date
    }
    private var rhythmCache: [RangeKey: Cached<RhythmHealth>] = [:]
    private var metricCache: [MetricRangeKey: Cached<[MetricPoint]>] = [:]
    private var rhythmTasks: [RangeKey: Task<RhythmHealth, Never>] = [:]
    private var metricTasks: [MetricRangeKey: Task<[MetricPoint], Never>] = [:]
    private static let rangeCacheTTL: TimeInterval = 5 * 60
    private static let maxRhythmRanges = 16
    private static let maxMetricRanges = 40
    private static let persistenceQueue = DispatchQueue(
        label: "com.boris.banana.health-persistence",
        qos: .utility)

    #if DEBUG
    private let dummyMode: Bool = {
        let a = ProcessInfo.processInfo.arguments
        return AppSupport.isPiSampleWorkspace || a.contains("--dummy-health") || a.contains("--workout") || a.contains("--sleep")
            || a.contains("--trends") || a.contains("--trend")
    }()
    #endif

    var hasData: Bool { !healthHidden && (!allWorkouts.isEmpty || !storedTrends.isEmpty) }

    @Published private(set) var canSaveWorkouts = false

    var setupState: SetupState {
        HealthAccess.state(asked: UserDefaults.standard.bool(forKey: Self.accessRequestedKey),
                           hasData: hasData, canSave: canSaveWorkouts)
    }

    private func authorizationStatus(for type: HKObjectType) async -> HKAuthorizationStatus {
        let started = Date()
        let status = await HealthAuthorization.read { [store] in
            store.authorizationStatus(for: type)
        }
        let elapsed = Date().timeIntervalSince(started)
        if elapsed > 2 { Log.sync.notice("health: authorization check took \(elapsed, privacy: .public) seconds") }
        return status
    }

    private func noteWriteStanding() async {
        let can = isAvailable ? await authorizationStatus(for: .workoutType()) == .sharingAuthorized : false
        if isAvailable && canSaveWorkouts != can { canSaveWorkouts = can }
    }

    init() {
        let dir = AppSupport.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appending(path: "health.json")
        accessObservation = FeatureAccessStore.shared.$fitnessDeadline
            .map { _ in FeatureAccessStore.fitnessAllowed }.removeDuplicates().dropFirst()
            .sink { [weak self] allowed in self?.accessChanged(allowed) }
        #if DEBUG
        if dummyMode { loadSampleData(); return }
        if let preview = EnergyBalance.Preview.requested() {
            let sample = preview.sample()
            storedTrends.bodyMassKg = sample.weightKg
            storedTrends.activeEnergyKcal = sample.activeKcal
            storedTrends.basalEnergyKcal = sample.restingKcal
            return
        }
        #endif
        let url = fileURL
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let data = try? Data(contentsOf: url),
                  let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.allWorkouts.isEmpty && self.storedTrends.isEmpty {
                    self.allWorkouts = payload.workouts
                    self.hiddenWorkoutIDs = payload.hiddenWorkoutIDs ?? []
                    self.pendingRemovals = payload.pendingRemovals ?? []
                    self.storedTrends = payload.trends
                    self.workoutAnchorData = payload.workoutAnchor
                    self.snapshotChangedAt = (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)))?[.modificationDate] as? Date
                    self.refreshVisibleWorkouts()
                }
            }
        }
        LaunchClock.mark("health.init")
    }

    private func accessChanged(_ allowed: Bool) {
        refreshVisibleWorkouts()
        showTrends()
        if allowed {
            if accessRequested { Task { await refreshIfStale() } }
        } else {
            refreshTask?.cancel()
            rhythmTasks.values.forEach { $0.cancel() }
            metricTasks.values.forEach { $0.cancel() }
            rhythmCache.removeAll()
            metricCache.removeAll()
            lastRefreshAt = nil
            errorMessage = nil
            canSaveWorkouts = false
        }
    }

    private var readTypes: Set<HKObjectType> {
        [
            .workoutType(),
            HKSeriesType.workoutRoute(),
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.distanceWalkingRunning),
            HKQuantityType(.distanceCycling),
            HKQuantityType(.distanceSwimming),
            HKQuantityType(.distanceRowing),
            HKQuantityType(.swimmingStrokeCount),
            HKQuantityType(.heartRateVariabilitySDNN),
            HKQuantityType(.restingHeartRate),
            HKQuantityType(.respiratoryRate),
            HKQuantityType(.vo2Max),
            HKQuantityType(.bodyMass),
            HKQuantityType(.bodyFatPercentage),
            HKQuantityType(.leanBodyMass),
            HKQuantityType(.bodyMassIndex),
            HKQuantityType(.height),
            HKQuantityType(.stepCount),
            HKQuantityType(.basalEnergyBurned),
            HKQuantityType(.appleExerciseTime),
            HKQuantityType(.flightsClimbed),
            HKQuantityType(.walkingSpeed),
            HKQuantityType(.walkingHeartRateAverage),
            HKCategoryType(.sleepAnalysis),
            HKCategoryType(.handwashingEvent),
        ]
    }

    private var shareTypes: Set<HKSampleType> {
        [
            .workoutType(),
            HKSeriesType.workoutRoute(),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.distanceWalkingRunning),
            HKQuantityType(.distanceCycling),
            HKQuantityType(.distanceSwimming),
            HKQuantityType(.distanceRowing),
            HKQuantityType(.swimmingStrokeCount),
            HKQuantityType(.heartRate),
        ]
    }

    static let accessRequestedKey = "healthAccessRequested"
    var accessRequested: Bool {
        didAttemptImport || hasData || UserDefaults.standard.bool(forKey: Self.accessRequestedKey)
    }

    func connect() async {
        guard isAvailable else { errorMessage = "Health data isn't available on this device."; return }
        do {
            try await store.requestAuthorization(toShare: shareTypes, read: readTypes)
            UserDefaults.standard.set(true, forKey: Self.accessRequestedKey)
            await noteWriteStanding()
            await refresh()
        } catch {
            errorMessage = "Couldn't access Apple Health: \(error.localizedDescription)"
        }
    }

    @discardableResult
    func requestNewReadAccessIfNeeded() async -> Bool {
        #if DEBUG
        if dummyMode { return false }
        #endif
        guard isAvailable, accessRequested,
              (try? await store.statusForAuthorizationRequest(toShare: shareTypes, read: readTypes)) == .shouldRequest, isAvailable
        else { return false }
        try? await store.requestAuthorization(toShare: shareTypes, read: readTypes)
        return true
    }

    private func ensureWriteAccess() async -> Bool {
        switch await authorizationStatus(for: .workoutType()) {
        case .sharingAuthorized:
            return true
        case .notDetermined:
            guard isAvailable, AppVariant.current.mayWriteHealth else { return false }
            try? await store.requestAuthorization(toShare: shareTypes, read: readTypes)
            return await authorizationStatus(for: .workoutType()) == .sharingAuthorized
        default:
            return false
        }
    }

    private var writesInFlight: Set<UUID> = []

    @discardableResult
    func writeWorkout(_ session: FitnessSession, refreshAfter: Bool = true, syncVersion: Int = 1) async -> Bool {
        guard isAvailable, let end = session.end, end > session.start else { return false }
        guard AppVariant.current.mayWriteHealth else { return false }
        while writesInFlight.contains(session.id) {
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard isAvailable, AppVariant.current.mayWriteHealth else { return false }
        writesInFlight.insert(session.id)
        defer { writesInFlight.remove(session.id) }
        if syncVersion <= 1, await hasOwnWorkout(for: session) {
            Log.sync.notice("health: \(session.id.uuidString, privacy: .public) already in Apple Health — not saving it again")
            return true
        }
        guard isAvailable, await ensureWriteAccess(), isAvailable else {
            errorMessage = "Banana can't save to Apple Health yet. Turn on Workouts for Banana in Settings › Health › Data Access, then trim again."
            return false
        }
        let activity = HKWorkoutActivityType(displayName: session.activity)
        let config = HKWorkoutConfiguration()
        config.activityType = activity
        let indoorActivities: Set<HKWorkoutActivityType> = [
            .yoga, .traditionalStrengthTraining, .highIntensityIntervalTraining,
            .coreTraining, .rowing
        ]
        config.locationType = indoorActivities.contains(activity) || session.poolLengthMeters != nil
            ? .indoor : .outdoor
        if activity == .swimming {
            let pool = session.poolLengthMeters
            config.swimmingLocationType = pool == nil ? .openWater : .pool
            if let pool, pool > 0 {
                config.lapLength = HKQuantity(unit: .meter(), doubleValue: pool)
            }
        }
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: nil)
        do {
            try await builder.beginCollection(at: session.start)
            if !session.pauses.isEmpty {
                let events = session.pauses.flatMap { pause -> [HKWorkoutEvent] in
                    let paused = session.start.addingTimeInterval(pause.start)
                    let resumed = min(session.start.addingTimeInterval(pause.end), end)
                    guard resumed > paused else { return [] }
                    return [HKWorkoutEvent(type: .pause, dateInterval: DateInterval(start: paused, duration: 0), metadata: nil),
                            HKWorkoutEvent(type: .resume, dateInterval: DateInterval(start: resumed, duration: 0), metadata: nil)]
                }
                if !events.isEmpty { try await builder.addWorkoutEvents(events) }
            }
            func canShare(_ t: HKSampleType) async -> Bool { await authorizationStatus(for: t) == .sharingAuthorized }
            var samples: [HKSample] = []
            let energyType = HKQuantityType(.activeEnergyBurned)
            if let e = session.totalEnergy, e > 0, await canShare(energyType) {
                samples.append(HKCumulativeQuantitySample(type: energyType,
                    quantity: HKQuantity(unit: .kilocalorie(), doubleValue: e), start: session.start, end: end))
            }
            let distanceType: HKQuantityType? = switch activity {
            case .swimming: HKQuantityType(.distanceSwimming)
            case .cycling: HKQuantityType(.distanceCycling)
            case .rowing: HKQuantityType(.distanceRowing)
            case .running, .walking, .hiking: HKQuantityType(.distanceWalkingRunning)
            default: nil
            }
            if let distanceType, let d = session.totalDistance, d > 0, await canShare(distanceType) {
                samples.append(HKCumulativeQuantitySample(type: distanceType,
                    quantity: HKQuantity(unit: .meter(), doubleValue: d), start: session.start, end: end))
            }
            if activity == .swimming,
               let finalStrokeCount = session.samples.last(where: { $0.kind == .strokeCount })?.v1,
               finalStrokeCount > 0 {
                let strokeType = HKQuantityType(.swimmingStrokeCount)
                if await canShare(strokeType) {
                    samples.append(HKCumulativeQuantitySample(type: strokeType,
                        quantity: HKQuantity(unit: .count(), doubleValue: finalStrokeCount),
                        start: session.start, end: end))
                }
            }
            let hrType = HKQuantityType(.heartRate)
            if await canShare(hrType) {
                let bpm = HKUnit.count().unitDivided(by: .minute())
                for s in session.samples where s.kind == .heartRate {
                    let t = session.start.addingTimeInterval(s.t)
                    samples.append(HKQuantitySample(type: hrType,
                        quantity: HKQuantity(unit: bpm, doubleValue: s.v1), start: t, end: t))
                    if samples.count >= 500 {
                        try await builder.addSamples(samples)
                        samples.removeAll(keepingCapacity: true)
                    }
                }
            }
            if !samples.isEmpty { try await builder.addSamples(samples) }
            try await builder.addMetadata([
                HKMetadataKeySyncIdentifier: session.id.uuidString,
                HKMetadataKeySyncVersion: NSNumber(value: syncVersion),
            ])
            try await builder.endCollection(at: end)
            guard isAvailable, AppVariant.current.mayWriteHealth else {
                builder.discardWorkout()
                return false
            }
            guard let workout = try await builder.finishWorkout() else { return false }

            if isAvailable, await canShare(HKSeriesType.workoutRoute()), isAvailable {
                let routeBuilder = HKWorkoutRouteBuilder(healthStore: store, device: nil)
                var locations: [CLLocation] = []
                var locationCount = 0
                for s in session.samples where s.kind == .location && s.v2 != nil {
                    locations.append(CLLocation(
                        coordinate: CLLocationCoordinate2D(latitude: s.v1, longitude: s.v2!),
                        altitude: 0, horizontalAccuracy: 5, verticalAccuracy: -1,
                        course: -1, speed: s.v3 ?? -1,
                        timestamp: session.start.addingTimeInterval(s.t)))
                    locationCount += 1
                    if locations.count >= 500 {
                        try await routeBuilder.insertRouteData(locations)
                        locations.removeAll(keepingCapacity: true)
                    }
                }
                if !locations.isEmpty { try await routeBuilder.insertRouteData(locations) }
                if locationCount > 1, isAvailable {
                    try await routeBuilder.finishRoute(with: workout, metadata: nil)
                }
            }
            if refreshAfter { await refresh() }
            return true
        } catch {
            errorMessage = "Couldn't save workout to Apple Health: \(error.localizedDescription)"
            return false
        }
    }

    private func hasOwnWorkout(for session: FitnessSession) async -> Bool {
        let window = HKQuery.predicateForSamples(withStart: session.start.addingTimeInterval(-2),
                                                 end: (session.end ?? session.start).addingTimeInterval(2))
        let descriptor = HKSampleQueryDescriptor(predicates: [.workout(window)], sortDescriptors: [], limit: nil)
        guard let found = try? await descriptor.result(for: store) else { return false }
        return found.contains { workout in
            guard workout.sourceRevision.source.bundleIdentifier == Bundle.main.bundleIdentifier else { return false }
            if let id = workout.metadata?[HKMetadataKeySyncIdentifier] as? String {
                return id == session.id.uuidString
            }
            return abs(workout.startDate.timeIntervalSince(session.start)) < 2
        }
    }

    @discardableResult
    func follow(_ session: FitnessSession, previousStart: Date, previousEnd: Date) async -> Bool {
        guard isAvailable else { return false }
        let near = HKQuery.predicateForSamples(withStart: previousStart.addingTimeInterval(-120),
                                               end: previousStart.addingTimeInterval(120))
        let descriptor = HKSampleQueryDescriptor(predicates: [.workout(near)], sortDescriptors: [], limit: nil)
        let unstamped = (try? await descriptor.result(for: store))?
            .filter { $0.sourceRevision.source.bundleIdentifier == Bundle.main.bundleIdentifier
                && $0.metadata?[HKMetadataKeySyncIdentifier] == nil }
            .min { abs($0.startDate.timeIntervalSince(previousStart)) < abs($1.startDate.timeIntervalSince(previousStart)) }
        guard await replaceOwnWorkout(with: session, originalStart: previousStart, originalEnd: previousEnd) else { return false }
        if isAvailable, let unstamped, (try? await store.delete(unstamped)) != nil { await refresh() }
        return true
    }

    static func rewriteVersion(_ now: Date = Date()) -> Int { Int(now.timeIntervalSince1970) }

    @discardableResult
    func replaceOwnWorkout(with session: FitnessSession, originalStart: Date, originalEnd: Date) async -> Bool {
        guard isAvailable else { return false }
        let version = Self.rewriteVersion()
        guard await writeWorkout(session, refreshAfter: false, syncVersion: version) else { return false }
        let window = HKQuery.predicateForSamples(withStart: originalStart.addingTimeInterval(-2),
                                                 end: originalEnd.addingTimeInterval(2))
        let descriptor = HKSampleQueryDescriptor(predicates: [.workout(window)], sortDescriptors: [], limit: nil)
        let found = (try? await descriptor.result(for: store)) ?? []
        for workout in found where workout.sourceRevision.source.bundleIdentifier == Bundle.main.bundleIdentifier
            && abs(workout.startDate.timeIntervalSince(originalStart)) < 2 {
            let sameSession = (workout.metadata?[HKMetadataKeySyncIdentifier] as? String) == session.id.uuidString
            let workoutVersion = (workout.metadata?[HKMetadataKeySyncVersion] as? NSNumber)?.intValue ?? 0
            if sameSession && workoutVersion >= version { continue }
            guard isAvailable else { return false }
            try? await store.delete(workout)
        }
        await refresh()
        return true
    }

    func canDeleteFromHealth(_ workout: HealthWorkout) -> Bool {
        FeatureAccessStore.fitnessAllowed && workout.sourceBundleID == Bundle.main.bundleIdentifier
    }

    func hide(_ id: UUID) {
        guard FeatureAccessStore.fitnessAllowed else { return }
        hideHere(id)
        HealthRemovalInbox.shared.ask(.healthWorkout(id))
    }

    private func hideHere(_ id: UUID) {
        guard hiddenWorkoutIDs.insert(id).inserted else { return }
        refreshVisibleWorkouts()
        persist(urgent: true)
    }

    @discardableResult
    func remove(workoutID: UUID) async -> HealthWorkoutRemoval {
        guard FeatureAccessStore.fitnessAllowed else { return .failed("Workout access is unavailable.") }
        guard let workout = allWorkouts.first(where: { $0.id == workoutID }) else { return .notFound }
        guard DeviceRole.current.isHub else {
            hide(workoutID)
            return .hiddenInBanana
        }
        guard canDeleteFromHealth(workout) else {
            hideHere(workoutID)
            return .hiddenInBanana
        }
        do {
            try await deleteOwnCopy(workoutID)
        } catch {
            return .failed(error.localizedDescription)
        }
        allWorkouts.removeAll { $0.id == workoutID }
        hiddenWorkoutIDs.remove(workoutID)
        refreshVisibleWorkouts()
        persist(urgent: true)
        return .deletedFromHealth
    }

    private func deleteOwnCopy(_ workoutID: UUID) async throws {
        #if DEBUG
        if dummyMode { return }
        #endif
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForObjects(with: [workoutID]))], sortDescriptors: [], limit: 1)
        if let hkWorkout = try await descriptor.result(for: store).first,
           hkWorkout.sourceRevision.source.bundleIdentifier == Bundle.main.bundleIdentifier {
            guard isAvailable else { throw CancellationError() }
            try await store.delete(hkWorkout)
        }
    }

    @discardableResult
    func removeHealthHalf(ofWorkoutStarting start: Date) async -> String? {
        guard FeatureAccessStore.fitnessAllowed else { return "Workout access is unavailable." }
        let paired = workouts.first { abs($0.start.timeIntervalSince(start)) < WorkoutEntry.matchTolerance }
        guard DeviceRole.current.isHub else {
            if let paired { hideHere(paired.id) } else { expectRemoval(near: start) }
            HealthRemovalInbox.shared.ask(.pairedWith(start: start))
            return nil
        }
        guard let paired else {
            expectRemoval(near: start)
            return nil
        }
        return await remove(workoutID: paired.id).failure
    }

    func expectRemoval(near start: Date) {
        guard FeatureAccessStore.fitnessAllowed else { return }
        let now = Date()
        pendingRemovals.removeAll { $0.expiresAt <= now }
        pendingRemovals.append(PendingRemoval(start: start, now: now))
        if pendingRemovals.count > Self.maxPendingRemovals {
            pendingRemovals.removeFirst(pendingRemovals.count - Self.maxPendingRemovals)
        }
        persist()
    }

    private func refreshVisibleWorkouts() {
        let visible = healthHidden ? [] : allWorkouts.filter { !hiddenWorkoutIDs.contains($0.id) }.sorted { $0.start > $1.start }
        if workouts != visible { workouts = visible }
    }

    func refresh() async {
        #if DEBUG
        if dummyMode { return }
        #endif
        guard isAvailable else { return }
        if let refreshTask {
            await refreshTask.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.refreshTask = nil }
            await self.performRefresh()
        }
        refreshTask = task
        await task.value
    }

    private func performRefresh() async {
        isImporting = true
        defer { isImporting = false }
        await noteWriteStanding()
        guard isAvailable, !Task.isCancelled else { return }
        await importWorkouts()
        guard isAvailable, !Task.isCancelled else { return }
        await importTrends()
        guard isAvailable, !Task.isCancelled else { return }
        didAttemptImport = true
        lastRefreshAt = Date()
        let connected = accessRequested
        HubStatusStore.shared.update {
            $0.healthConnected = connected
            $0.healthReadAt = Date()
        }
        rhythmCache.removeAll(keepingCapacity: true)
        metricCache.removeAll(keepingCapacity: true)
        persist()
    }

    func refreshIfStale(maxAge: TimeInterval = 300) async {
        if let last = lastRefreshAt, Date().timeIntervalSince(last) < maxAge { return }
        await refresh()
    }

    private static let workoutImportVersion = 2
    private static let workoutImportVersionKey = "healthWorkoutImportVersion"

    private func importWorkouts() async {
        let fullReimport = UserDefaults.standard.integer(forKey: Self.workoutImportVersionKey) < Self.workoutImportVersion
        let descriptor = HKAnchoredObjectQueryDescriptor(
            predicates: [.workout()],
            anchor: fullReimport ? nil : loadWorkoutAnchor(),
            limit: nil)
        guard let result = try? await descriptor.result(for: store) else { return }

        let energyType = HKQuantityType(.activeEnergyBurned)
        let walkRun = HKQuantityType(.distanceWalkingRunning)
        let cycling = HKQuantityType(.distanceCycling)
        let swimming = HKQuantityType(.distanceSwimming)
        let rowing = HKQuantityType(.distanceRowing)
        let hrType = HKQuantityType(.heartRate)
        let bpm = HKUnit.count().unitDivided(by: .minute())

        func summary(_ workout: HKWorkout) -> HealthWorkout {
            let energy = workout.statistics(for: energyType)?.sumQuantity()?.doubleValue(for: .kilocalorie())
            let distance = [walkRun, cycling, swimming, rowing]
                .lazy
                .compactMap { workout.statistics(for: $0)?.sumQuantity() }
                .first?
                .doubleValue(for: .meter())
            let hr = workout.statistics(for: hrType)
            return HealthWorkout(
                id: workout.uuid,
                activity: workout.workoutActivityType.displayName,
                start: workout.startDate,
                end: workout.endDate,
                duration: workout.duration,
                energyKcal: energy,
                distanceMeters: distance,
                avgHeartRate: hr?.averageQuantity()?.doubleValue(for: bpm),
                maxHeartRate: hr?.maximumQuantity()?.doubleValue(for: bpm),
                source: workout.sourceRevision.source.name,
                sourceBundleID: workout.sourceRevision.source.bundleIdentifier,
                productType: workout.sourceRevision.productType,
                lapLengthMeters: (workout.metadata?[HKMetadataKeyLapLength] as? HKQuantity)?
                    .doubleValue(for: .meter()),
                syncIdentifier: workout.metadata?[HKMetadataKeySyncIdentifier] as? String)
        }
        var removedIDs = Set<UUID>()
        for deleted in result.deletedObjects { removedIDs.insert(deleted.uuid) }
        var decided: [UUID: HealthWorkout] = [:]

        let now = Date()
        pendingRemovals.removeAll { $0.expiresAt <= now }
        for hkWorkout in result.addedSamples {
            guard isAvailable, !Task.isCancelled else { return }
            let hw = summary(hkWorkout)
            if let i = pendingRemovals.firstIndex(where: { $0.matches(hw.start, hw.end, now: now) }) {
                pendingRemovals.remove(at: i)
                if canDeleteFromHealth(hw) {
                    try? await store.delete(hkWorkout)
                    removedIDs.insert(hw.id)
                } else {
                    hiddenWorkoutIDs.insert(hw.id)
                    decided[hw.id] = hw
                }
            } else {
                decided[hw.id] = hw
            }
        }
        var merged = fullReimport ? [:] : Dictionary(uniqueKeysWithValues: allWorkouts.map { ($0.id, $0) })
        for id in removedIDs { merged[id] = nil }
        for (id, hw) in decided { merged[id] = hw }
        let updated = merged.values.sorted { $0.start > $1.start }
        if allWorkouts != updated { allWorkouts = updated }
        refreshVisibleWorkouts()
        saveWorkoutAnchor(result.newAnchor)
        if fullReimport { UserDefaults.standard.set(Self.workoutImportVersion, forKey: Self.workoutImportVersionKey) }
        let sources = Set(allWorkouts.map(\.source)).sorted().joined(separator: ",")
        let earliest = allWorkouts.map(\.start).min().map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "none"
        Log.sync.notice("health: imported \(self.allWorkouts.count) workouts · sources=[\(sources, privacy: .public)] · earliest=\(earliest, privacy: .public)")
    }

    private func importTrends() async {
        let cal = Calendar.current
        let anchor = cal.startOfDay(for: Date())
        guard let recentStart = cal.date(byAdding: .day, value: -30, to: anchor),
              let historyStart = cal.date(byAdding: .day, value: -730, to: anchor) else { return }
        let interval = DateComponents(day: 1)
        let bpm = HKUnit.count().unitDivided(by: .minute())

        async let restingHR = dailyAverages(.restingHeartRate, unit: bpm, start: historyStart, anchor: anchor, interval: interval)
        async let hrv = dailyAverages(.heartRateVariabilitySDNN, unit: .secondUnit(with: .milli), start: historyStart, anchor: anchor, interval: interval)
        async let respiratory = dailyAverages(.respiratoryRate, unit: bpm, start: historyStart, anchor: anchor, interval: interval)
        async let vo2Max = dailyAverages(.vo2Max, unit: HKUnit(from: "ml/kg*min"), start: historyStart, anchor: anchor, interval: interval)
        async let sleepHours = dailySleep(start: historyStart)
        async let nights = recentNights(start: cal.date(byAdding: .day, value: -15, to: anchor) ?? recentStart)
        async let bodyMass = dailyAverages(.bodyMass, unit: .gramUnit(with: .kilo), start: historyStart, anchor: anchor, interval: interval)
        async let bodyFat = dailyAverages(.bodyFatPercentage, unit: .percent(), start: historyStart, anchor: anchor, interval: interval)
        async let leanBodyMass = dailyAverages(.leanBodyMass, unit: .gramUnit(with: .kilo), start: historyStart, anchor: anchor, interval: interval)
        async let bodyMassIndex = dailyAverages(.bodyMassIndex, unit: .count(), start: historyStart, anchor: anchor, interval: interval)
        async let height = dailyAverages(.height, unit: .meter(), start: historyStart, anchor: anchor, interval: interval)
        async let steps = dailySums(.stepCount, unit: .count(), start: historyStart, anchor: anchor, interval: interval)
        async let activeEnergy = dailySums(.activeEnergyBurned, unit: .kilocalorie(), start: historyStart, anchor: anchor, interval: interval)
        async let basalEnergy = dailySums(.basalEnergyBurned, unit: .kilocalorie(), start: historyStart, anchor: anchor, interval: interval)
        async let exercise = dailySums(.appleExerciseTime, unit: .minute(), start: historyStart, anchor: anchor, interval: interval)
        async let flights = dailySums(.flightsClimbed, unit: .count(), start: historyStart, anchor: anchor, interval: interval)
        async let walkingSpeed = dailyAverages(.walkingSpeed, unit: .meter().unitDivided(by: .second()), start: historyStart, anchor: anchor, interval: interval)
        async let walkingHeartRate = dailyAverages(.walkingHeartRateAverage, unit: bpm, start: historyStart, anchor: anchor, interval: interval)
        var t = HealthTrends()
        t.restingHR = await restingHR
        t.hrv = await hrv
        t.respiratory = await respiratory
        t.vo2Max = await vo2Max
        t.sleepHours = await sleepHours
        t.bodyMassKg = await bodyMass
        t.bodyFatPercentage = await bodyFat
        t.leanBodyMassKg = await leanBodyMass
        t.bodyMassIndex = await bodyMassIndex
        t.heightMeters = await height
        t.steps = await steps
        t.activeEnergyKcal = await activeEnergy
        t.basalEnergyKcal = await basalEnergy
        t.exerciseMinutes = await exercise
        t.flightsClimbed = await flights
        t.walkingSpeedMetersPerSecond = await walkingSpeed
        t.walkingHeartRate = await walkingHeartRate
        t.nights = await nights
        if !t.isEmpty { storedTrends.mergeNonEmpty(t) }
    }

    private func dailyAverages(_ identifier: HKQuantityTypeIdentifier, unit: HKUnit,
                               start: Date, anchor: Date, interval: DateComponents) async -> [MetricPoint] {
        await dailyValues(identifier, unit: unit, start: start, anchor: anchor, interval: interval,
                          options: .discreteAverage) { $0.averageQuantity() }
    }

    private func dailySums(_ identifier: HKQuantityTypeIdentifier, unit: HKUnit,
                           start: Date, anchor: Date, interval: DateComponents) async -> [MetricPoint] {
        await dailyValues(identifier, unit: unit, start: start, anchor: anchor, interval: interval,
                          options: .cumulativeSum) { $0.sumQuantity() }
    }

    private func dailyValues(_ identifier: HKQuantityTypeIdentifier, unit: HKUnit,
                             start: Date, anchor: Date, interval: DateComponents,
                             options: HKStatisticsOptions,
                             quantity: @escaping (HKStatistics) -> HKQuantity?) async -> [MetricPoint] {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: Date())
        let descriptor = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(identifier), predicate: predicate),
            options: options,
            anchorDate: anchor,
            intervalComponents: interval)
        guard let collection = try? await descriptor.result(for: store) else { return [] }
        var points: [MetricPoint] = []
        collection.enumerateStatistics(from: start, to: Date()) { stats, _ in
            if let q = quantity(stats) {
                points.append(MetricPoint(date: stats.startDate, value: q.doubleValue(for: unit)))
            }
        }
        return points
    }

    private func recentNights(start: Date) async -> [NightSummary] {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: Date())
        let sleepQuery = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: predicate)],
            sortDescriptors: [], limit: nil)
        let stepQuery = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.stepCount), predicate: predicate)],
            sortDescriptors: [], limit: nil)
        let handwashQuery = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.handwashingEvent), predicate: predicate)],
            sortDescriptors: [], limit: nil)
        guard let sleep = try? await sleepQuery.result(for: store) else { return [] }
        let asleep: Set<Int> = [
            HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
            HKCategoryValueSleepAnalysis.asleepREM.rawValue,
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
        ]
        let segments = sleep.compactMap { sample -> SleepNights.Segment? in
            if asleep.contains(sample.value) {
                return .init(start: sample.startDate, end: sample.endDate, stage: .asleep)
            }
            if sample.value == HKCategoryValueSleepAnalysis.awake.rawValue {
                return .init(start: sample.startDate, end: sample.endDate, stage: .awake)
            }
            return nil
        }
        let stepSamples = (try? await stepQuery.result(for: store)) ?? []
        let fromWatch = stepSamples.filter { $0.sourceRevision.productType?.hasPrefix("Watch") == true }
        let chunks = (fromWatch.isEmpty ? stepSamples : fromWatch).map {
            SleepNights.StepSample(start: $0.startDate, end: $0.endDate, count: $0.quantity.doubleValue(for: .count()))
        }
        let steps = SleepNights.preferringMinutes(chunks, windows: NightMotionStore.shared.windows)
        let handwashes = ((try? await handwashQuery.result(for: store)) ?? []).map(\.startDate)
        return SleepNights.nights(segments: segments, steps: steps, handwashes: handwashes)
    }

    private func dailySleep(start: Date) async -> [MetricPoint] {
        let cal = Calendar.current
        let predicate = HKQuery.predicateForSamples(withStart: start, end: Date())
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: predicate)],
            sortDescriptors: [],
            limit: nil)
        guard let samples = try? await descriptor.result(for: store) else { return [] }
        let asleep: Set<Int> = [
            HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
            HKCategoryValueSleepAnalysis.asleepREM.rawValue,
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
        ]
        let intervals = samples
            .filter { asleep.contains($0.value) && $0.endDate > $0.startDate }
            .map { (start: $0.startDate, end: $0.endDate) }
            .sorted { $0.start < $1.start }
        var merged: [(start: Date, end: Date)] = []
        for iv in intervals {
            if var last = merged.last, iv.start <= last.end {
                last.end = max(last.end, iv.end)
                merged[merged.count - 1] = last
            } else {
                merged.append(iv)
            }
        }
        var byDay: [Date: Double] = [:]
        for iv in merged {
            let day = cal.startOfDay(for: iv.end)
            byDay[day, default: 0] += iv.end.timeIntervalSince(iv.start) / 3600
        }
        return byDay.sorted { $0.key < $1.key }.map { MetricPoint(date: $0.key, value: $0.value) }
    }

    func rhythmHealth(from start: Date, to end: Date, bucket: Calendar.Component) async -> RhythmHealth {
        #if DEBUG
        if dummyMode {
            return RhythmHealth(
                sleep: Self.bucketed(trends.sleepHours, from: start, to: end, bucket: bucket),
                hrv: Self.bucketed(trends.hrv, from: start, to: end, bucket: bucket),
                restingHR: Self.bucketed(trends.restingHR, from: start, to: end, bucket: bucket))
        }
        #endif
        guard isAvailable else { return RhythmHealth() }
        let key = Self.rangeKey(from: start, to: end, bucket: bucket)
        if let cached = rhythmCache[key],
           Date().timeIntervalSince(cached.fetchedAt) < Self.rangeCacheTTL {
            return cached.value
        }
        if let task = rhythmTasks[key] { return await task.value }
        let task = Task { @MainActor [weak self] () -> RhythmHealth in
            guard let self else { return RhythmHealth() }
            defer { self.rhythmTasks[key] = nil }
            let value = await self.fetchRhythmHealth(from: start, to: end, bucket: bucket)
            guard self.isAvailable, !Task.isCancelled else { return RhythmHealth() }
            self.rhythmCache[key] = Cached(value: value, fetchedAt: Date())
            self.pruneRangeCaches()
            return value
        }
        rhythmTasks[key] = task
        return await task.value
    }

    private func fetchRhythmHealth(
        from start: Date,
        to end: Date,
        bucket: Calendar.Component
    ) async -> RhythmHealth {
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let interval = Self.dateComponents(for: bucket)
        async let hrv = rangedAverages(.heartRateVariabilitySDNN, unit: .secondUnit(with: .milli),
                                       start: start, end: end, interval: interval)
        async let rhr = rangedAverages(.restingHeartRate, unit: bpm, start: start, end: end, interval: interval)
        async let sleep = rangedSleep(start: start, end: end, bucket: bucket)
        return RhythmHealth(sleep: await sleep, hrv: await hrv, restingHR: await rhr)
    }

    func metricSeries(_ kind: MetricKind, from start: Date, to end: Date,
                      bucket: Calendar.Component) async -> [MetricPoint] {
        #if DEBUG
        if dummyMode { return Self.bucketed(kind.series(trends), from: start, to: end, bucket: bucket) }
        #endif
        guard isAvailable else { return [] }
        let key = MetricRangeKey(
            range: Self.rangeKey(from: start, to: end, bucket: bucket),
            kind: kind)
        if let cached = metricCache[key],
           Date().timeIntervalSince(cached.fetchedAt) < Self.rangeCacheTTL {
            return cached.value
        }
        if let task = metricTasks[key] { return await task.value }
        let task: Task<[MetricPoint], Never> = Task { @MainActor [weak self] in
            guard let self else { return [MetricPoint]() }
            defer { self.metricTasks[key] = nil }
            let value = await self.fetchMetricSeries(
                kind, from: start, to: end, bucket: bucket)
            guard self.isAvailable, !Task.isCancelled else { return [] }
            self.metricCache[key] = Cached(value: value, fetchedAt: Date())
            self.pruneRangeCaches()
            return value
        }
        metricTasks[key] = task
        return await task.value
    }

    private func fetchMetricSeries(
        _ kind: MetricKind,
        from start: Date,
        to end: Date,
        bucket: Calendar.Component
    ) async -> [MetricPoint] {
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let interval = Self.dateComponents(for: bucket)
        switch kind {
        case .restingHR:   return await rangedAverages(.restingHeartRate, unit: bpm, start: start, end: end, interval: interval)
        case .hrv:         return await rangedAverages(.heartRateVariabilitySDNN, unit: .secondUnit(with: .milli), start: start, end: end, interval: interval)
        case .respiratory: return await rangedAverages(.respiratoryRate, unit: bpm, start: start, end: end, interval: interval)
        case .vo2Max:      return await rangedAverages(.vo2Max, unit: HKUnit(from: "ml/kg*min"), start: start, end: end, interval: interval)
        case .sleep:       return await rangedSleep(start: start, end: end, bucket: bucket)
        case .bodyMass:    return await rangedAverages(.bodyMass, unit: .gramUnit(with: .kilo), start: start, end: end, interval: interval)
        case .bodyFat:     return await rangedAverages(.bodyFatPercentage, unit: .percent(), start: start, end: end, interval: interval)
        case .leanBodyMass:return await rangedAverages(.leanBodyMass, unit: .gramUnit(with: .kilo), start: start, end: end, interval: interval)
        case .bodyMassIndex:return await rangedAverages(.bodyMassIndex, unit: .count(), start: start, end: end, interval: interval)
        case .height:      return await rangedAverages(.height, unit: .meter(), start: start, end: end, interval: interval)
        case .steps:       return await rangedSums(.stepCount, unit: .count(), start: start, end: end, interval: interval)
        case .activeEnergy:return await rangedSums(.activeEnergyBurned, unit: .kilocalorie(), start: start, end: end, interval: interval)
        case .basalEnergy: return await rangedSums(.basalEnergyBurned, unit: .kilocalorie(), start: start, end: end, interval: interval)
        case .exercise:    return await rangedSums(.appleExerciseTime, unit: .minute(), start: start, end: end, interval: interval)
        case .flightsClimbed:return await rangedSums(.flightsClimbed, unit: .count(), start: start, end: end, interval: interval)
        case .walkingSpeed:return await rangedAverages(.walkingSpeed, unit: .meter().unitDivided(by: .second()), start: start, end: end, interval: interval)
        case .walkingHeartRate:return await rangedAverages(.walkingHeartRateAverage, unit: bpm, start: start, end: end, interval: interval)
        }
    }

    private nonisolated static func rangeKey(
        from start: Date,
        to end: Date,
        bucket: Calendar.Component
    ) -> RangeKey {
        let bucketID: Int
        switch bucket {
        case .day: bucketID = 1
        case .weekOfYear: bucketID = 2
        case .month: bucketID = 3
        default: bucketID = 0
        }
        return RangeKey(
            start: start.timeIntervalSinceReferenceDate,
            end: end.timeIntervalSinceReferenceDate,
            bucket: bucketID)
    }

    private func pruneRangeCaches() {
        let cutoff = Date().addingTimeInterval(-Self.rangeCacheTTL)
        rhythmCache = rhythmCache.filter { $0.value.fetchedAt >= cutoff }
        metricCache = metricCache.filter { $0.value.fetchedAt >= cutoff }
        if rhythmCache.count > Self.maxRhythmRanges {
            for key in rhythmCache.sorted(by: { $0.value.fetchedAt < $1.value.fetchedAt })
                .prefix(rhythmCache.count - Self.maxRhythmRanges).map(\.key) {
                rhythmCache[key] = nil
            }
        }
        if metricCache.count > Self.maxMetricRanges {
            for key in metricCache.sorted(by: { $0.value.fetchedAt < $1.value.fetchedAt })
                .prefix(metricCache.count - Self.maxMetricRanges).map(\.key) {
                metricCache[key] = nil
            }
        }
    }

    private func rangedAverages(_ identifier: HKQuantityTypeIdentifier, unit: HKUnit,
                                start: Date, end: Date, interval: DateComponents) async -> [MetricPoint] {
        await rangedValues(identifier, unit: unit, start: start, end: end, interval: interval,
                           options: .discreteAverage) { $0.averageQuantity() }
    }

    private func rangedSums(_ identifier: HKQuantityTypeIdentifier, unit: HKUnit,
                            start: Date, end: Date, interval: DateComponents) async -> [MetricPoint] {
        await rangedValues(identifier, unit: unit, start: start, end: end, interval: interval,
                           options: .cumulativeSum) { $0.sumQuantity() }
    }

    private func rangedValues(_ identifier: HKQuantityTypeIdentifier, unit: HKUnit,
                              start: Date, end: Date, interval: DateComponents,
                              options: HKStatisticsOptions,
                              quantity: @escaping (HKStatistics) -> HKQuantity?) async -> [MetricPoint] {
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        let descriptor = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(identifier), predicate: predicate),
            options: options, anchorDate: start, intervalComponents: interval)
        guard let collection = try? await descriptor.result(for: store) else { return [] }
        var points: [MetricPoint] = []
        collection.enumerateStatistics(from: start, to: end) { stats, _ in
            if let q = quantity(stats) {
                points.append(MetricPoint(date: stats.startDate, value: q.doubleValue(for: unit)))
            }
        }
        return points
    }

    private func rangedSleep(start: Date, end: Date, bucket: Calendar.Component) async -> [MetricPoint] {
        let cal = Calendar.app
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: predicate)],
            sortDescriptors: [], limit: nil)
        guard let samples = try? await descriptor.result(for: store) else { return [] }
        let asleep: Set<Int> = [
            HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
            HKCategoryValueSleepAnalysis.asleepREM.rawValue,
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
        ]
        let intervals = samples
            .filter { asleep.contains($0.value) && $0.endDate > $0.startDate }
            .map { (start: $0.startDate, end: $0.endDate) }
            .sorted { $0.start < $1.start }
        var merged: [(start: Date, end: Date)] = []
        for iv in intervals {
            if var last = merged.last, iv.start <= last.end {
                last.end = max(last.end, iv.end); merged[merged.count - 1] = last
            } else { merged.append(iv) }
        }
        var perNight: [Date: Double] = [:]
        for iv in merged {
            let day = cal.startOfDay(for: iv.end)
            perNight[day, default: 0] += iv.end.timeIntervalSince(iv.start) / 3600
        }
        if bucket == .day {
            return perNight.sorted { $0.key < $1.key }.map { MetricPoint(date: $0.key, value: $0.value) }
        }
        var byBucket: [Date: (sum: Double, count: Int)] = [:]
        for (day, hours) in perNight {
            let key = cal.dateInterval(of: bucket, for: day)?.start ?? day
            let cur = byBucket[key] ?? (0, 0)
            byBucket[key] = (cur.sum + hours, cur.count + 1)
        }
        return byBucket.sorted { $0.key < $1.key }
            .map { MetricPoint(date: $0.key, value: $0.value.sum / Double(max(1, $0.value.count))) }
    }

    private static func dateComponents(for bucket: Calendar.Component) -> DateComponents {
        switch bucket {
        case .day:        return DateComponents(day: 1)
        case .weekOfYear: return DateComponents(weekOfYear: 1)
        case .month:      return DateComponents(month: 1)
        default:          return DateComponents(day: 1)
        }
    }

    private static func bucketed(_ points: [MetricPoint], from start: Date, to end: Date,
                                 bucket: Calendar.Component, calendar cal: Calendar = .app) -> [MetricPoint] {
        let inRange = points.filter { $0.date >= start && $0.date < end }
        if bucket == .day { return inRange.sorted { $0.date < $1.date } }
        var byBucket: [Date: (sum: Double, count: Int)] = [:]
        for p in inRange {
            let key = cal.dateInterval(of: bucket, for: p.date)?.start ?? p.date
            let cur = byBucket[key] ?? (0, 0)
            byBucket[key] = (cur.sum + p.value, cur.count + 1)
        }
        return byBucket.sorted { $0.key < $1.key }
            .map { MetricPoint(date: $0.key, value: $0.value.sum / Double(max(1, $0.value.count))) }
    }

    private struct Payload: Codable, Sendable {
        var workouts: [HealthWorkout] = []
        var trends = HealthTrends()
        var workoutAnchor: Data?
        var hiddenWorkoutIDs: Set<UUID>?
        var pendingRemovals: [PendingRemoval]?
    }

    private func persist(publish: Bool = true, urgent: Bool = false) {
        let payload = Payload(workouts: allWorkouts, trends: storedTrends, workoutAnchor: workoutAnchorData,
                              hiddenWorkoutIDs: hiddenWorkoutIDs, pendingRemovals: pendingRemovals)
        let url = fileURL
        snapshotChangedAt = Date()
        if publish { onSnapshotChange?(urgent) }
        Self.persistenceQueue.async {
            guard let data = try? JSONEncoder().encode(payload) else { return }
            try? HealthFileProtection.write(data, to: url)
        }
    }

    func clearForAccountChange() {
        guard !DeviceRole.current.isHub else { return }
        cloudSnapshotGeneration += 1
        allWorkouts = []
        storedTrends = HealthTrends()
        hiddenWorkoutIDs = []
        pendingRemovals = []
        rhythmCache.removeAll()
        metricCache.removeAll()
        refreshVisibleWorkouts()
        persist(publish: false)
    }

    func spaceSnapshotMaker() -> @Sendable () -> Data? {
        let payload = Payload(workouts: allWorkouts, trends: storedTrends, workoutAnchor: nil, hiddenWorkoutIDs: hiddenWorkoutIDs)
        return {
            guard FeatureAccessStore.fitnessAllowed else { return nil }
            return (try? JSONEncoder().encode(payload)).flatMap(HealthSnapshotCoding.pack)
        }
    }

    var onSnapshotChange: ((_ urgent: Bool) -> Void)?
    private(set) var snapshotChangedAt: Date?

    private var cloudSnapshotGeneration = 0

    func adoptCloudSnapshot(_ load: @escaping @Sendable () throws -> Data) async throws {
        cloudSnapshotGeneration += 1
        let generation = cloudSnapshotGeneration
        let payload = try await Task.detached(priority: .utility) {
            guard let json = try HealthSnapshotCoding.unpack(load()) else { throw CocoaError(.fileReadCorruptFile) }
            var payload = try JSONDecoder().decode(Payload.self, from: json)
            payload.workouts.sort { $0.start > $1.start }
            return payload
        }.value
        try Task.checkCancellation()
        guard FeatureAccessStore.fitnessAllowed, generation == cloudSnapshotGeneration else { throw CancellationError() }
        allWorkouts = payload.workouts
        hiddenWorkoutIDs.formUnion(payload.hiddenWorkoutIDs ?? [])
        let now = Date()
        pendingRemovals.removeAll { $0.expiresAt <= now }
        hiddenWorkoutIDs.formUnion(HealthRemovalRequests.removedHere(in: payload.workouts,
                                                                    tombstones: pendingRemovals, now: now))
        storedTrends = payload.trends
        rhythmCache.removeAll(keepingCapacity: true)
        metricCache.removeAll(keepingCapacity: true)
        let visible: [HealthWorkout]
        if healthHidden { visible = [] }
        else if hiddenWorkoutIDs.isEmpty { visible = allWorkouts }
        else { visible = allWorkouts.filter { !hiddenWorkoutIDs.contains($0.id) } }
        if workouts != visible { workouts = visible }
        persist(publish: false)
    }

    private func loadWorkoutAnchor() -> HKQueryAnchor? {
        guard let data = workoutAnchorData else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data)
    }

    private func saveWorkoutAnchor(_ anchor: HKQueryAnchor) {
        guard let data = try? NSKeyedArchiver.archivedData(
            withRootObject: anchor, requiringSecureCoding: true) else { return }
        workoutAnchorData = data
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return }
        allWorkouts = payload.workouts
        hiddenWorkoutIDs = payload.hiddenWorkoutIDs ?? []
        pendingRemovals = payload.pendingRemovals ?? []
        storedTrends = payload.trends
        workoutAnchorData = payload.workoutAnchor
        refreshVisibleWorkouts()
    }

    #if DEBUG
    static func sampleNights(now: Date, calendar: Calendar) -> [NightSummary] {
        (0..<14).flatMap { daysAgo -> [NightSummary] in
            guard let morning = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now)),
                  let bed = calendar.date(byAdding: .minute, value: -(60 + daysAgo % 3 * 20), to: morning) else { return [] }
            func at(_ minutes: Int) -> Date { bed.addingTimeInterval(Double(minutes * 60)) }
            var segments: [SleepNights.Segment] = []
            var steps: [SleepNights.StepSample] = []
            var cursor = 0
            let wakes: [(Int, Int, Double)] = daysAgo % 4 == 3 ? [] :
                daysAgo % 2 == 0 ? [(60, 3, 0), (110, 4, 38), (90, 5, 0), (60, 26, 180), (40, 12, 0)]
                    : [(120, 3, 0), (90, 5, 44)]
            for (asleepFor, awakeFor, stepCount) in wakes {
                segments.append(.init(start: at(cursor), end: at(cursor + asleepFor), stage: .asleep))
                cursor += asleepFor
                segments.append(.init(start: at(cursor), end: at(cursor + awakeFor), stage: .awake))
                steps.append(.init(start: at(cursor), end: at(cursor + awakeFor), count: stepCount))
                cursor += awakeFor
            }
            segments.append(.init(start: at(cursor), end: at(460 - daysAgo % 5 * 15), stage: .asleep))
            return SleepNights.nights(segments: segments, steps: steps, calendar: calendar)
        }
    }

    private func loadSampleData() {
        let now = Date()
        let cal = Calendar.current
        func ago(_ h: Int) -> Date { cal.date(byAdding: .hour, value: -h, to: now) ?? now }

        if SmartScheduleStore.isStoreCapture {
            workouts = [
                HealthWorkout(activity: "Cycling", start: ago(3), end: now, duration: 10_800,
                              energyKcal: 1_980, distanceMeters: 82_241, avgHeartRate: 138, maxHeartRate: 171, source: "Banana"),
                HealthWorkout(activity: "Yoga", start: ago(26), end: ago(25), duration: 1800,
                              energyKcal: 96, distanceMeters: nil, avgHeartRate: 92, maxHeartRate: 118, source: "Banana"),
                HealthWorkout(activity: "Running", start: ago(50), end: ago(49), duration: 2710,
                              energyKcal: 498, distanceMeters: 8050, avgHeartRate: 152, maxHeartRate: 176, source: "Banana"),
                HealthWorkout(activity: "Strength", start: ago(74), end: ago(73), duration: 2700,
                              energyKcal: 310, distanceMeters: nil, avgHeartRate: 121, maxHeartRate: 158, source: "Banana"),
                HealthWorkout(activity: "Walking", start: ago(98), end: ago(97), duration: 2740,
                              energyKcal: 190, distanceMeters: 3120, avgHeartRate: 104, maxHeartRate: 126, source: "Apple Watch"),
                HealthWorkout(activity: "Running", start: ago(171), end: ago(170), duration: 2580,
                              energyKcal: 470, distanceMeters: 7600, avgHeartRate: 154, maxHeartRate: 178, source: "Banana"),
                HealthWorkout(activity: "Strength", start: ago(195), end: ago(194), duration: 2400,
                              energyKcal: 280, distanceMeters: nil, avgHeartRate: 119, maxHeartRate: 152, source: "Banana"),
                HealthWorkout(activity: "Cycling", start: ago(219), end: ago(218), duration: 4200,
                              energyKcal: 590, distanceMeters: 29800, avgHeartRate: 136, maxHeartRate: 168, source: "Banana"),
                HealthWorkout(activity: "Yoga", start: ago(243), end: ago(242), duration: 1800,
                              energyKcal: 92, distanceMeters: nil, avgHeartRate: 90, maxHeartRate: 114, source: "Banana"),
            ]
        } else {
        workouts = [
            HealthWorkout(activity: "Cycling", start: ago(3), end: ago(1), duration: 7200,
                          energyKcal: 980, distanceMeters: 42195, avgHeartRate: 141, maxHeartRate: 176, source: "Whoop"),
            HealthWorkout(activity: "Yoga", start: ago(26), end: ago(25), duration: 1800,
                          energyKcal: 96, distanceMeters: nil, avgHeartRate: nil, maxHeartRate: nil, source: "A Very Long Third-Party App Name"),
            HealthWorkout(activity: "High Intensity Interval Training", start: ago(50), end: ago(49), duration: 1500,
                          energyKcal: 305, distanceMeters: nil, avgHeartRate: 158, maxHeartRate: 189, source: "A Very Long Third-Party App Name"),
            HealthWorkout(activity: "Running", start: ago(74), end: ago(73), duration: 3011,
                          energyKcal: 612, distanceMeters: 8450, avgHeartRate: 154, maxHeartRate: 182, source: "WorkoutDoors"),
            HealthWorkout(activity: "Walking", start: ago(98), end: ago(97), duration: 2740,
                          energyKcal: nil, distanceMeters: 3120, avgHeartRate: nil, maxHeartRate: nil, source: "iPhone"),
            HealthWorkout(activity: "Strength", start: ago(120), end: ago(119), duration: 3600,
                          energyKcal: 420, distanceMeters: nil, avgHeartRate: 128, maxHeartRate: 165, source: "Apple Watch"),
        ]
        }
        allWorkouts = workouts

        let days = 730
        func series(every: Int = 1, _ value: (Double) -> Double) -> [MetricPoint] {
            stride(from: 0, to: days, by: every).map { i in
                let date = cal.date(byAdding: .day, value: i - (days - 1), to: cal.startOfDay(for: now)) ?? now
                return MetricPoint(date: date, value: value(Double(i)))
            }
        }
        func noise(_ d: Double) -> Double { sin(d * 12.9898) * 0.5 + sin(d * 4.1414) * 0.5 }
        func weekend(_ d: Double) -> Double {
            let weekday = cal.component(.weekday, from: cal.date(byAdding: .day, value: Int(d) - (days - 1), to: now) ?? now)
            return weekday == 1 || weekday == 7 ? 1 : 0
        }
        var t = HealthTrends()
        t.restingHR = series { 60 - $0 * 0.006 + 2 * sin($0 / 9) + noise($0) }
        t.hrv = series { 44 + $0 * 0.012 + 6 * sin($0 / 5) + 2 * noise($0) }
        t.respiratory = series { 15 + 0.2 * sin($0 / 7) }
        t.vo2Max = series(every: 5) { 44 - $0 * 0.004 + sin($0 / 20) }
        t.sleepHours = series { 7.1 + 0.6 * sin($0 / 3.1) + 0.3 * noise($0) }
        t.bodyMassKg = series(every: 4) { 79 - $0 * 0.003 + 0.4 * sin($0 / 11) }
        t.bodyFatPercentage = series(every: 7) { 0.19 - $0 * 0.00002 }
        t.leanBodyMassKg = series(every: 7) { 63.5 + $0 * 0.001 }
        t.bodyMassIndex = series(every: 4) { 24.4 - $0 * 0.001 }
        let season = { (d: Double) in 1 + 0.18 * sin((d - 520) / 60) }
        let lift = { (d: Double) in SmartScheduleStore.isStoreCapture && d >= Double(days - 8) ? 1.14 : 1.0 }
        t.steps = series { d in (17_000 * season(d) * (1 + 0.25 * weekend(d)) + 2_500 * noise(d)) * lift(d) }
        t.activeEnergyKcal = series { d in (820 * season(d) + 120 * noise(d)) * lift(d) }
        t.basalEnergyKcal = series { 1_760 + 25 * noise($0) }
        t.exerciseMinutes = series { d in max(0, 62 * season(d) + 25 * noise(d)) }
        t.flightsClimbed = series { d in max(0, 12 * season(d) + 5 * noise(d)) }
        t.walkingSpeedMetersPerSecond = series { 1.36 + 0.03 * sin($0 / 45) }
        t.walkingHeartRate = series { 104 - $0 * 0.004 + 3 * noise($0) }
        for key in [\HealthTrends.steps, \.activeEnergyKcal, \.exerciseMinutes, \.flightsClimbed] {
            if let last = t[keyPath: key].indices.last { t[keyPath: key][last].value *= 0.3 }
        }
        t.nights = Self.sampleNights(now: now, calendar: cal)
        storedTrends = t
    }
    #endif
}

extension HKWorkoutActivityType {
    init(displayName: String) {
        switch displayName {
        case "Running":     self = .running
        case "Walking":     self = .walking
        case "Cycling":     self = .cycling
        case "Hiking":      self = .hiking
        case "Swimming", "Pool Swim", "Open Water":
            self = .swimming
        case "Strength":    self = .traditionalStrengthTraining
        case "HIIT":        self = .highIntensityIntervalTraining
        case "Yoga":        self = .yoga
        case "Pilates":     self = .pilates
        case "Core":        self = .coreTraining
        case "Elliptical":  self = .elliptical
        case "Rowing":      self = .rowing
        case "Stairs":      self = .stairClimbing
        case "Tennis":      self = .tennis
        case "Soccer":      self = .soccer
        case "Basketball":  self = .basketball
        case "Golf":        self = .golf
        case "Kickboxing":  self = .kickboxing
        case "Jump Rope":   self = .jumpRope
        case "Dance":       self = .cardioDance
        case "Cardio":      self = .mixedCardio
        case "Flexibility": self = .flexibility
        case "Cooldown":    self = .cooldown
        default:            self = .other
        }
    }

    var displayName: String {
        switch self {
        case .running: return "Running"
        case .walking: return "Walking"
        case .cycling: return "Cycling"
        case .hiking: return "Hiking"
        case .swimming: return "Swimming"
        case .traditionalStrengthTraining, .functionalStrengthTraining: return "Strength"
        case .highIntensityIntervalTraining: return "HIIT"
        case .yoga: return "Yoga"
        case .pilates: return "Pilates"
        case .coreTraining: return "Core"
        case .elliptical: return "Elliptical"
        case .rowing: return "Rowing"
        case .stairClimbing: return "Stairs"
        case .tennis: return "Tennis"
        case .soccer: return "Soccer"
        case .basketball: return "Basketball"
        case .golf: return "Golf"
        case .kickboxing: return "Kickboxing"
        case .jumpRope: return "Jump Rope"
        case .cardioDance, .socialDance: return "Dance"
        case .mixedCardio: return "Cardio"
        case .flexibility: return "Flexibility"
        case .cooldown: return "Cooldown"
        default: return "Workout"
        }
    }
}

@MainActor final class NightMotionStore {
    static let shared = NightMotionStore()

    private(set) var windows: [NightMotionReport.Window] = []
    private let url = AppSupport.directory.appending(path: "night-motion.json")

    private init() {
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([NightMotionReport.Window].self, from: data) {
            windows = saved
        }
    }

    func merge(_ report: NightMotionReport) {
        guard FeatureAccessStore.fitnessAllowed else { return }
        let incoming = Set(report.windows.map(\.start))
        let cutoff = Date().addingTimeInterval(-16 * 86_400)
        windows = (windows.filter { !incoming.contains($0.start) } + report.windows)
            .filter { $0.end > cutoff }
            .sorted { $0.start < $1.start }
        if let data = try? JSONEncoder().encode(windows) { try? HealthFileProtection.write(data, to: url) }
    }
}
#endif

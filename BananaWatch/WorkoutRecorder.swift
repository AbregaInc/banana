import Foundation
import SwiftUI
import HealthKit
import CoreMotion
import CoreLocation
import WatchKit
import os

struct WorkoutSummary: Codable, Identifiable, Hashable {
    var id: UUID
    var start: Date
    var end: Date
    var activity: String
    var avgHeartRate: Double?
    var totalEnergy: Double?
    var totalDistance: Double?
    var sampleCount: Int
    var poolLengthMeters: Double? = nil
    var lapDurations: [TimeInterval] = []
    var traceparent: String? = nil
    var pauses: [FitnessPause] = []

    var duration: TimeInterval { max(0, end.timeIntervalSince(start) - WorkoutPauses.pausedSeconds(pauses)) }

    private enum CodingKeys: String, CodingKey {
        case id, start, end, activity, avgHeartRate, totalEnergy, totalDistance, sampleCount
        case poolLengthMeters, lapDurations, traceparent, pauses
    }
}

extension WorkoutSummary {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        start = try container.decode(Date.self, forKey: .start)
        end = try container.decode(Date.self, forKey: .end)
        activity = try container.decode(String.self, forKey: .activity)
        avgHeartRate = try container.decodeIfPresent(Double.self, forKey: .avgHeartRate)
        totalEnergy = try container.decodeIfPresent(Double.self, forKey: .totalEnergy)
        totalDistance = try container.decodeIfPresent(Double.self, forKey: .totalDistance)
        sampleCount = try container.decode(Int.self, forKey: .sampleCount)
        poolLengthMeters = try container.decodeIfPresent(Double.self, forKey: .poolLengthMeters)
        lapDurations = try container.decodeIfPresent([TimeInterval].self, forKey: .lapDurations) ?? []
        traceparent = try container.decodeIfPresent(String.self, forKey: .traceparent)
        pauses = try container.decodeIfPresent([FitnessPause].self, forKey: .pauses) ?? []
    }
}

struct WorkoutSplit: Identifiable, Equatable {
    let number: Int
    let duration: TimeInterval
    let elapsed: TimeInterval

    var id: Int { number }
}

@MainActor
final class WorkoutLiveMetrics: ObservableObject {
    @Published var elapsed: TimeInterval = 0
    @Published var heartRate: Double = 0
    @Published var energy: Double = 0
    @Published var distance: Double = 0
    @Published var pace: Double = 0
    @Published fileprivate(set) var isPaused = false
    @Published fileprivate(set) var splits: [WorkoutSplit] = []
    @Published fileprivate(set) var splitDistanceMeters: Double?

    var supportsDistanceSplits: Bool { splitDistanceMeters != nil }
    var currentSplitElapsed: TimeInterval {
        max(0, elapsed - (splits.last?.elapsed ?? 0))
    }
    var currentSplitDistanceMeters: Double {
        guard let splitDistanceMeters else { return 0 }
        return min(splitDistanceMeters, max(0, distance - Double(splits.count) * splitDistanceMeters))
    }
}

enum WorkoutRecoveryError: Error {
    case noCheckpoint
}

@MainActor
final class WorkoutRecorder: NSObject, ObservableObject {
    static let shared = WorkoutRecorder()
    @Published var isAuthorized = false
    @Published var isRecording = false
    @Published private(set) var isRecovering = false
    let live = WorkoutLiveMetrics()
    @Published private(set) var isPoolSwimming = false
    @Published private(set) var isSwimTouchInputLocked = false
    @Published var lastError: String?
    @Published var savedSessions: [WorkoutSummary] = []

    @Published private(set) var restDeadline: Date?
    private var restTask: Task<Void, Never>?

    var showsRestTimer: Bool {
        [.traditionalStrengthTraining, .functionalStrengthTraining, .crossTraining, .other].contains(activity)
    }

    func startRest(seconds: Int) {
        guard isRecording, showsRestTimer, [30, 60].contains(seconds) else { return }
        restTask?.cancel()
        restDeadline = Date().addingTimeInterval(TimeInterval(seconds))
        restTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            guard let self, self.isRecording else { return }
            self.restDeadline = nil
            for pulse in 0..<3 {
                guard !Task.isCancelled else { return }
                if pulse > 0 {
                    do { try await Task.sleep(for: .milliseconds(1200)) }
                    catch { return }
                }
                guard !Task.isCancelled, self.isRecording else { return }
                WKInterfaceDevice.current().play(.notification)
            }
        }
    }

    func cancelRest() {
        restTask?.cancel(); restTask = nil; restDeadline = nil
    }

    private(set) var activity: HKWorkoutActivityType = .other
    var showsPace: Bool { [.running, .walking, .hiking].contains(activity) }

    private var paceSamples: [(t: TimeInterval, d: Double)] = []
    private var paceWindowMeters: Double = 400
    private var lastSplitSample: (elapsed: TimeInterval, distance: Double)?

    var elapsed: TimeInterval { live.elapsed }
    var heartRate: Double { live.heartRate }
    var energy: Double { live.energy }
    var distance: Double { live.distance }
    var pace: Double { live.pace }
    var splits: [WorkoutSplit] { live.splits }
    var splitDistanceMeters: Double? { live.splitDistanceMeters }
    var supportsDistanceSplits: Bool { live.supportsDistanceSplits }
    var currentSplitElapsed: TimeInterval { live.currentSplitElapsed }
    var currentSplitDistanceMeters: Double { live.currentSplitDistanceMeters }

    private let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var recoveredSession = false
    private var healthKitEndRequestedAt: Date?
    private let recoveryStore = WorkoutRecoveryStore(directory:
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "WorkoutRecovery", directoryHint: .isDirectory))

    private let motion = CMMotionManager()
    private let motionQueue = OperationQueue()
    private let locationManager = CLLocationManager()
    private let altimeter = CMAltimeter()

    private var writer: SampleWriter?
    private var sessionID = UUID()
    private var startDate: Date?
    private var pauses: [FitnessPause] = []
    private var pausedSince: TimeInterval?
    private var sessionIndoor = false
    var isPaused: Bool { live.isPaused }
    private var activityName = "Workout"
    private var hrSum = 0.0
    private var hrCount = 0
    private var timer: Timer?
    private var waterLockTimer: Timer?
    private var hasObservedWaterLock = false
    private var diagnosticSpan: DiagnosticSpan?
    private var lastDiagnosticCheckpointMinute = 0
    private let gyroSampleObserved = OSAllocatedUnfairLock<Bool>(initialState: false)
    private var gyroSilenceCheckTimer: Timer?
    private let barometricAltitudeObserved = OSAllocatedUnfairLock<Bool>(initialState: false)

    private var processedWorkoutEventCount = 0

    private var observedOpportunisticKinds = Set<FitnessSample.Kind>()
    private var expectedOpportunisticKinds = Set<FitnessSample.Kind>()

    private let summaryStore = SummaryStore()

    private let hrType = HKQuantityType(.heartRate)
    private let energyType = HKQuantityType(.activeEnergyBurned)
    private let distanceType = HKQuantityType(.distanceWalkingRunning)
    private let cyclingDistanceType = HKQuantityType(.distanceCycling)
    private let swimmingDistanceType = HKQuantityType(.distanceSwimming)
    private let runningSpeedType = HKQuantityType(.runningSpeed)
    private let cyclingSpeedType = HKQuantityType(.cyclingSpeed)
    private let runningPowerType = HKQuantityType(.runningPower)
    private let cyclingPowerType = HKQuantityType(.cyclingPower)
    private let cyclingCadenceType = HKQuantityType(.cyclingCadence)
    private let strideLengthType = HKQuantityType(.runningStrideLength)
    private let verticalOscillationType = HKQuantityType(.runningVerticalOscillation)
    private let groundContactType = HKQuantityType(.runningGroundContactTime)
    private let strokeCountType = HKQuantityType(.swimmingStrokeCount)
    private let stepCountType = HKQuantityType(.stepCount)
    private let physicalEffortType = HKQuantityType(.physicalEffort)
    private let estimatedEffortType = HKQuantityType(.estimatedWorkoutEffortScore)
    private let perfusionIndexType = HKQuantityType(.peripheralPerfusionIndex)
    private let underwaterDepthType = HKQuantityType(.underwaterDepth)
    private let waterTemperatureType = HKQuantityType(.waterTemperature)

    private var distanceTypes: Set<HKQuantityType> {
        [distanceType, cyclingDistanceType, swimmingDistanceType]
    }
    private var performanceTypes: Set<HKQuantityType> {
        [runningSpeedType, cyclingSpeedType, runningPowerType, cyclingPowerType,
         cyclingCadenceType, strideLengthType, verticalOscillationType,
         groundContactType, strokeCountType,
         stepCountType, physicalEffortType, estimatedEffortType, perfusionIndexType,
         underwaterDepthType, waterTemperatureType]
    }

    private static func computeExpectedOpportunisticKinds(activity: HKWorkoutActivityType, indoor: Bool) -> Set<FitnessSample.Kind> {
        var kinds: Set<FitnessSample.Kind> = [.stepCount, .physicalEffort, .effortScore, .perfusionIndex]
        if activity == .swimming {
            kinds.formUnion([.underwaterDepth, .waterTemperature, .strokeStyle])
        }
        if !indoor {
            kinds.insert(.barometricAltitude)
        }
        return kinds
    }

    override init() {
        super.init()
        savedSessions = summaryStore.load()
        WatchSyncManager.shared.resendPending(savedSessions)
        locationManager.delegate = self
        motionQueue.maxConcurrentOperationCount = 1
        motion.accelerometerUpdateInterval = 1.0 / 25.0
        motion.gyroUpdateInterval = 1.0 / 25.0
    }

    func deleteSession(_ id: UUID) {
        guard WatchFitnessAccess.allowed else { return }
        savedSessions.removeAll { $0.id == id }
        summaryStore.save(savedSessions)
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "Sessions", directoryHint: .isDirectory)
        for ext in ["lz", "bin", "jsonl"] {
            try? FileManager.default.removeItem(at: dir.appending(path: "session-\(id.uuidString).\(ext)"))
        }
    }

    private var shareTypes: Set<HKSampleType> {
        var types: Set<HKSampleType> = [HKObjectType.workoutType(), energyType, hrType]
        types.formUnion(distanceTypes.map { $0 as HKSampleType })
        return types
    }
    private var readTypes: Set<HKObjectType> {
        var types: Set<HKObjectType> = [hrType, energyType, HKQuantityType(.heartRateVariabilitySDNN)]
        types.formUnion(distanceTypes.map { $0 as HKObjectType })
        types.formUnion(performanceTypes.map { $0 as HKObjectType })
        return types
    }

    func refreshAuthorization() async {
        guard WatchFitnessAccess.allowed else { return }
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let status: HKAuthorizationRequestStatus = await withCheckedContinuation { continuation in
            healthStore.getRequestStatusForAuthorization(toShare: shareTypes, read: readTypes) { status, _ in
                continuation.resume(returning: status)
            }
        }
        isAuthorized = (status == .unnecessary)
    }

    func requestAuthorization() async {
        guard WatchFitnessAccess.allowed else { return }
        guard HKHealthStore.isHealthDataAvailable() else {
            lastError = "Health data isn't available on this device."
            return
        }
        let share = shareTypes
        let read = readTypes
        do {
            try await healthStore.requestAuthorization(toShare: share, read: read)
            guard WatchFitnessAccess.allowed else { return }
            isAuthorized = true
            locationManager.requestWhenInUseAuthorization()
        } catch {
            Logger().error("Health access request failed: \(error.localizedDescription, privacy: .private)")
            lastError = "Couldn’t request Health access."
        }
    }

    func start(
        activity activity_: HKWorkoutActivityType = .other,
        name: String = "Workout",
        indoor: Bool = false,
        splitDistanceMeters requestedSplitDistance: Double? = nil,
        paceWindowMeters requestedPaceWindow: Double = 400,
        swimmingLocation: HKWorkoutSwimmingLocationType? = nil,
        lapLengthMeters: Double? = nil
    ) {
        guard WatchFitnessAccess.allowed else { return }
        switch WorkoutStartGate.decision(
            isRecording: isRecording, isRecovering: isRecovering, hasSession: session != nil,
            hasBuilder: builder != nil, healthKitEndRequestedAt: healthKitEndRequestedAt, now: Date()
        ) {
        case .proceed:
            break
        case .refuse(let message):
            if let message { lastError = message }
            DiagnosticJournal.shared.record(operation: "workout.capture", name: "start_refused",
                attributes: ["message": message ?? "already_recording"])
            return
        case .endStaleSessionThenProceed:
            DiagnosticJournal.shared.record(operation: "workout.capture", name: "stale_session_ended")
            session?.end()
            session = nil
            builder = nil
            healthKitEndRequestedAt = nil
        }
        sessionID = UUID()
        let diagnostic = DiagnosticJournal.shared.startSpan(
            "workout.capture",
            attributes: [
                "session_id": sessionID.uuidString.lowercased(),
                "activity_type": String(activity_.rawValue),
                "indoor": indoor ? "true" : "false",
            ])
        diagnosticSpan = diagnostic
        let config = HKWorkoutConfiguration()
        config.activityType = activity_
        config.locationType = indoor ? .indoor : .outdoor
        if let swimmingLocation { config.swimmingLocationType = swimmingLocation }
        if let lapLengthMeters, lapLengthMeters > 0 {
            config.lapLength = HKQuantity(unit: .meter(), doubleValue: lapLengthMeters)
        }
        do {
            DiagnosticJournal.shared.checkpoint(diagnostic, "start_session_init")
            let s = try HKWorkoutSession(healthStore: healthStore, configuration: config)
            let b = s.associatedWorkoutBuilder()
            b.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: config)
            for type in performanceTypes {
                b.dataSource?.enableCollection(for: type, predicate: nil)
            }
            s.delegate = self
            b.delegate = self

            let now = Date()
            writer = SampleWriter(sessionID: sessionID, start: now)
            if writer == nil {
                DiagnosticJournal.shared.checkpoint(
                    diagnostic,
                    "sample_writer_unavailable")
            }
            session = s
            builder = b
            startDate = now
            activityName = name
            activity = activity_
            hrSum = 0; hrCount = 0
            live.energy = 0; live.distance = 0; live.heartRate = 0; live.elapsed = 0
            live.pace = 0; paceSamples.removeAll()
            pauses = []; pausedSince = nil; live.isPaused = false
            sessionIndoor = indoor
            paceWindowMeters = max(100, requestedPaceWindow)
            isPoolSwimming = activity_ == .swimming && swimmingLocation == .pool
            let splitInterval = isPoolSwimming ? lapLengthMeters : (showsPace ? requestedSplitDistance : nil)
            resetSplits(distance: splitInterval)
            hasObservedWaterLock = false
            isSwimTouchInputLocked = activity_ == .swimming
            lastDiagnosticCheckpointMinute = 0
            processedWorkoutEventCount = 0
            observedOpportunisticKinds.removeAll()
            expectedOpportunisticKinds = Self.computeExpectedOpportunisticKinds(activity: activity_, indoor: indoor)

            try saveRecoveryCheckpoint()
            recoveredSession = false

            DiagnosticJournal.shared.checkpoint(diagnostic, "start_activity_requested")
            s.startActivity(with: now)
            DiagnosticJournal.shared.checkpoint(diagnostic, "start_collection_requested")
            b.beginCollection(withStart: now) { [weak self] succeeded, error in
                Task { @MainActor in
                    guard let self, self.session === s, let diagnostic = self.diagnosticSpan else { return }
                    DiagnosticJournal.shared.checkpoint(
                        diagnostic,
                        succeeded ? "healthkit_collection_started" : "healthkit_collection_failed",
                        attributes: error.map { ["error": $0.localizedDescription] } ?? [:])
                    if !succeeded {
                        self.lastError = error?.localizedDescription ?? "HealthKit couldn’t start recording the workout."
                        s.end()
                        self.sensorsShouldStop(reason: "healthkit_collection_failed", error: error)
                    }
                }
            }
            DiagnosticJournal.shared.checkpoint(diagnostic, "start_sensors_requested")
            startSensors(indoor: indoor)
            startTimer()
            isRecording = true
        } catch {
            writer?.close()
            writer = nil
            session = nil
            builder = nil
            startDate = nil
            lastError = "Couldn't start workout: \(error.localizedDescription)"
            DiagnosticJournal.shared.finish(
                diagnostic,
                status: .failed,
                reason: "healthkit_session_start_failed",
                attributes: ["error": error.localizedDescription])
            diagnosticSpan = nil
            isPoolSwimming = false
            isSwimTouchInputLocked = false
        }
    }

    private func saveRecoveryCheckpoint() throws {
        guard let startDate else { return }
        let value = WorkoutRecoveryCheckpoint(sessionID: sessionID, start: startDate,
            activityType: activity.rawValue, name: activityName, indoor: sessionIndoor,
            paceWindowMeters: paceWindowMeters, splitDistanceMeters: splitDistanceMeters,
            splits: splits.map { .init(number: $0.number, duration: $0.duration, elapsed: $0.elapsed) },
            splitSampleElapsed: lastSplitSample?.elapsed ?? 0,
            splitSampleDistance: lastSplitSample?.distance ?? 0)
        try recoveryStore.save(value)
    }

    func recoverActiveWorkout() {
        guard !isRecording, !isRecovering, session == nil, builder == nil else { return }
        isRecovering = true
        healthStore.recoverActiveWorkoutSession { [weak self] recovered, error in
            Task { @MainActor in
                guard let self else { return }
                defer { self.isRecovering = false }
                do {
                    if let error { throw error }
                    guard let recovered, let start = recovered.startDate else {
                        throw CocoaError(.coderValueNotFound)
                    }
                    try self.restore(recovered, start: start)
                } catch WorkoutRecoveryError.noCheckpoint {
                    recovered?.end()
                    DiagnosticJournal.shared.record(operation: "workout.capture", name: "orphan_session_ended")
                } catch {
                    recovered?.end()
                    self.lastError = "Couldn’t recover the active workout: \(error.localizedDescription)"
                    DiagnosticJournal.shared.record(operation: "workout.capture", name: "recovery_failed",
                        attributes: ["error": error.localizedDescription])
                    WatchSyncManager.shared.queueDiagnosticSnapshot(reason: "workout_recovery_failed")
                }
            }
        }
    }

    private func restore(_ recovered: HKWorkoutSession, start sessionStart: Date) throws {
        let config = recovered.workoutConfiguration
        guard let checkpoint = try recoveryStore.load() else { throw WorkoutRecoveryError.noCheckpoint }
        guard checkpoint.matches(start: sessionStart, activityType: config.activityType.rawValue),
              let recoveredWriter = SampleWriter(sessionID: checkpoint.sessionID, start: checkpoint.start, resuming: true) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let start = checkpoint.start
        sessionID = checkpoint.sessionID
        startDate = start
        activity = config.activityType
        activityName = checkpoint.name
        sessionIndoor = checkpoint.indoor
        paceWindowMeters = checkpoint.paceWindowMeters
        writer = recoveredWriter
        session = recovered
        let b = recovered.associatedWorkoutBuilder()
        builder = b
        recoveredSession = true
        b.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: config)
        for type in performanceTypes { b.dataSource?.enableCollection(for: type, predicate: nil) }
        isPoolSwimming = activity == .swimming && config.swimmingLocationType == .pool
        isSwimTouchInputLocked = activity == .swimming
        resetSplits(distance: checkpoint.splitDistanceMeters)
        live.splits = checkpoint.splits.map { WorkoutSplit(number: $0.number, duration: $0.duration, elapsed: $0.elapsed) }
        lastSplitSample = (checkpoint.splitSampleElapsed, checkpoint.splitSampleDistance)
        pauses = []; pausedSince = nil
        for event in b.workoutEvents.sorted(by: { $0.dateInterval.start < $1.dateInterval.start }) {
            let offset = max(0, event.dateInterval.start.timeIntervalSince(start))
            if event.type == .pause { pausedSince = pausedSince ?? offset }
            if event.type == .resume, let since = pausedSince {
                pauses.append(FitnessPause(start: since, end: offset))
                pausedSince = nil
            }
        }
        live.isPaused = recovered.state == .paused
        if live.isPaused, pausedSince == nil { pausedSince = Date().timeIntervalSince(start) }
        if !live.isPaused { pausedSince = nil }
        live.elapsed = WorkoutPauses.activeElapsed(wall: Date().timeIntervalSince(start), pauses: pauses, openSince: pausedSince)
        diagnosticSpan = DiagnosticJournal.shared.startSpan("workout.capture", attributes: [
            "session_id": sessionID.uuidString.lowercased(), "recovered": "true",
            "buffer_tail_may_be_missing": "true"
        ])
        processedWorkoutEventCount = b.workoutEvents.count
        expectedOpportunisticKinds = Self.computeExpectedOpportunisticKinds(activity: activity, indoor: sessionIndoor)
        for type in readTypes.compactMap({ $0 as? HKQuantityType }) {
            if let stats = b.statistics(for: type) { handleStatistics(type, stats) }
        }
        recovered.delegate = self
        b.delegate = self
        isAuthorized = true
        isRecording = true
        WatchSyncManager.shared.announceWorkoutStarted(id: sessionID, start: start)
        startTimer()
        if !live.isPaused { startSensors(indoor: sessionIndoor) }
        if recovered.state == .ended || recovered.state == .stopped {
            sensorsShouldStop(reason: "recovered_ended_session")
        }
    }

    private func enableWaterLockIfNeeded(for activeSession: HKWorkoutSession) {
        guard activeSession === session, activity == .swimming else { return }
        let device = WKInterfaceDevice.current()
        if !device.isWaterLockEnabled {
            device.enableWaterLock()
        }
        if device.isWaterLockEnabled {
            hasObservedWaterLock = true
            if !isSwimTouchInputLocked { isSwimTouchInputLocked = true }
        }
        startWaterLockMonitoring()
        if let diagnosticSpan {
            DiagnosticJournal.shared.checkpoint(
                diagnosticSpan,
                "water_lock_requested",
                attributes: ["enabled": device.isWaterLockEnabled ? "true" : "false"])
        }
    }

    private static let waterLockPollingInterval: TimeInterval = 0.25
    private static let waterLockSteadyStateInterval: TimeInterval = 1.0

    private func startWaterLockMonitoring() {
        startWaterLockMonitoring(interval: Self.waterLockPollingInterval)
    }

    private func startWaterLockMonitoring(interval: TimeInterval) {
        waterLockTimer?.invalidate()
        waterLockTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRecording, self.activity == .swimming else { return }
                let device = WKInterfaceDevice.current()
                if device.isWaterLockEnabled {
                    let wasAlreadyObserved = self.hasObservedWaterLock
                    self.hasObservedWaterLock = true
                    if !self.isSwimTouchInputLocked { self.isSwimTouchInputLocked = true }
                    if !wasAlreadyObserved, interval != Self.waterLockSteadyStateInterval {
                        self.startWaterLockMonitoring(interval: Self.waterLockSteadyStateInterval)
                    }
                } else if self.hasObservedWaterLock {
                    if self.isSwimTouchInputLocked { self.isSwimTouchInputLocked = false }
                } else {
                    device.enableWaterLock()
                }
            }
        }
        waterLockTimer?.tolerance = interval == Self.waterLockPollingInterval ? 0.05 : 0.2
    }

    private func stopWaterLockMonitoring() {
        waterLockTimer?.invalidate()
        waterLockTimer = nil
        hasObservedWaterLock = false
        isSwimTouchInputLocked = false
    }

    #if DEBUG
    func startFakeWorkout(splitDistanceMeters: Double, poolSwimming: Bool = false) {
        guard !isRecording else { return }
        isAuthorized = true
        isRecording = true
        let seeded: TimeInterval = 32 * 60 + 18
        startDate = Date().addingTimeInterval(-seeded)
        pauses = []; pausedSince = nil; live.isPaused = false
        live.elapsed = seeded
        live.heartRate = 128
        live.energy = 402
        live.distance = 5_240
        live.pace = 0; paceSamples.removeAll()
        activityName = poolSwimming ? "Pool Swim" : "Running"
        activity = ProcessInfo.processInfo.arguments.contains("--strength-workout") ? .traditionalStrengthTraining : poolSwimming ? .swimming : .running
        isPoolSwimming = poolSwimming
        resetSplits(distance: showsRestTimer ? nil : splitDistanceMeters)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let start = self.startDate, !self.live.isPaused else { return }
                self.live.elapsed = WorkoutPauses.activeElapsed(wall: Date().timeIntervalSince(start),
                                                                pauses: self.pauses, openSince: nil)
                self.live.heartRate = 120 + 20 * sin(self.live.elapsed / 12)
                self.live.energy = self.live.elapsed * 0.18
                let speed = 2.8 + 0.4 * sin(self.live.elapsed / 20)
                self.live.distance += speed
                self.updatePace()
                self.updateSplits()
            }
        }
    }

    func debugSeedSplits() {
        guard let splitDistanceMeters else { return }
        live.elapsed = 31 * 60 + 24
        startDate = Date().addingTimeInterval(-elapsed)
        live.distance = splitDistanceMeters * 3.42
        updatePace()
        updateSplits()
    }
    #endif

    func stop() {
        cancelRest()
        #if DEBUG
        if session == nil, isRecording {
            isRecording = false
            timer?.invalidate(); timer = nil
            startDate = nil
            pauses = []; pausedSince = nil; live.isPaused = false
            return
        }
        #endif
        guard isRecording, let s = session, let b = builder, let start = startDate else { return }
        if let diagnosticSpan {
            DiagnosticJournal.shared.checkpoint(
                diagnosticSpan,
                "user_requested_stop",
                attributes: workoutDiagnosticAttributes())
        }
        isRecording = false
        stopSensors()
        timer?.invalidate(); timer = nil
        stopWaterLockMonitoring()

        let end = Date()
        finalize(start: start, end: end, requestedStatus: .succeeded, reason: "user_stopped")
        endHealthKit(session: s, builder: b, end: end)
    }

    private func endHealthKit(session s: HKWorkoutSession, builder b: HKLiveWorkoutBuilder, end: Date) {
        healthKitEndRequestedAt = Date()
        DiagnosticJournal.shared.record(operation: "workout.session", name: "healthkit_end_requested")
        s.end()
        b.endCollection(withEnd: end) { [weak self] succeeded, error in
            Task { @MainActor in
                guard let self else { return }
                self.healthKitEndRequestedAt = nil
                DiagnosticJournal.shared.record(
                    operation: "workout.session",
                    name: succeeded ? "healthkit_end_collection_succeeded" : "healthkit_end_collection_failed",
                    attributes: error.map { ["error": $0.localizedDescription] } ?? [:])
            }
        }
    }

    private func finalize(
        start: Date,
        end: Date,
        requestedStatus: DiagnosticSpanStatus,
        reason: String,
        error: Error? = nil
    ) {
        writer?.close()
        if writer?.failed == true {
            lastError = "Couldn’t save all workout samples."
        }
        let sampleCount = writer?.count ?? 0
        let transferURL = writer?.compressedForTransfer()
        let recordedPauses = WorkoutPauses.closed(pauses, openSince: pausedSince, at: end.timeIntervalSince(start))
        let summary = WorkoutSummary(
            id: sessionID, start: start, end: end, activity: activityName,
            avgHeartRate: recoveredSession
                ? builder?.statistics(for: hrType)?.averageQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
                : hrCount > 0 ? hrSum / Double(hrCount) : nil,
            totalEnergy: energy, totalDistance: distance,
            sampleCount: sampleCount,
            poolLengthMeters: isPoolSwimming ? splitDistanceMeters : nil,
            lapDurations: isPoolSwimming ? splits.map(\.duration) : [],
            traceparent: diagnosticSpan?.context.traceparent,
            pauses: recordedPauses
        )
        savedSessions.insert(summary, at: 0)
        let summarySaved = summaryStore.save(savedSessions)
        WatchSyncManager.shared.announceWorkoutEnded(summary)

        if let url = transferURL {
            WatchSyncManager.shared.sendWorkout(fileURL: url, summary: summary)
        }
        if let diagnosticSpan {
            let missingOpportunisticKinds = expectedOpportunisticKinds.subtracting(observedOpportunisticKinds)
            if !missingOpportunisticKinds.isEmpty {
                DiagnosticJournal.shared.checkpoint(
                    diagnosticSpan,
                    "opportunistic_signals_silent",
                    attributes: ["missing": missingOpportunisticKinds.map(\.rawValue).sorted().joined(separator: ",")])
            }
            var attributes = workoutDiagnosticAttributes()
            attributes["sample_count"] = String(sampleCount)
            attributes["sample_file_available"] = transferURL == nil ? "false" : "true"
            if let error {
                let failure = error as NSError
                attributes["error"] = failure.localizedDescription
                attributes["error_domain"] = failure.domain
                attributes["error_code"] = String(failure.code)
                attributes["error_user_info_keys"] = failure.userInfo.keys.sorted().joined(separator: ",")
                if let reason = failure.localizedFailureReason { attributes["error_failure_reason"] = reason }
                if let suggestion = failure.localizedRecoverySuggestion { attributes["error_recovery_suggestion"] = suggestion }
                if let underlying = failure.userInfo[NSUnderlyingErrorKey] as? NSError {
                    attributes["underlying_error_domain"] = underlying.domain
                    attributes["underlying_error_code"] = String(underlying.code)
                }
            }
            let status: DiagnosticSpanStatus =
                requestedStatus == .succeeded && transferURL != nil ? .succeeded : .failed
            let finalReason = transferURL == nil ? "sample_file_unavailable" : reason
            DiagnosticJournal.shared.finish(
                diagnosticSpan,
                status: status,
                reason: finalReason,
                attributes: attributes)
            if status == .failed {
                WatchSyncManager.shared.queueDiagnosticSnapshot(reason: finalReason)
            }
        }
        diagnosticSpan = nil
        if summarySaved { try? recoveryStore.remove(sessionID: sessionID) }
        writer = nil
        session = nil
        builder = nil
        startDate = nil
        isPoolSwimming = false
        pauses = []; pausedSince = nil; live.isPaused = false
    }

    func togglePause() {
        if isPaused { resume() } else { pause() }
    }

    func pause() {
        guard isRecording, !isPaused, let start = startDate else { return }
        notePaused(at: Date().timeIntervalSince(start))
        session?.pause()
    }

    func resume() {
        guard isRecording, isPaused, let start = startDate else { return }
        noteResumed(at: Date().timeIntervalSince(start))
        session?.resume()
    }

    private func notePaused(at offset: TimeInterval) {
        guard isRecording, !live.isPaused else { return }
        live.elapsed = WorkoutPauses.activeElapsed(wall: offset, pauses: pauses, openSince: nil)
        pausedSince = offset
        live.isPaused = true
        if session != nil { stopSensors() }
        if let diagnosticSpan {
            DiagnosticJournal.shared.checkpoint(diagnosticSpan, "paused", attributes: workoutDiagnosticAttributes())
        }
    }

    private func noteResumed(at offset: TimeInterval) {
        guard isRecording, live.isPaused else { return }
        if let since = pausedSince, offset > since { pauses.append(FitnessPause(start: since, end: offset)) }
        pausedSince = nil
        live.isPaused = false
        if session != nil { startSensors(indoor: sessionIndoor) }
        if let diagnosticSpan {
            DiagnosticJournal.shared.checkpoint(diagnosticSpan, "resumed", attributes: workoutDiagnosticAttributes())
        }
    }

    private static let gyroSilenceCheckDelay: TimeInterval = 4

    private func startSensors(indoor: Bool) {
        let w = writer
        if motion.isAccelerometerAvailable {
            motion.startAccelerometerUpdates(to: motionQueue) { sample, _ in
                guard let a = sample?.acceleration else { return }
                w?.append(.accel, v1: a.x, v2: a.y, v3: a.z)
            }
        } else if let diagnosticSpan {
            DiagnosticJournal.shared.checkpoint(diagnosticSpan, "accelerometer_unavailable")
        }

        if motion.isGyroAvailable {
            gyroSampleObserved.withLock { $0 = false }
            let observed = gyroSampleObserved
            var loggedObservation = false
            motion.startGyroUpdates(to: motionQueue) { sample, _ in
                guard let r = sample?.rotationRate else { return }
                if !loggedObservation {
                    loggedObservation = true
                    observed.withLock { $0 = true }
                }
                w?.append(.gyro, v1: r.x, v2: r.y, v3: r.z)
            }
            gyroSilenceCheckTimer?.invalidate()
            gyroSilenceCheckTimer = Timer.scheduledTimer(
                withTimeInterval: Self.gyroSilenceCheckDelay, repeats: false
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isRecording else { return }
                    self.gyroSilenceCheckTimer = nil
                    guard !observed.withLock({ $0 }) else { return }
                    if let diagnosticSpan = self.diagnosticSpan {
                        DiagnosticJournal.shared.checkpoint(diagnosticSpan, "gyroscope_silent")
                    }
                    self.startOrientationFallback()
                }
            }
        } else {
            if let diagnosticSpan {
                DiagnosticJournal.shared.checkpoint(diagnosticSpan, "gyroscope_unavailable")
            }
            startOrientationFallback()
        }

        guard !indoor else { return }
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.activityType = .fitness
        locationManager.distanceFilter = 5
        locationManager.startUpdatingLocation()

        if CMAltimeter.isAbsoluteAltitudeAvailable() {
            barometricAltitudeObserved.withLock { $0 = false }
            let altObserved = barometricAltitudeObserved
            altimeter.startAbsoluteAltitudeUpdates(to: motionQueue) { [weak self] data, _ in
                guard let data else { return }
                w?.append(.barometricAltitude, v1: data.altitude)
                var flipped = false
                altObserved.withLock { if !$0 { $0 = true; flipped = true } }
                if flipped {
                    Task { @MainActor in self?.observedOpportunisticKinds.insert(.barometricAltitude) }
                }
            }
        } else if let diagnosticSpan {
            DiagnosticJournal.shared.checkpoint(diagnosticSpan, "barometric_altitude_unavailable")
        }
    }

    private func startOrientationFallback() {
        guard motion.isDeviceMotionAvailable else { return }
        let w = writer
        motion.deviceMotionUpdateInterval = 1.0 / 25.0
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: motionQueue) { sample, _ in
            guard let q = sample?.attitude.quaternion else { return }
            let v = RotationVector.encode(x: q.x, y: q.y, z: q.z, w: q.w)
            w?.append(.orientation, v1: v.x, v2: v.y, v3: v.z)
        }
    }

    private func stopSensors() {
        gyroSilenceCheckTimer?.invalidate()
        gyroSilenceCheckTimer = nil
        motion.stopAccelerometerUpdates()
        motion.stopGyroUpdates()
        motion.stopDeviceMotionUpdates()
        locationManager.stopUpdatingLocation()
        altimeter.stopAbsoluteAltitudeUpdates()
    }

    func sensorsShouldStop(reason: String, error: Error? = nil) {
        cancelRest()
        stopSensors()
        timer?.invalidate()
        timer = nil
        stopWaterLockMonitoring()
        guard isRecording, let start = startDate else { return }
        isRecording = false
        finalize(
            start: start,
            end: Date(),
            requestedStatus: .failed,
            reason: reason,
            error: error)
    }

    private func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let start = self.startDate, !self.live.isPaused else { return }
                self.live.elapsed = WorkoutPauses.activeElapsed(wall: Date().timeIntervalSince(start),
                                                                pauses: self.pauses, openSince: nil)
                let minute = Int(self.elapsed / 60)
                if minute > self.lastDiagnosticCheckpointMinute,
                   let diagnosticSpan = self.diagnosticSpan {
                    self.lastDiagnosticCheckpointMinute = minute
                    DiagnosticJournal.shared.checkpoint(
                        diagnosticSpan,
                        "workout_minute",
                        attributes: self.workoutDiagnosticAttributes())
                }
            }
        }
        timer?.tolerance = 0.15
    }

    private func workoutDiagnosticAttributes() -> [String: String] {
        [
            "elapsed_seconds": String(Int(elapsed)),
            "distance_meters": String(Int(distance)),
            "heart_rate_bpm": String(Int(heartRate)),
            "sample_count": String(writer?.count ?? 0),
        ]
    }

    private func updatePace() {
        paceSamples.append((t: elapsed, d: distance))
        guard let last = paceSamples.last, last.d >= paceWindowMeters else { return }
        let targetDistance = last.d - paceWindowMeters

        while paceSamples.count > 1 && paceSamples[1].d <= targetDistance {
            paceSamples.removeFirst()
        }
        guard let first = paceSamples.first else { return }
        let windowStart: TimeInterval
        if paceSamples.count > 1, first.d < targetDistance {
            let next = paceSamples[1]
            let distanceDelta = next.d - first.d
            let fraction = distanceDelta > 0 ? (targetDistance - first.d) / distanceDelta : 0
            windowStart = first.t + (next.t - first.t) * min(1, max(0, fraction))
        } else {
            windowStart = first.t
        }
        let duration = last.t - windowStart
        guard duration >= 20 else { return }
        live.pace = duration / paceWindowMeters
    }

    private func resetSplits(distance: Double?) {
        live.splitDistanceMeters = distance
        live.splits.removeAll(keepingCapacity: true)
        lastSplitSample = distance == nil ? nil : (elapsed: 0, distance: 0)
    }

    private func updateSplits() {
        guard let interval = splitDistanceMeters, interval > 0 else { return }
        let previousCount = splits.count
        let previous = lastSplitSample ?? (elapsed: 0, distance: 0)
        guard distance >= previous.distance else {
            lastSplitSample = (elapsed: elapsed, distance: distance)
            return
        }

        let distanceDelta = distance - previous.distance
        let elapsedDelta = max(0, elapsed - previous.elapsed)
        var threshold = Double(splits.count + 1) * interval

        while threshold <= distance {
            let fraction = distanceDelta > 0
                ? min(1, max(0, (threshold - previous.distance) / distanceDelta))
                : 1
            let crossingElapsed = previous.elapsed + elapsedDelta * fraction
            let priorCrossing = splits.last?.elapsed ?? 0
            live.splits.append(WorkoutSplit(
                number: splits.count + 1,
                duration: max(0, crossingElapsed - priorCrossing),
                elapsed: crossingElapsed
            ))
            threshold = Double(splits.count + 1) * interval
        }

        lastSplitSample = (elapsed: elapsed, distance: distance)
        if splits.count != previousCount {
            do { try saveRecoveryCheckpoint() }
            catch {
                DiagnosticJournal.shared.record(operation: "workout.capture", name: "recovery_checkpoint_failed",
                    attributes: ["error": error.localizedDescription])
            }
        }
    }

    private static let physicalEffortUnit = HKUnit.kilocalorie()
        .unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .hour()))

    fileprivate func handleStatistics(_ type: HKQuantityType, _ stats: HKStatistics) {
        if type == hrType, let q = stats.mostRecentQuantity() {
            let bpm = q.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
            live.heartRate = bpm
            hrSum += bpm; hrCount += 1
            writer?.append(.heartRate, v1: bpm)
        } else if type == energyType, let q = stats.sumQuantity() {
            live.energy = q.doubleValue(for: .kilocalorie())
            writer?.append(.energy, v1: energy)
        } else if distanceTypes.contains(type), let q = stats.sumQuantity() {
            live.distance = q.doubleValue(for: .meter())
            writer?.append(.distance, v1: distance)
            updatePace()
            updateSplits()
        } else if (type == runningSpeedType || type == cyclingSpeedType), let q = stats.mostRecentQuantity() {
            writer?.append(.speed, v1: max(0, q.doubleValue(for: .meter().unitDivided(by: .second()))))
        } else if (type == runningPowerType || type == cyclingPowerType), let q = stats.mostRecentQuantity() {
            writer?.append(.power, v1: max(0, q.doubleValue(for: .watt())))
        } else if type == cyclingCadenceType, let q = stats.mostRecentQuantity() {
            writer?.append(.cadence, v1: max(0, q.doubleValue(for: .count().unitDivided(by: .minute()))))
        } else if type == strideLengthType, let q = stats.mostRecentQuantity() {
            writer?.append(.strideLength, v1: q.doubleValue(for: .meter()))
        } else if type == verticalOscillationType, let q = stats.mostRecentQuantity() {
            writer?.append(.verticalOscillation, v1: q.doubleValue(for: .meter()))
        } else if type == groundContactType, let q = stats.mostRecentQuantity() {
            writer?.append(.groundContactTime, v1: q.doubleValue(for: .second()))
        } else if type == strokeCountType, let q = stats.sumQuantity() {
            writer?.append(.strokeCount, v1: q.doubleValue(for: .count()))
        } else if type == stepCountType, let q = stats.sumQuantity() {
            writer?.append(.stepCount, v1: q.doubleValue(for: .count()))
            observedOpportunisticKinds.insert(.stepCount)
        } else if type == physicalEffortType, let q = stats.mostRecentQuantity() {
            writer?.append(.physicalEffort, v1: max(0, q.doubleValue(for: Self.physicalEffortUnit)))
            observedOpportunisticKinds.insert(.physicalEffort)
        } else if type == estimatedEffortType, let q = stats.mostRecentQuantity() {
            writer?.append(.effortScore, v1: max(0, q.doubleValue(for: .appleEffortScore())))
            observedOpportunisticKinds.insert(.effortScore)
        } else if type == perfusionIndexType, let q = stats.mostRecentQuantity() {
            writer?.append(.perfusionIndex, v1: max(0, q.doubleValue(for: .percent()) * 100))
            observedOpportunisticKinds.insert(.perfusionIndex)
        } else if type == underwaterDepthType, let q = stats.mostRecentQuantity() {
            writer?.append(.underwaterDepth, v1: max(0, q.doubleValue(for: .meter())))
            observedOpportunisticKinds.insert(.underwaterDepth)
        } else if type == waterTemperatureType, let q = stats.mostRecentQuantity() {
            writer?.append(.waterTemperature, v1: q.doubleValue(for: .degreeCelsius()))
            observedOpportunisticKinds.insert(.waterTemperature)
        }
    }

    fileprivate func handleNewWorkoutEvents(_ events: [HKWorkoutEvent]) {
        guard events.count > processedWorkoutEventCount else { return }
        for event in events[processedWorkoutEventCount...] {
            guard event.type == .lap,
                  let raw = event.metadata?[HKMetadataKeySwimmingStrokeStyle] as? Int,
                  let style = HKSwimmingStrokeStyle(rawValue: raw) else { continue }
            writer?.append(.strokeStyle, v1: Double(style.rawValue))
            observedOpportunisticKinds.insert(.strokeStyle)
        }
        processedWorkoutEventCount = events.count
    }
}

extension WorkoutRecorder: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {
        let events = workoutBuilder.workoutEvents
        Task { @MainActor in
            guard self.builder === workoutBuilder else { return }
            self.handleNewWorkoutEvents(events)
        }
    }

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder,
                                    didCollectDataOf collectedTypes: Set<HKSampleType>) {
        var pairs: [(HKQuantityType, HKStatistics)] = []
        for type in collectedTypes {
            guard let qType = type as? HKQuantityType,
                  let stats = workoutBuilder.statistics(for: qType) else { continue }
            pairs.append((qType, stats))
        }
        guard !pairs.isEmpty else { return }
        Task { @MainActor in
            guard self.builder === workoutBuilder else { return }
            for (qType, stats) in pairs { self.handleStatistics(qType, stats) }
        }
    }
}

extension WorkoutRecorder: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession,
                                    didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            DiagnosticJournal.shared.record(
                operation: "workout.session",
                name: "healthkit_state_changed",
                attributes: [
                    "from_state": String(fromState.rawValue),
                    "to_state": String(toState.rawValue),
                    "transition_unix_seconds": String(date.timeIntervalSince1970),
                    "session_start_unix_seconds": workoutSession.startDate.map { String($0.timeIntervalSince1970) } ?? "unknown",
                    "recording": self.isRecording ? "true" : "false",
                ])
        }
        if toState == .running {
            Task { @MainActor in
                guard self.session === workoutSession else { return }
                self.enableWaterLockIfNeeded(for: workoutSession)
                if fromState != .paused, let start = self.startDate {
                    WatchSyncManager.shared.announceWorkoutStarted(id: self.sessionID, start: start)
                }
                if fromState == .paused, let start = self.startDate {
                    self.noteResumed(at: date.timeIntervalSince(start))
                }
            }
            return
        }
        if toState == .paused {
            Task { @MainActor in
                guard self.session === workoutSession else { return }
                if let start = self.startDate { self.notePaused(at: date.timeIntervalSince(start)) }
            }
            return
        }
        guard toState == .ended || toState == .stopped else { return }
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            self.sensorsShouldStop(
                reason: "healthkit_session_ended",
                error: nil)
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didGenerate event: HKWorkoutEvent) {
        guard event.type == .pauseOrResumeRequest else { return }
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            self.togglePause()
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            self.lastError = error.localizedDescription
            self.sensorsShouldStop(
                reason: "healthkit_session_failed",
                error: error)
        }
    }
}

extension WorkoutRecorder: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            self.writer?.append(.location, v1: loc.coordinate.latitude, v2: loc.coordinate.longitude, v3: max(0, loc.speed))
            if loc.verticalAccuracy >= 0 { self.writer?.append(.altitude, v1: loc.altitude) }
        }
    }
}

private struct SummaryStore {
    private var url: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let file = dir.appending(path: "workout_summaries.json")
        HealthFileProtection.protectExisting(file)
        return file
    }

    func load() -> [WorkoutSummary] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([WorkoutSummary].self, from: data) else { return [] }
        return decoded
    }

    @discardableResult func save(_ summaries: [WorkoutSummary]) -> Bool {
        do {
            try HealthFileProtection.write(try JSONEncoder().encode(summaries), to: url)
            return true
        } catch { return false }
    }
}

#if BANANA_MODULE_WORKOUTS
import Foundation

struct HealthWorkout: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var activity: String = "Workout"
    var start: Date = .distantPast
    var end: Date = .distantPast
    var duration: TimeInterval = 0
    var energyKcal: Double?
    var distanceMeters: Double?
    var avgHeartRate: Double?
    var maxHeartRate: Double?
    var source: String = ""
    var sourceBundleID: String?
    var productType: String?
    var lapLengthMeters: Double?
    var syncIdentifier: String?
}

extension HealthWorkout {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
        activity = try c.decodeIfPresent(String.self, forKey: .activity) ?? activity
        start = try c.decodeIfPresent(Date.self, forKey: .start) ?? start
        end = try c.decodeIfPresent(Date.self, forKey: .end) ?? end
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? duration
        energyKcal = try c.decodeIfPresent(Double.self, forKey: .energyKcal)
        distanceMeters = try c.decodeIfPresent(Double.self, forKey: .distanceMeters)
        avgHeartRate = try c.decodeIfPresent(Double.self, forKey: .avgHeartRate)
        maxHeartRate = try c.decodeIfPresent(Double.self, forKey: .maxHeartRate)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? source
        sourceBundleID = try c.decodeIfPresent(String.self, forKey: .sourceBundleID)
        productType = try c.decodeIfPresent(String.self, forKey: .productType)
        lapLengthMeters = try c.decodeIfPresent(Double.self, forKey: .lapLengthMeters)
        syncIdentifier = try c.decodeIfPresent(String.self, forKey: .syncIdentifier)
    }
}

enum HealthWorkoutRemoval: Sendable, Equatable {
    case deletedFromHealth
    case hiddenInBanana
    case notFound
    case failed(String)

    var failure: String? {
        if case .failed(let reason) = self { return reason }
        return nil
    }

    static func cleanupResult(_ outcomes: [HealthWorkoutRemoval]) -> String {
        let removed = outcomes.filter { $0 == .deletedFromHealth }.count
        let failed = outcomes.filter { $0.failure != nil }.count
        let done = "Removed \(removed) extra \(removed == 1 ? "copy" : "copies") from Apple Health."
        guard failed > 0 else { return done }
        return done + " Couldn\u{2019}t remove \(failed)."
    }
}

struct WorkoutCleanupResult: Equatable, Sendable {
    let message: String
    let complete: Bool

    static func duplicates(_ outcomes: [HealthWorkoutRemoval], requested: Int) -> Self {
        let deleted = outcomes.filter { $0 == .deletedFromHealth }.count
        let skipped = requested - deleted - outcomes.filter { $0.failure != nil }.count
        var message = HealthWorkoutRemoval.cleanupResult(outcomes)
        if skipped > 0 { message += " Skipped \(skipped)." }
        return Self(message: message, complete: requested > 0 && deleted == requested)
    }

    static func swims(requested: Int, corrected: Int, updatedInHealth: Int) -> Self {
        let complete = requested > 0 && corrected == requested && updatedInHealth == requested
        let message = complete
            ? "Corrected \(corrected) \(corrected == 1 ? "swim" : "swims") to 25 yd."
            : "Corrected \(corrected) of \(requested) in Banana. Updated \(updatedInHealth) of \(requested) in Apple Health."
        return Self(message: message, complete: complete)
    }
}

struct PendingRemoval: Codable, Hashable, Sendable {
    var start: Date
    var expiresAt: Date

    static let ttl: TimeInterval = 24 * 60 * 60
    static let matchWindow: TimeInterval = WorkoutEntry.matchTolerance

    init(start: Date, now: Date = Date()) {
        self.start = start
        self.expiresAt = now.addingTimeInterval(Self.ttl)
    }

    private var createdAt: Date { expiresAt.addingTimeInterval(-Self.ttl) }

    func matches(_ workoutStart: Date, _ workoutEnd: Date, now: Date) -> Bool {
        expiresAt > now && abs(workoutStart.timeIntervalSince(start)) < Self.matchWindow && workoutEnd <= createdAt
    }
}

enum HealthSnapshotCoding {
    static let marker = Data("LZFSE1".utf8)

    static func pack(_ json: Data) -> Data? {
        guard let compressed = try? (json as NSData).compressed(using: .lzfse) else { return nil }
        return marker + (compressed as Data)
    }

    static func unpack(_ data: Data) -> Data? {
        guard data.starts(with: marker) else { return data }
        return try? (Data(data.dropFirst(marker.count)) as NSData).decompressed(using: .lzfse) as Data
    }

    static let inAsset = Data("IN-ASSET".utf8)

    static func snapshot(payload: Data, asset: () -> Data?) -> Data? {
        payload == inAsset ? asset() : payload
    }
}

struct MetricPoint: Codable, Hashable, Sendable {
    var date: Date
    var value: Double
}

struct RhythmHealth: Sendable {
    var sleep: [MetricPoint] = []
    var hrv: [MetricPoint] = []
    var restingHR: [MetricPoint] = []
}

struct HealthTrends: Codable, Sendable {
    var restingHR: [MetricPoint] = []
    var hrv: [MetricPoint] = []
    var respiratory: [MetricPoint] = []
    var vo2Max: [MetricPoint] = []
    var sleepHours: [MetricPoint] = []
    var bodyMassKg: [MetricPoint] = []
    var bodyFatPercentage: [MetricPoint] = []
    var leanBodyMassKg: [MetricPoint] = []
    var bodyMassIndex: [MetricPoint] = []
    var heightMeters: [MetricPoint] = []
    var steps: [MetricPoint] = []
    var activeEnergyKcal: [MetricPoint] = []
    var basalEnergyKcal: [MetricPoint] = []
    var exerciseMinutes: [MetricPoint] = []
    var flightsClimbed: [MetricPoint] = []
    var walkingSpeedMetersPerSecond: [MetricPoint] = []
    var walkingHeartRate: [MetricPoint] = []
    var nights: [NightSummary] = []

    var isEmpty: Bool {
        [restingHR, hrv, respiratory, vo2Max, sleepHours,
         bodyMassKg, bodyFatPercentage, leanBodyMassKg, bodyMassIndex, heightMeters,
         steps, activeEnergyKcal, basalEnergyKcal, exerciseMinutes, flightsClimbed,
         walkingSpeedMetersPerSecond, walkingHeartRate].allSatisfy(\.isEmpty)
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        restingHR = try c.decodeIfPresent([MetricPoint].self, forKey: .restingHR) ?? []
        hrv = try c.decodeIfPresent([MetricPoint].self, forKey: .hrv) ?? []
        respiratory = try c.decodeIfPresent([MetricPoint].self, forKey: .respiratory) ?? []
        vo2Max = try c.decodeIfPresent([MetricPoint].self, forKey: .vo2Max) ?? []
        sleepHours = try c.decodeIfPresent([MetricPoint].self, forKey: .sleepHours) ?? []
        bodyMassKg = try c.decodeIfPresent([MetricPoint].self, forKey: .bodyMassKg) ?? []
        bodyFatPercentage = try c.decodeIfPresent([MetricPoint].self, forKey: .bodyFatPercentage) ?? []
        leanBodyMassKg = try c.decodeIfPresent([MetricPoint].self, forKey: .leanBodyMassKg) ?? []
        bodyMassIndex = try c.decodeIfPresent([MetricPoint].self, forKey: .bodyMassIndex) ?? []
        heightMeters = try c.decodeIfPresent([MetricPoint].self, forKey: .heightMeters) ?? []
        steps = try c.decodeIfPresent([MetricPoint].self, forKey: .steps) ?? []
        activeEnergyKcal = try c.decodeIfPresent([MetricPoint].self, forKey: .activeEnergyKcal) ?? []
        basalEnergyKcal = try c.decodeIfPresent([MetricPoint].self, forKey: .basalEnergyKcal) ?? []
        exerciseMinutes = try c.decodeIfPresent([MetricPoint].self, forKey: .exerciseMinutes) ?? []
        flightsClimbed = try c.decodeIfPresent([MetricPoint].self, forKey: .flightsClimbed) ?? []
        walkingSpeedMetersPerSecond = try c.decodeIfPresent([MetricPoint].self, forKey: .walkingSpeedMetersPerSecond) ?? []
        walkingHeartRate = try c.decodeIfPresent([MetricPoint].self, forKey: .walkingHeartRate) ?? []
        nights = (try? c.decodeIfPresent([NightSummary].self, forKey: .nights)) ?? []
    }

    mutating func mergeNonEmpty(_ newer: HealthTrends) {
        if !newer.restingHR.isEmpty { restingHR = newer.restingHR }
        if !newer.hrv.isEmpty { hrv = newer.hrv }
        if !newer.respiratory.isEmpty { respiratory = newer.respiratory }
        if !newer.vo2Max.isEmpty { vo2Max = newer.vo2Max }
        if !newer.sleepHours.isEmpty { sleepHours = newer.sleepHours }
        if !newer.bodyMassKg.isEmpty { bodyMassKg = newer.bodyMassKg }
        if !newer.bodyFatPercentage.isEmpty { bodyFatPercentage = newer.bodyFatPercentage }
        if !newer.leanBodyMassKg.isEmpty { leanBodyMassKg = newer.leanBodyMassKg }
        if !newer.bodyMassIndex.isEmpty { bodyMassIndex = newer.bodyMassIndex }
        if !newer.heightMeters.isEmpty { heightMeters = newer.heightMeters }
        if !newer.steps.isEmpty { steps = newer.steps }
        if !newer.activeEnergyKcal.isEmpty { activeEnergyKcal = newer.activeEnergyKcal }
        if !newer.basalEnergyKcal.isEmpty { basalEnergyKcal = newer.basalEnergyKcal }
        if !newer.exerciseMinutes.isEmpty { exerciseMinutes = newer.exerciseMinutes }
        if !newer.flightsClimbed.isEmpty { flightsClimbed = newer.flightsClimbed }
        if !newer.walkingSpeedMetersPerSecond.isEmpty { walkingSpeedMetersPerSecond = newer.walkingSpeedMetersPerSecond }
        if !newer.walkingHeartRate.isEmpty { walkingHeartRate = newer.walkingHeartRate }
        if !newer.nights.isEmpty { nights = newer.nights }
    }
}

enum MetricKind: CaseIterable, Hashable, Sendable {
    case restingHR, hrv, respiratory, vo2Max, sleep
    case bodyMass, bodyFat, leanBodyMass, bodyMassIndex, height
    case steps, activeEnergy, basalEnergy, exercise, flightsClimbed, walkingSpeed, walkingHeartRate

    var title: String {
        switch self {
        case .restingHR: return "Resting HR"
        case .hrv: return "HRV"
        case .respiratory: return "Respiratory"
        case .vo2Max: return "VO₂ max"
        case .sleep: return "Sleep"
        case .bodyMass: return "Weight"
        case .bodyFat: return "Body fat"
        case .leanBodyMass: return "Lean body mass"
        case .bodyMassIndex: return "BMI"
        case .height: return "Height"
        case .steps: return "Steps"
        case .activeEnergy: return "Active energy"
        case .basalEnergy: return "Resting energy"
        case .exercise: return "Exercise"
        case .flightsClimbed: return "Flights climbed"
        case .walkingSpeed: return "Walking speed"
        case .walkingHeartRate: return "Walking HR"
        }
    }

    var icon: String {
        switch self {
        case .restingHR: return "heart.fill"
        case .hrv: return "waveform.path.ecg"
        case .respiratory: return "lungs.fill"
        case .vo2Max: return "figure.run"
        case .sleep: return "bed.double.fill"
        case .bodyMass: return "scalemass.fill"
        case .bodyFat: return "percent"
        case .leanBodyMass: return "figure.strengthtraining.traditional"
        case .bodyMassIndex: return "sum"
        case .height: return "ruler"
        case .steps: return "figure.walk"
        case .activeEnergy: return "flame.fill"
        case .basalEnergy: return "flame"
        case .exercise: return "figure.mixed.cardio"
        case .flightsClimbed: return "stairs"
        case .walkingSpeed: return "figure.walk.motion"
        case .walkingHeartRate: return "heart.text.square.fill"
        }
    }

    var higherIsBetter: Bool? {
        switch self {
        case .hrv, .vo2Max, .sleep: return true
        case .restingHR, .respiratory: return false
        case .bodyFat, .walkingHeartRate: return false
        case .leanBodyMass, .steps, .exercise, .flightsClimbed, .walkingSpeed: return true
        case .bodyMass, .bodyMassIndex, .height, .activeEnergy, .basalEnergy: return nil
        }
    }

    func series(_ trends: HealthTrends) -> [MetricPoint] {
        switch self {
        case .restingHR: return trends.restingHR
        case .hrv: return trends.hrv
        case .respiratory: return trends.respiratory
        case .vo2Max: return trends.vo2Max
        case .sleep: return trends.sleepHours
        case .bodyMass: return trends.bodyMassKg
        case .bodyFat: return trends.bodyFatPercentage
        case .leanBodyMass: return trends.leanBodyMassKg
        case .bodyMassIndex: return trends.bodyMassIndex
        case .height: return trends.heightMeters
        case .steps: return trends.steps
        case .activeEnergy: return trends.activeEnergyKcal
        case .basalEnergy: return trends.basalEnergyKcal
        case .exercise: return trends.exerciseMinutes
        case .flightsClimbed: return trends.flightsClimbed
        case .walkingSpeed: return trends.walkingSpeedMetersPerSecond
        case .walkingHeartRate: return trends.walkingHeartRate
        }
    }

    nonisolated(unsafe) static var imperial = false

    func displayValue(_ value: Double, imperial: Bool = MetricKind.imperial) -> Double {
        guard imperial else { return self == .walkingSpeed ? value * 3.6 : value }
        switch self {
        case .bodyMass, .leanBodyMass: return value * 2.204_622_6
        case .walkingSpeed: return value * 2.236_936_3
        case .height: return value / 0.0254
        default: return value
        }
    }

    func format(_ value: Double, imperial: Bool = MetricKind.imperial) -> String {
        if imperial {
            switch self {
            case .bodyMass, .leanBodyMass:
                return String(format: "%.1f lb", displayValue(value, imperial: true))
            case .height:
                let inches = Int(displayValue(value, imperial: true).rounded())
                return "\(inches / 12)\u{2032} \(inches % 12)\u{2033}"
            case .walkingSpeed:
                return String(format: "%.1f mph", displayValue(value, imperial: true))
            default:
                break
            }
        }
        switch self {
        case .restingHR: return "\(Int(value.rounded())) bpm"
        case .hrv: return "\(Int(value.rounded())) ms"
        case .respiratory: return String(format: "%.0f br/min", value)
        case .vo2Max: return String(format: "%.1f", value)
        case .sleep:
            return DS.duration(minutes: value * 60)
        case .bodyMass: return String(format: "%.1f kg", value)
        case .bodyFat: return String(format: "%.1f%%", value * 100)
        case .leanBodyMass: return String(format: "%.1f kg", value)
        case .bodyMassIndex: return String(format: "%.1f", value)
        case .height: return String(format: "%.0f cm", value * 100)
        case .steps: return "\(Int(value.rounded()).formatted())"
        case .activeEnergy, .basalEnergy: return "\(Int(value.rounded()).formatted()) kcal"
        case .exercise: return "\(Int(value.rounded())) min"
        case .flightsClimbed: return "\(Int(value.rounded()))"
        case .walkingSpeed: return String(format: "%.1f km/h", value * 3.6)
        case .walkingHeartRate: return "\(Int(value.rounded())) bpm"
    }
}
}
#endif

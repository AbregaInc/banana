#if BANANA_MODULE_WORKOUTS
import Foundation

struct FitnessSample: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case heartRate
        case energy
        case distance
        case accel
        case gyro
        case location
        case altitude
        case cadence
        case power
        case strideLength
        case verticalOscillation
        case groundContactTime
        case strokeCount
        case speed
        case orientation
        case stepCount
        case physicalEffort
        case effortScore
        case perfusionIndex
        case underwaterDepth
        case waterTemperature
        case barometricAltitude
        case strokeStyle
    }

    var t: TimeInterval
    var kind: Kind
    var v1: Double
    var v2: Double?
    var v3: Double?
}

struct FitnessSession: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var start: Date
    var end: Date?
    var activity: String

    var avgHeartRate: Double?
    var totalEnergy: Double?
    var totalDistance: Double?
    var poolLengthMeters: Double? = nil
    var laps: [FitnessLap] = []
    var outdoorConditions: OutdoorConditions? = nil
    var pauses: [FitnessPause] = []

    var samples: [FitnessSample]

    var duration: TimeInterval {
        (end ?? Date()) .timeIntervalSince(start)
    }
}

struct RoutePoint: Codable, Hashable, Sendable {
    var lat: Double
    var lon: Double
}

extension Array where Element == RoutePoint {
    static let placeRadiusMeters = 100.0

    var center: RoutePoint? {
        guard !isEmpty else { return nil }
        return RoutePoint(lat: map(\.lat).reduce(0, +) / Double(count), lon: map(\.lon).reduce(0, +) / Double(count))
    }

    var isOnePlace: Bool {
        guard count > 1, let center else { return false }
        let metersPerDegree = 111_320.0
        let lonScale = cos(center.lat * .pi / 180)
        return allSatisfy { point in
            let dy = (point.lat - center.lat) * metersPerDegree
            let dx = (point.lon - center.lon) * metersPerDegree * lonScale
            return (dx * dx + dy * dy).squareRoot() <= Self.placeRadiusMeters
        }
    }
}

extension FitnessSessionSummary {
    var stayedInOnePlace: Bool { route.isOnePlace }
}

struct HRPoint: Codable, Hashable, Sendable {
    var t: TimeInterval
    var bpm: Double
}

struct SpeedPoint: Codable, Hashable, Sendable {
    var t: TimeInterval
    var metersPerSecond: Double
}

struct WorkoutMetricPoint: Codable, Hashable, Sendable {
    var t: TimeInterval
    var value: Double
}

struct WorkoutInsights: Codable, Hashable, Sendable {
    var movingDuration: TimeInterval?
    var averageSpeed: Double?
    var maxSpeed: Double?
    var averageCadence: Double?
    var averagePower: Double?
    var elevationGain: Double?
    var elevationLoss: Double?
}

struct DistanceSplit: Codable, Hashable, Identifiable, Sendable {
    var number: Int
    var distanceMeters: Double
    var duration: TimeInterval
    var id: Int { number }
}

struct DistancePoint: Codable, Hashable, Sendable {
    var t: TimeInterval
    var meters: Double
}

struct OutdoorConditions: Codable, Hashable, Sendable {
    var temperatureF: Double
    var humidity: Double
    var condition: String
}

struct FitnessLap: Codable, Hashable, Identifiable, Sendable {
    var number: Int
    var duration: TimeInterval
    var id: Int { number }
}

struct FitnessSessionSummary: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var start: Date = .distantPast
    var end: Date?
    var activity: String = "Workout"
    var avgHeartRate: Double?
    var totalEnergy: Double?
    var totalDistance: Double?
    var sampleCount: Int = 0
    var signalCounts: [String: Int] = [:]
    var route: [RoutePoint] = []
    var heartRateSeries: [HRPoint] = []
    var speedSeries: [SpeedPoint] = []
    var elevationSeries: [WorkoutMetricPoint] = []
    var cadenceSeries: [WorkoutMetricPoint] = []
    var powerSeries: [WorkoutMetricPoint] = []
    var strideLengthSeries: [WorkoutMetricPoint] = []
    var verticalOscillationSeries: [WorkoutMetricPoint] = []
    var groundContactSeries: [WorkoutMetricPoint] = []
    var strokeSeries: [WorkoutMetricPoint] = []
    var derivedCadenceSeries: [WorkoutMetricPoint] = []
    var insights: WorkoutInsights?
    var distanceSplits: [DistanceSplit] = []
    var distanceSeries: [DistancePoint] = []
    var poolLengthMeters: Double?
    var laps: [FitnessLap] = []
    var outdoorConditions: OutdoorConditions?
    var edit: SessionEdit?
    var pauses: [FitnessPause] = []

    var duration: TimeInterval { (end ?? start).timeIntervalSince(start) }
    var activeDuration: TimeInterval { max(0, duration - WorkoutPauses.pausedSeconds(pauses)) }

    init(session: FitnessSession) {
        id = session.id; start = session.start; end = session.end; activity = session.activity
        avgHeartRate = session.avgHeartRate; totalEnergy = session.totalEnergy; totalDistance = session.totalDistance
        sampleCount = session.samples.count
        var counts: [String: Int] = [:]
        var locs: [RoutePoint] = []
        var heartRates: [HRPoint] = []
        for sample in session.samples {
            counts[sample.kind.rawValue, default: 0] += 1
            if sample.kind == .location {
                if let lon = sample.v2 { locs.append(RoutePoint(lat: sample.v1, lon: lon)) }
            } else if sample.kind == .heartRate {
                heartRates.append(HRPoint(t: sample.t, bpm: sample.v1))
            }
        }
        signalCounts = counts

        let step = max(1, locs.count / 40)
        route = locs.enumerated().compactMap { i, point in i % step == 0 ? point : nil }

        let hrStep = max(1, heartRates.count / 120)
        heartRateSeries = heartRates.enumerated().compactMap { i, point in i % hrStep == 0 ? point : nil }
        speedSeries = Self.speedSeries(from: session.samples)
        elevationSeries = Self.metricSeries(from: session.samples, kind: .altitude)
        cadenceSeries = Self.metricSeries(from: session.samples, kind: .cadence)
        powerSeries = Self.metricSeries(from: session.samples, kind: .power)
        strideLengthSeries = Self.metricSeries(from: session.samples, kind: .strideLength)
        verticalOscillationSeries = Self.metricSeries(from: session.samples, kind: .verticalOscillation)
        groundContactSeries = Self.metricSeries(from: session.samples, kind: .groundContactTime)
        strokeSeries = Self.metricSeries(from: session.samples, kind: .strokeCount)
        derivedCadenceSeries = Self.derivedCadenceSeries(from: session.samples)
        insights = Self.insights(speed: speedSeries, cadence: cadenceSeries, power: powerSeries,
                                 elevation: elevationSeries)
        distanceSplits = Self.distanceSplits(from: session.samples)
        distanceSeries = Self.distanceSeries(from: session.samples)
        poolLengthMeters = session.poolLengthMeters
        laps = session.laps
        outdoorConditions = session.outdoorConditions
        pauses = session.pauses
    }

    static func speedSeries(from samples: [FitnessSample]) -> [SpeedPoint] {
        let native = samples.compactMap { $0.kind == .speed && $0.v1 >= 0 ? SpeedPoint(t: $0.t, metersPerSecond: $0.v1) : nil }
        if native.count > 1 {
            let step = max(1, native.count / 120)
            return native.enumerated().compactMap { index, point in index % step == 0 ? point : nil }
        }
        let locations = samples.filter { $0.kind == .location && $0.v2 != nil }
        guard locations.count > 1 else { return [] }

        var speeds: [SpeedPoint] = []
        for (index, sample) in locations.enumerated() {
            if let speed = sample.v3, speed >= 0 {
                speeds.append(SpeedPoint(t: sample.t, metersPerSecond: speed))
            } else if index > 0 {
                let previous = locations[index - 1]
                guard let previousLon = previous.v2, let lon = sample.v2 else { continue }
                let elapsed = sample.t - previous.t
                guard elapsed > 0 else { continue }
                let distance = haversineMeters(lat1: previous.v1, lon1: previousLon,
                                               lat2: sample.v1, lon2: lon)
                speeds.append(SpeedPoint(t: sample.t, metersPerSecond: distance / elapsed))
            }
        }
        let step = max(1, speeds.count / 120)
        return speeds.enumerated().compactMap { index, point in index % step == 0 ? point : nil }
    }

    static func metricSeries(from samples: [FitnessSample], kind: FitnessSample.Kind) -> [WorkoutMetricPoint] {
        let values = samples.compactMap { $0.kind == kind && $0.v1.isFinite ? WorkoutMetricPoint(t: $0.t, value: $0.v1) : nil }
        let step = max(1, values.count / 120)
        return values.enumerated().compactMap { index, point in index % step == 0 ? point : nil }
    }

    static func matchedStepRatePoints(from samples: [FitnessSample]) -> [WorkoutMetricPoint] {
        let strides = samples
            .filter { $0.kind == .strideLength && $0.v1.isFinite }
            .sorted { $0.t < $1.t }
        guard !strides.isEmpty else { return [] }
        let speeds = samples
            .filter { $0.kind == .speed && $0.v1.isFinite && $0.v1 >= 0 }
            .sorted { $0.t < $1.t }
        guard !speeds.isEmpty else { return [] }

        var points: [WorkoutMetricPoint] = []
        points.reserveCapacity(strides.count)
        var speedIndex = 0
        for stride in strides {
            while speedIndex + 1 < speeds.count, speeds[speedIndex + 1].t <= stride.t {
                speedIndex += 1
            }
            guard speeds[speedIndex].t <= stride.t, stride.v1 > 0 else { continue }
            let cadence = speeds[speedIndex].v1 * 60 / stride.v1
            guard cadence.isFinite else { continue }
            points.append(WorkoutMetricPoint(t: stride.t, value: cadence))
        }
        return points
    }

    static func derivedCadenceSeries(from samples: [FitnessSample]) -> [WorkoutMetricPoint] {
        let points = matchedStepRatePoints(from: samples)
        let step = max(1, points.count / 120)
        return points.enumerated().compactMap { index, point in index % step == 0 ? point : nil }
    }

    static func insights(speed: [SpeedPoint], cadence: [WorkoutMetricPoint], power: [WorkoutMetricPoint],
                         elevation: [WorkoutMetricPoint]) -> WorkoutInsights? {
        func average(_ values: [Double]) -> Double? {
            guard !values.isEmpty else { return nil }
            return values.reduce(0, +) / Double(values.count)
        }
        let speeds = speed.map(\.metersPerSecond).filter { $0.isFinite && $0 >= 0 }
        var moving: TimeInterval = 0
        for pair in zip(speed, speed.dropFirst()) {
            if (pair.0.metersPerSecond + pair.1.metersPerSecond) / 2 >= 0.5 {
                moving += max(0, pair.1.t - pair.0.t)
            }
        }
        var gain = 0.0, loss = 0.0
        for pair in zip(elevation, elevation.dropFirst()) {
            let delta = pair.1.value - pair.0.value
            if delta >= 1.5 { gain += delta }
            else if delta <= -1.5 { loss -= delta }
        }
        let result = WorkoutInsights(
            movingDuration: moving > 0 ? moving : nil,
            averageSpeed: average(speeds), maxSpeed: speeds.max(),
            averageCadence: average(cadence.map(\.value).filter { $0 > 0 }),
            averagePower: average(power.map(\.value).filter { $0 > 0 }),
            elevationGain: gain > 0 ? gain : nil, elevationLoss: loss > 0 ? loss : nil)
        return result.movingDuration != nil || result.averageSpeed != nil || result.averageCadence != nil
            || result.averagePower != nil || result.elevationGain != nil ? result : nil
    }

    static func distanceSplits(from samples: [FitnessSample], interval: Double = 1_000) -> [DistanceSplit] {
        distanceSplits(from: samples.filter { $0.kind == .distance && $0.v1.isFinite }
            .map { DistancePoint(t: $0.t, meters: $0.v1) }, interval: interval)
    }

    static func distanceSeries(from samples: [FitnessSample]) -> [DistancePoint] {
        let points = samples.compactMap { $0.kind == .distance && $0.v1.isFinite ? DistancePoint(t: $0.t, meters: $0.v1) : nil }
        let step = max(1, points.count / 240)
        return points.enumerated().compactMap { index, point in index % step == 0 ? point : nil }
    }

    func distanceSplits(interval: Double) -> [DistanceSplit] {
        Self.distanceSplits(from: distanceSeries, interval: interval)
    }

    static func distanceSplits(from distance: [DistancePoint], interval: Double) -> [DistanceSplit] {
        guard distance.count > 1, interval > 0 else { return [] }
        var result: [DistanceSplit] = []
        var prior = distance[0]
        var next = interval
        var lastCrossing: TimeInterval = 0
        for current in distance.dropFirst() {
            guard current.meters >= prior.meters else { prior = current; continue }
            while current.meters >= next {
                let delta = current.meters - prior.meters
                let fraction = delta > 0 ? (next - prior.meters) / delta : 1
                let crossing = prior.t + (current.t - prior.t) * min(1, max(0, fraction))
                result.append(DistanceSplit(number: result.count + 1, distanceMeters: next,
                                            duration: max(0, crossing - lastCrossing)))
                lastCrossing = crossing
                next += interval
            }
            prior = current
        }
        return result
    }

    private static func haversineMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let radians = Double.pi / 180
        let dLat = (lat2 - lat1) * radians
        let dLon = (lon2 - lon1) * radians
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1 * radians) * cos(lat2 * radians) * sin(dLon / 2) * sin(dLon / 2)
        return 6_371_000 * 2 * atan2(sqrt(a), sqrt(1 - a))
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decodeIfPresent(Date.self, forKey: .end)
        activity = try c.decodeIfPresent(String.self, forKey: .activity) ?? "Workout"
        avgHeartRate = try c.decodeIfPresent(Double.self, forKey: .avgHeartRate)
        totalEnergy = try c.decodeIfPresent(Double.self, forKey: .totalEnergy)
        totalDistance = try c.decodeIfPresent(Double.self, forKey: .totalDistance)
        sampleCount = try c.decodeIfPresent(Int.self, forKey: .sampleCount) ?? 0
        signalCounts = try c.decodeIfPresent(LossyDictionary<Int>.self, forKey: .signalCounts)?.elements ?? [:]

        func points<T: Decodable & Sendable>(_ key: CodingKeys) throws -> [T] {
            try c.decodeIfPresent(LossyArray<T>.self, forKey: key)?.elements ?? []
        }
        route = try points(.route)
        heartRateSeries = try points(.heartRateSeries)
        speedSeries = try points(.speedSeries)
        elevationSeries = try points(.elevationSeries)
        cadenceSeries = try points(.cadenceSeries)
        powerSeries = try points(.powerSeries)
        strideLengthSeries = try points(.strideLengthSeries)
        verticalOscillationSeries = try points(.verticalOscillationSeries)
        groundContactSeries = try points(.groundContactSeries)
        strokeSeries = try points(.strokeSeries)
        derivedCadenceSeries = try points(.derivedCadenceSeries)
        insights = try c.decodeIfPresent(FailableDecodable<WorkoutInsights>.self, forKey: .insights)?.value
        distanceSplits = try points(.distanceSplits)
        distanceSeries = try points(.distanceSeries)
        poolLengthMeters = try c.decodeIfPresent(Double.self, forKey: .poolLengthMeters)
        laps = try points(.laps)
        outdoorConditions = try c.decodeIfPresent(FailableDecodable<OutdoorConditions>.self, forKey: .outdoorConditions)?.value
        edit = try c.decodeIfPresent(FailableDecodable<SessionEdit>.self, forKey: .edit)?.value
        pauses = try points(.pauses)
    }
}

struct SessionEdit: Codable, Hashable, Sendable {
    var originalStart: Date
    var originalEnd: Date?
    var originalSampleCount: Int
    var originalPoolLength: Double?
    var editedAt: Date

    init(original: FitnessSessionSummary, at now: Date) {
        originalStart = original.start
        originalEnd = original.end
        originalSampleCount = original.sampleCount
        originalPoolLength = original.poolLengthMeters
        editedAt = now
    }

    func describes(_ summary: FitnessSessionSummary) -> Bool {
        abs(summary.start.timeIntervalSince(originalStart)) < 1
            && abs((summary.end ?? summary.start).timeIntervalSince(originalEnd ?? originalStart)) < 1
            && summary.sampleCount == originalSampleCount
            && summary.poolLengthMeters == originalPoolLength
    }
}

extension FitnessSessionSummary {
    static let earliestPlausibleStart = Date(timeIntervalSince1970: 1_262_304_000)

    var hasPlausibleStart: Bool { start >= Self.earliestPlausibleStart }
}

struct FitnessIndexSnapshot: Sendable {
    var summaries: [FitnessSessionSummary] = []
    var droppedCount = 0
    var rejectedImplausibleIDs: [UUID] = []
}

extension FitnessIndexSnapshot: Decodable {
    init(from decoder: Decoder) throws {
        let lossy = try LossyArray<FitnessSessionSummary>(from: decoder)
        droppedCount = lossy.droppedCount
        var plausible: [FitnessSessionSummary] = []
        plausible.reserveCapacity(lossy.elements.count)
        for summary in lossy.elements {
            if summary.hasPlausibleStart {
                plausible.append(summary)
            } else {
                rejectedImplausibleIDs.append(summary.id)
            }
        }
        summaries = plausible
    }
}

typealias FitnessIndexLoadResult = SnapshotLoadResult<FitnessIndexSnapshot>

enum FitnessIndexLoader {
    static func load(from url: URL, now: Date = Date()) -> FitnessIndexLoadResult {
        SnapshotLoader.load(from: url, as: FitnessIndexSnapshot.self, now: now)
    }
}

extension FitnessSample.Kind {
    var code: UInt8 {
        switch self {
        case .heartRate: return 0; case .energy: return 1; case .distance: return 2
        case .accel: return 3; case .gyro: return 4; case .location: return 5
        case .altitude: return 6; case .cadence: return 7; case .power: return 8
        case .strideLength: return 9; case .verticalOscillation: return 10
        case .groundContactTime: return 11; case .strokeCount: return 12
        case .speed: return 13; case .orientation: return 14
        case .stepCount: return 15; case .physicalEffort: return 16
        case .effortScore: return 17; case .perfusionIndex: return 18
        case .underwaterDepth: return 19; case .waterTemperature: return 20
        case .barometricAltitude: return 21; case .strokeStyle: return 22
        }
    }
    init?(code: UInt8) {
        switch code {
        case 0: self = .heartRate; case 1: self = .energy; case 2: self = .distance
        case 3: self = .accel; case 4: self = .gyro; case 5: self = .location
        case 6: self = .altitude; case 7: self = .cadence; case 8: self = .power
        case 9: self = .strideLength; case 10: self = .verticalOscillation
        case 11: self = .groundContactTime; case 12: self = .strokeCount
        case 13: self = .speed; case 14: self = .orientation
        case 15: self = .stepCount; case 16: self = .physicalEffort
        case 17: self = .effortScore; case 18: self = .perfusionIndex
        case 19: self = .underwaterDepth; case 20: self = .waterTemperature
        case 21: self = .barometricAltitude; case 22: self = .strokeStyle
        default: return nil
        }
    }
}

extension FitnessSample {
    static let recordSize = 33

    static func encodeBinary(_ samples: [FitnessSample]) -> Data {
        var data = Data(capacity: samples.count * recordSize)
        for sample in samples { appendBinary(sample, to: &data) }
        return data
    }

    static func appendBinary(_ sample: FitnessSample, to data: inout Data) {
        data.append(sample.kind.code)
        appendBits(&data, sample.t)
        appendBits(&data, sample.v1)
        appendBits(&data, sample.v2 ?? .nan)
        appendBits(&data, sample.v3 ?? .nan)
    }

    static func decodeBinary(_ data: Data, kinds: Set<Kind>? = nil) -> [FitnessSample] {
        let count = data.count / recordSize
        var out: [FitnessSample] = []
        out.reserveCapacity(kinds == nil ? count : 0)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for r in 0..<count {
                let base = r * recordSize
                guard let kind = Kind(code: raw.load(fromByteOffset: base, as: UInt8.self)) else { continue }
                if let kinds, !kinds.contains(kind) { continue }
                let t = Double(bitPattern: raw.loadUnaligned(fromByteOffset: base + 1, as: UInt64.self))
                let v1 = Double(bitPattern: raw.loadUnaligned(fromByteOffset: base + 9, as: UInt64.self))
                let v2 = Double(bitPattern: raw.loadUnaligned(fromByteOffset: base + 17, as: UInt64.self))
                let v3 = Double(bitPattern: raw.loadUnaligned(fromByteOffset: base + 25, as: UInt64.self))
                out.append(FitnessSample(t: t, kind: kind, v1: v1,
                                         v2: v2.isNaN ? nil : v2, v3: v3.isNaN ? nil : v3))
            }
        }
        return out
    }

    private static func appendBits(_ data: inout Data, _ value: Double) {
        var bits = value.bitPattern
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
    }
}

extension Array where Element == Float {
    var packedData: Data {
        withUnsafeBufferPointer { Data(buffer: $0) }
    }

    init?(packedData data: Data) {
        guard data.count % MemoryLayout<Float>.stride == 0 else { return nil }
        let n = data.count / MemoryLayout<Float>.stride
        self = [Float](unsafeUninitializedCapacity: n) { buffer, initializedCount in
            data.withUnsafeBytes { raw in
                if let base = raw.baseAddress, n > 0 {
                    memcpy(buffer.baseAddress!, base, n * MemoryLayout<Float>.stride)
                }
            }
            initializedCount = n
        }
    }
}

extension FitnessSample {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        t = try c.decodeIfPresent(TimeInterval.self, forKey: .t) ?? 0
        kind = try c.decode(Kind.self, forKey: .kind)
        v1 = try c.decodeIfPresent(Double.self, forKey: .v1) ?? 0
        v2 = try c.decodeIfPresent(Double.self, forKey: .v2)
        v3 = try c.decodeIfPresent(Double.self, forKey: .v3)
    }
}

extension FitnessSession {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        start = try c.decodeIfPresent(Date.self, forKey: .start) ?? Date(timeIntervalSince1970: 0)
        end = try c.decodeIfPresent(Date.self, forKey: .end)
        activity = try c.decodeIfPresent(String.self, forKey: .activity) ?? "Workout"
        avgHeartRate = try c.decodeIfPresent(Double.self, forKey: .avgHeartRate)
        totalEnergy = try c.decodeIfPresent(Double.self, forKey: .totalEnergy)
        totalDistance = try c.decodeIfPresent(Double.self, forKey: .totalDistance)
        samples = try c.decodeIfPresent([FitnessSample].self, forKey: .samples) ?? []
    }
}

struct NightMotionReport: Codable, Sendable {
    struct Minute: Codable, Hashable, Sendable {
        var start: Date
        var steps: Int
    }

    struct Span: Codable, Hashable, Sendable {
        var start: Date
        var end: Date
    }

    struct Window: Codable, Hashable, Sendable {
        var start: Date
        var end: Date
        var minutes: [Minute]
        var walking: [Span]
    }

    var windows: [Window]
    var probe: Window?
    var generated: Date
}

enum FitnessSpaceChanges {
    static func adopting(_ incoming: [FitnessSessionSummary], into list: [FitnessSessionSummary]) -> [FitnessSessionSummary] {
        var next = list
        for summary in incoming {
            if let index = next.firstIndex(where: { $0.id == summary.id }) { next[index] = summary } else { next.append(summary) }
        }
        next.sort { $0.start > $1.start }
        return next
    }

    static func apply(_ change: ([FitnessSessionSummary]) -> [FitnessSessionSummary],
                      summaries: inout [FitnessSessionSummary], working: inout [FitnessSessionSummary]?,
                      batchOpen: Bool) -> Bool {
        if batchOpen {
            let base = working ?? summaries
            let next = change(base)
            guard next != base else { return false }
            working = next
            return true
        }
        let next = change(summaries)
        guard next != summaries else { return false }
        summaries = next
        return true
    }
}
#endif

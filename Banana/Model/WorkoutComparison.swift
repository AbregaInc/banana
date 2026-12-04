#if BANANA_MODULE_WORKOUTS
import SwiftUI

struct WorkoutComparison: Identifiable {
    let title: String
    let now: String
    let usual: String
    let deltaPercent: Int
    let tone: Color
    var id: String { title }
}

enum WorkoutComparisons {
    static func compute(subject: WorkoutReviewSubject, peers: [WorkoutReviewSubject],
                         distanceUnit: DistanceUnit, usesPace: Bool) -> [WorkoutComparison] {
        guard !peers.isEmpty else { return [] }
        var out: [WorkoutComparison] = []
        func percent(_ now: Double, _ usual: Double) -> Int {
            usual > 0 ? Int(((now - usual) / usual * 100).rounded()) : 0
        }

        let durations = peers.map(\.duration).filter { $0 > 0 }
        if !durations.isEmpty, subject.duration > 0 {
            let usual = durations.reduce(0, +) / Double(durations.count)
            out.append(WorkoutComparison(title: "Duration", now: durationText(subject.duration), usual: durationText(usual),
                                          deltaPercent: percent(subject.duration, usual), tone: WorkoutPalette.neutral))
        }

        let distances = peers.compactMap(\.distanceMeters)
        if !distances.isEmpty, let d = subject.distanceMeters {
            let usual = distances.reduce(0, +) / Double(distances.count)
            out.append(WorkoutComparison(title: "Distance", now: distanceUnit.format(meters: d),
                                          usual: distanceUnit.format(meters: usual),
                                          deltaPercent: percent(d, usual), tone: WorkoutPalette.neutral))
        }

        let paced = peers.filter { ($0.distanceMeters ?? 0) > 0 && $0.duration > 0 }
        if !paced.isEmpty, let d = subject.distanceMeters, subject.duration > 0 {
            let totalMeters = paced.compactMap(\.distanceMeters).reduce(0, +)
            let totalSeconds = paced.map(\.duration).reduce(0, +)
            let usualSecondsPerMeter = totalSeconds / totalMeters
            let nowSecondsPerMeter = subject.duration / d
            let delta = percent(nowSecondsPerMeter, usualSecondsPerMeter)
            let tone: Color = delta < 0 ? WorkoutPalette.good : (delta > 0 ? WorkoutPalette.bad : WorkoutPalette.neutral)
            if usesPace {
                out.append(WorkoutComparison(title: "Pace", now: paceText(distance: d, seconds: subject.duration, unit: distanceUnit),
                                              usual: paceText(distance: totalMeters, seconds: totalSeconds, unit: distanceUnit),
                                              deltaPercent: delta, tone: tone))
            } else {
                out.append(WorkoutComparison(title: "Speed", now: speedText(distance: d, seconds: subject.duration, unit: distanceUnit),
                                              usual: speedText(distance: totalMeters, seconds: totalSeconds, unit: distanceUnit),
                                              deltaPercent: -delta, tone: tone))
            }
        }

        let rates = peers.compactMap(\.avgHeartRate)
        if !rates.isEmpty, let hr = subject.avgHeartRate {
            let usual = rates.reduce(0, +) / Double(rates.count)
            out.append(WorkoutComparison(title: "Avg heart rate", now: "\(Int(hr)) bpm", usual: "\(Int(usual)) bpm",
                                          deltaPercent: percent(hr, usual), tone: WorkoutPalette.neutral))
        }

        return out
    }

    static func durationText(_ s: TimeInterval) -> String {
        let h = Int(s) / 3600, m = (Int(s) % 3600) / 60, sec = Int(s) % 60
        if h > 0 { return "\(h):\(String(format: "%02d", m)):\(String(format: "%02d", sec))" }
        return "\(m):\(String(format: "%02d", sec))"
    }

    static func paceText(distance: Double, seconds: TimeInterval, unit: DistanceUnit) -> String {
        let divisor = unit == .miles ? 1609.344 : 1000
        let units = distance / divisor
        guard units > 0.01 else { return "—" }
        let pace = seconds / units
        let suffix = unit == .miles ? "/mi" : "/km"
        return "\(Int(pace) / 60):\(String(format: "%02d", Int(pace) % 60)) \(suffix)"
    }

    static func speedText(distance: Double, seconds: TimeInterval, unit: DistanceUnit) -> String {
        guard seconds > 0 else { return "—" }
        let mps = distance / seconds
        let value = mps * (unit == .miles ? 2.236936 : 3.6)
        return String(format: "%.1f %@", value, unit == .miles ? "mph" : "km/h")
    }
}

struct SWOLFRow: Identifiable {
    let lapNumber: Int
    let duration: TimeInterval
    let strokes: Int?
    var swolf: Int? { strokes.map { $0 + Int(duration.rounded()) } }
    var id: Int { lapNumber }
}

enum WorkoutSplits {
    static func interval(for unit: DistanceUnit) -> Double { unit == .miles ? 1_609.344 : 1_000 }

    static func distanceSplits(for summary: FitnessSessionSummary, unit: DistanceUnit) -> [DistanceSplit] {
        if summary.distanceSeries.count > 1 {
            return summary.distanceSplits(interval: interval(for: unit))
        }
        return unit == .kilometers ? summary.distanceSplits : []
    }

    static func label(_ split: DistanceSplit, unit: DistanceUnit) -> String {
        "\(unit == .miles ? "Mile" : "Kilometer") \(split.number)"
    }

    static func finalPartial(for summary: FitnessSessionSummary, unit: DistanceUnit)
        -> (meters: Double, duration: TimeInterval)? {
        guard summary.distanceSeries.count > 1, let last = summary.distanceSeries.last else { return nil }
        let whole = distanceSplits(for: summary, unit: unit)
        let meters = last.meters - Double(whole.count) * interval(for: unit)
        let duration = last.t - whole.reduce(0) { $0 + $1.duration }
        guard meters >= 50, duration > 0 else { return nil }
        return (meters, duration)
    }

    private static let boundaryDriftTolerance: TimeInterval = 2.0

    static func swolfRows(laps: [FitnessLap], strokeSeries: [WorkoutMetricPoint]) -> [SWOLFRow] {
        guard !laps.isEmpty else { return [] }
        let sorted = strokeSeries.sorted { $0.t < $1.t }

        if sorted.count == laps.count {
            var rows: [SWOLFRow] = []
            var previous: Double = 0
            for (index, lap) in laps.enumerated() {
                let value = sorted[index].value
                let strokes: Int? = value >= previous ? Int((value - previous).rounded()) : nil
                rows.append(SWOLFRow(lapNumber: lap.number, duration: lap.duration, strokes: strokes))
                previous = value
            }
            return rows
        }

        var rows: [SWOLFRow] = []
        var sampleIndex = 0
        var boundary: TimeInterval = 0
        var priorMark: Double? = 0
        for lap in laps {
            let end = boundary + lap.duration
            boundary = end

            var mark: Double?
            while sampleIndex < sorted.count, sorted[sampleIndex].t <= end + boundaryDriftTolerance {
                mark = sorted[sampleIndex].value
                sampleIndex += 1
            }

            var strokes: Int?
            if let mark, let base = priorMark, mark >= base {
                strokes = Int((mark - base).rounded())
            }
            priorMark = mark
            rows.append(SWOLFRow(lapNumber: lap.number, duration: lap.duration, strokes: strokes))
        }
        return rows
    }

    static func fastestIndex<D>(_ items: [D], duration: (D) -> TimeInterval) -> Int? {
        guard !items.isEmpty else { return nil }
        var bestIndex = 0
        var bestDuration = duration(items[0])
        for index in items.indices.dropFirst() {
            let d = duration(items[index])
            if d < bestDuration { bestDuration = d; bestIndex = index }
        }
        return bestIndex
    }
}
#endif

#if BANANA_MODULE_WORKOUTS
import Foundation

enum HeartRateZones {
    static let lowerBounds: [Double] = [0.5, 0.6, 0.7, 0.8, 0.9]
    static let names = ["Easy", "Aerobic", "Tempo", "Threshold", "Max"]
    static let floorMax: Double = 170

    static func estimatedMax(peaks: [Double]) -> Double {
        max(floorMax, peaks.filter { $0.isFinite && $0 < 230 }.max() ?? 0)
    }

    static func zone(of bpm: Double, max maxHR: Double) -> Int {
        let share = bpm / maxHR
        return lowerBounds.lastIndex(where: { share >= $0 }) ?? 0
    }

    static func ranges(max maxHR: Double) -> [(lower: Int, upper: Int?)] {
        lowerBounds.enumerated().map { index, share in
            let lower = Int((share * maxHR).rounded())
            let upper = index + 1 < lowerBounds.count ? Int((lowerBounds[index + 1] * maxHR).rounded()) - 1 : nil
            return (lower, upper)
        }
    }

    static func timeInZones(_ samples: [HRPoint], max maxHR: Double, maxGap: TimeInterval = 30) -> [TimeInterval] {
        var totals = [TimeInterval](repeating: 0, count: lowerBounds.count)
        let sorted = samples.sorted { $0.t < $1.t }
        for (current, next) in zip(sorted, sorted.dropFirst()) {
            let dt = min(maxGap, max(0, next.t - current.t))
            totals[zone(of: current.bpm, max: maxHR)] += dt
        }
        return totals
    }
}
#endif

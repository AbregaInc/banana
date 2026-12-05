#if BANANA_MODULE_PODCASTS
import Foundation

enum PlaybackSpeeds {
    static let options: [Double] = [0.8, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]

    static let watchRange: ClosedRange<Double> = 0.5...2.0
    static let watchOptions: [Double] = options.filter(watchRange.contains)

    static func onWatch(_ speed: Double) -> Double {
        min(max(speed, watchRange.lowerBound), watchRange.upperBound)
    }

    static func next(after speed: Double, in options: [Double] = options) -> Double {
        options.first { $0 > speed + 0.001 } ?? options.first ?? 1
    }

    static func label(_ speed: Double) -> String {
        let text = speed == speed.rounded() ? String(Int(speed))
            : String(format: (speed * 10).rounded() == speed * 10 ? "%.1f" : "%.2f", speed)
        return text + "\u{00D7}"
    }

    static func wallClock(from now: TimeInterval, to target: TimeInterval, rate: Double) -> TimeInterval? {
        guard target > now, rate > 0 else { return nil }
        return (target - now) / rate
    }

    static func nonDefault(_ speeds: [(title: String, speed: Double)]) -> [String: Double] {
        var result: [String: Double] = [:]
        for (title, speed) in speeds where abs(speed - 1) > 0.001 && !title.isEmpty { result[title] = speed }
        return result
    }
}
#endif

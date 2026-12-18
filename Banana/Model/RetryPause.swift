import Foundation

enum RetryPause {
    static let first: TimeInterval = 5
    static let cap: TimeInterval = 300
    static let heldCap: TimeInterval = 1_800

    static func delay(streak: Int, hint: TimeInterval? = nil, jitter: Double = 1,
                      cap: TimeInterval = RetryPause.cap) -> TimeInterval {
        let steps = max(0, min(streak, 32) - 1)
        let base = min(cap, first * pow(2, Double(steps)))
        let wait = min(cap, max(base, hint.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0))
        return min(wait * max(1, jitter), cap * 1.25)
    }

    static func jitter() -> Double { Double.random(in: 1...1.25) }
}

struct OperationBackoff: Sendable, Equatable {
    private(set) var streak = 0
    private(set) var until: Date = .distantPast

    func remaining(at now: Date) -> TimeInterval? {
        until > now ? until.timeIntervalSince(now) : nil
    }

    mutating func refused(at now: Date, jitter: Double = 1) {
        streak += 1
        until = now.addingTimeInterval(RetryPause.delay(streak: streak, jitter: jitter))
    }

    mutating func accepted() { streak = 0; until = .distantPast }
}

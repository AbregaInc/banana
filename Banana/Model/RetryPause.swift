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

struct ProviderOperationBackoff: Sendable {
    enum Queue: String, Sendable { case mail, calendar }

    private struct Refusal: Decodable {
        struct Detail: Decodable { let scope: String }
        let error: Detail
    }

    private var shared = OperationBackoff()
    private var queues: [Queue: OperationBackoff] = [:]

    func hasRefusal(for queue: Queue) -> Bool {
        shared.streak > 0 || (queues[queue]?.streak ?? 0) > 0
    }

    func remaining(for queue: Queue, at now: Date) -> TimeInterval? {
        [shared.remaining(at: now), queues[queue]?.remaining(at: now)].compactMap { $0 }.max()
    }

    mutating func record(_ status: Int, response: Data, for queue: Queue, at now: Date, jitter: Double = 1) {
        if status == 429 {
            let scope = (try? JSONDecoder().decode(Refusal.self, from: response))?.error.scope
            if scope == "operation_queue" {
                queues[queue, default: OperationBackoff()].refused(at: now, jitter: jitter)
            } else {
                shared.refused(at: now, jitter: jitter)
            }
        } else if (200..<300).contains(status) {
            queues[queue] = nil
            shared.accepted()
        }
    }
}

#if !BANANA_PUBLIC
import Foundation

struct SystemMailClock: MailClock {

    init() {}

    var now: Date { Date() }

    func sleep(until deadline: Date) async throws {
        while true {
            try Task.checkCancellation()
            let remaining = deadline.timeIntervalSince(now)
            if remaining <= 0 { return }
            try await Task.sleep(for: .seconds(remaining), clock: ContinuousClock())
        }
    }
}

final class ManualMailClock: MailClock, @unchecked Sendable {

    private final class Sleeper {
        let deadline: Date
        let order: Int
        var continuation: CheckedContinuation<Void, Error>?
        var cancelled = false
        var resumed = false
        init(deadline: Date, order: Int) { self.deadline = deadline; self.order = order }
    }

    private let lock = NSLock()
    private var current: Date
    private var sleepers: [Sleeper] = []
    private var began = 0
    private var watchers: [(count: Int, resume: CheckedContinuation<Void, Never>)] = []

    init(start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        current = start
    }

    var now: Date {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    var pendingSleeps: [Date] {
        lock.lock(); defer { lock.unlock() }
        return sleepers.sorted(by: Self.earlierFirst).map(\.deadline)
    }

    func sleep(until deadline: Date) async throws {
        let sleeper = Sleeper(deadline: deadline, order: nextOrder())
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if sleeper.cancelled {
                    sleeper.resumed = true
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if deadline <= current {
                    sleeper.resumed = true
                    lock.unlock()
                    continuation.resume()
                } else {
                    sleeper.continuation = continuation
                    sleepers.append(sleeper)
                    let ready = takeReadyWatchers()
                    lock.unlock()
                    ready.forEach { $0.resume() }
                }
            }
        } onCancel: {
            lock.lock()
            sleeper.cancelled = true
            var wake: CheckedContinuation<Void, Error>?
            if !sleeper.resumed, let continuation = sleeper.continuation {
                sleeper.resumed = true
                sleepers.removeAll { $0 === sleeper }
                wake = continuation
            }
            lock.unlock()
            wake?.resume(throwing: CancellationError())
        }
    }

    @discardableResult
    func advance(by interval: TimeInterval) -> [Date] {
        lock.lock()
        current = current.addingTimeInterval(interval)
        let due = sleepers.filter { $0.deadline <= current }.sorted(by: Self.earlierFirst)
        sleepers.removeAll { sleeper in due.contains { $0 === sleeper } }
        for sleeper in due { sleeper.resumed = true }
        lock.unlock()
        for sleeper in due { sleeper.continuation?.resume() }
        return due.map(\.deadline)
    }

    func untilSleeping(atLeast count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if sleepers.count >= count {
                lock.unlock()
                continuation.resume()
            } else {
                watchers.append((count, continuation))
                lock.unlock()
            }
        }
    }

    private func nextOrder() -> Int {
        lock.lock(); defer { lock.unlock() }
        began += 1
        return began
    }

    private func takeReadyWatchers() -> [CheckedContinuation<Void, Never>] {
        let ready = watchers.filter { sleepers.count >= $0.count }
        watchers.removeAll { watcher in sleepers.count >= watcher.count }
        return ready.map(\.resume)
    }

    private static func earlierFirst(_ a: Sleeper, _ b: Sleeper) -> Bool {
        a.deadline != b.deadline ? a.deadline < b.deadline : a.order < b.order
    }
}

#endif

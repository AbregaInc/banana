import Foundation

@MainActor
final class UploadRetry {
    typealias Attempt = @MainActor () async -> Bool
    typealias Sleep = @Sendable (TimeInterval) async -> Void

    private let attempt: Attempt
    private let delay: (Int) -> TimeInterval
    private let sleep: Sleep
    private var running: Task<Void, Never>?
    private var waiting: Task<Void, Never>?
    private var again = false
    private(set) var failures = 0
    private(set) var nextWait: TimeInterval?

    init(delay: @escaping (Int) -> TimeInterval = { RetryPause.delay(streak: $0, jitter: RetryPause.jitter()) },
         sleep: @escaping Sleep = { try? await Task.sleep(for: .seconds($0)) },
         attempt: @escaping Attempt) {
        self.delay = delay
        self.sleep = sleep
        self.attempt = attempt
    }

    var isIdle: Bool { running == nil && waiting == nil }

    func now() {
        waiting?.cancel()
        waiting = nil
        nextWait = nil
        guard running == nil else { again = true; return }
        running = Task { [weak self] in
            guard let self else { return }
            var finished = await self.attempt()
            while self.again {
                self.again = false
                finished = await self.attempt()
            }
            self.running = nil
            if finished {
                self.failures = 0
            } else {
                self.failures += 1
                self.later()
            }
        }
    }

    func stop() {
        waiting?.cancel()
        waiting = nil
        nextWait = nil
        failures = 0
    }

    func settled() async {
        while let task = running ?? waiting { await task.value }
    }

    private func later() {
        let wait = delay(failures)
        nextWait = wait
        let sleep = sleep
        waiting = Task { [weak self] in
            await sleep(wait)
            guard !Task.isCancelled, let self else { return }
            self.waiting = nil
            self.now()
        }
    }
}

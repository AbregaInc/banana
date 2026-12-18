import Foundation

@MainActor
final class ProblemReportRetry {
    private let every: Duration
    private let isActive: @MainActor () -> Bool
    private let waiting: @Sendable () async -> Bool
    private let flush: @MainActor (_ promptly: Bool) -> Void
    private var online: Bool?
    private var ticking: Task<Void, Never>?

    init(every: Duration = .seconds(30), isActive: @escaping @MainActor () -> Bool,
         waiting: @escaping @Sendable () async -> Bool, flush: @escaping @MainActor (_ promptly: Bool) -> Void) {
        self.every = every
        self.isActive = isActive
        self.waiting = waiting
        self.flush = flush
    }

    var isTicking: Bool { ticking != nil }

    func cameForward() {
        flush(true)
        keepTrying()
    }

    func network(satisfied: Bool) {
        defer { online = satisfied }
        guard satisfied, online == false else { return }
        flush(true)
        keepTrying()
    }

    func keepTrying() {
        guard ticking == nil, isActive() else { return }
        ticking = Task { [weak self] in
            while let every = self?.every {
                try? await Task.sleep(for: every)
                guard let self, !Task.isCancelled, isActive(), await waiting() else { break }
                flush(false)
            }
            self?.ticking = nil
        }
    }
}

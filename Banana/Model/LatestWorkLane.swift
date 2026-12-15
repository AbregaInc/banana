import Foundation

@MainActor
final class LatestWorkLane<Work> {
    private let run: (Work) async -> Void
    private let superseded: (Work) -> Void
    private var waiting: Work?
    private var runner: Task<Void, Never>?

    init(run: @escaping (Work) async -> Void, superseded: @escaping (Work) -> Void = { _ in }) {
        self.run = run
        self.superseded = superseded
    }

    var isBusy: Bool { runner != nil }

    func submit(_ work: Work) {
        if let waiting { superseded(waiting) }
        waiting = work
        guard runner == nil else { return }
        runner = Task { @MainActor in
            while let next = waiting {
                waiting = nil
                await run(next)
            }
            runner = nil
        }
    }

    func idle() async {
        while let runner { await runner.value }
    }
}

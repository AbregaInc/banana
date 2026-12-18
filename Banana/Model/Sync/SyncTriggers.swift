import Combine
import Foundation

enum SyncTriggers {
    static func whenNetworkReturns<Online: Publisher>(_ online: Online, run: @escaping () -> Void) -> AnyCancellable
    where Online.Output == Bool, Online.Failure == Never {
        online.removeDuplicates().dropFirst().filter { $0 }.sink { _ in run() }
    }

    @MainActor
    static func finish(within limit: Duration, _ work: @escaping @MainActor () async -> Void) async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            let once = FirstAnswer(done)
            let timer = Task { @MainActor in
                try? await Task.sleep(for: limit)
                once.answer(false)
            }
            Task { @MainActor in
                await work()
                timer.cancel()
                once.answer(true)
            }
        }
    }
}

@MainActor
private final class FirstAnswer {
    private var done: CheckedContinuation<Bool, Never>?
    init(_ done: CheckedContinuation<Bool, Never>) { self.done = done }

    func answer(_ value: Bool) {
        done?.resume(returning: value)
        done = nil
    }
}

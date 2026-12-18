import Foundation

@MainActor
final class SharedRead {
    private var current: Task<Void, Never>?
    private var generation: UInt64 = 0

    var isReading: Bool { current != nil }

    func run(after prepare: () async -> Void, if needed: () -> Bool, _ read: @escaping @MainActor () async -> Void) async {
        await settle()
        await prepare()
        await settle()
        guard needed() else { return }
        generation &+= 1
        let mine = generation
        let task = Task { @MainActor [weak self] in
            await read()
            guard let self, self.generation == mine else { return }
            self.current = nil
        }
        current = task
        await task.value
    }

    private func settle() async {
        while let running = current {
            await running.value
        }
    }
}

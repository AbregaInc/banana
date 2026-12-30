#if BANANA_MODULE_FOOD
import Foundation
import os

final class WellnessPersistenceCoordinator: @unchecked Sendable {
    typealias SnapshotWriter = @Sendable (WellnessSnapshot, URL) throws -> Void
    typealias StagedCommitter = @Sendable (URL, URL) throws -> Void

    private struct PendingSave {
        let revision: UInt64
        let snapshot: WellnessSnapshot
    }

    private struct State {
        var pending: PendingSave?
        var drainScheduled = false
        var activeOperations = 0
        var lastWrittenRevision: UInt64 = 0
        var flushWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let fileURL: URL
    private let queue: DispatchQueue
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let writeSnapshot: SnapshotWriter
    private let commitStagedFile: StagedCommitter

    init(
        fileURL: URL,
        qos: DispatchQoS = .userInitiated,
        writeSnapshot: @escaping SnapshotWriter = { snapshot, url in
            let data = try JSONEncoder().encode(snapshot)
            try HealthFileProtection.write(data, to: url)
        },
        commitStagedFile: @escaping StagedCommitter = { staged, url in
            try HealthFileProtection.replace(staged, destination: url)
        }
    ) {
        self.fileURL = fileURL
        self.queue = DispatchQueue(label: "com.boris.banana.wellness.persistence", qos: qos)
        self.writeSnapshot = writeSnapshot
        self.commitStagedFile = commitStagedFile
    }

    func scheduleSave(_ snapshot: WellnessSnapshot, revision: UInt64) {
        let shouldStartDrain = state.withLock { state -> Bool in
            if revision <= state.lastWrittenRevision { return false }
            if let existing = state.pending, revision <= existing.revision { return false }
            state.pending = PendingSave(revision: revision, snapshot: snapshot)
            guard !state.drainScheduled else { return false }
            state.drainScheduled = true
            state.activeOperations += 1
            return true
        }
        guard shouldStartDrain else { return }
        queue.async { [self] in
            self.drainPending()
        }
    }

    func writeDurable(_ snapshot: WellnessSnapshot, revision: UInt64) async throws {
        try await runDurable(revision: revision) {
            try self.writeSnapshot(snapshot, self.fileURL)
        }
    }

    func commitStaged(_ stagedURL: URL, revision: UInt64) async throws {
        try await runDurable(revision: revision) {
            try self.commitStagedFile(stagedURL, self.fileURL)
        }
    }

    func flush() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeImmediately = state.withLock { state -> Bool in
                if state.activeOperations == 0, state.pending == nil {
                    return true
                }
                state.flushWaiters.append(continuation)
                return false
            }
            if resumeImmediately {
                continuation.resume()
            }
        }
    }

    private func runDurable(revision: UInt64, operation: @escaping @Sendable () throws -> Void) async throws {
        state.withLock { $0.activeOperations += 1 }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                let result: Result<Void, Error>
                let alreadySuperseded = state.withLock { revision <= $0.lastWrittenRevision }
                if alreadySuperseded {
                    result = .success(())
                } else {
                    do {
                        try operation()
                        state.withLock { state in
                            if revision > state.lastWrittenRevision {
                                state.lastWrittenRevision = revision
                            }
                            if let pending = state.pending, pending.revision <= revision {
                                state.pending = nil
                            }
                        }
                        result = .success(())
                    } catch {
                        result = .failure(error)
                    }
                }
                finishOperation()
                continuation.resume(with: result)
            }
        }
    }

    private func drainPending() {
        while true {
            let next: PendingSave? = state.withLock { state in
                guard let pending = state.pending else {
                    state.drainScheduled = false
                    return nil
                }
                state.pending = nil
                if pending.revision <= state.lastWrittenRevision {
                    state.drainScheduled = false
                    return nil
                }
                return pending
            }
            guard let next else { break }
            do {
                try writeSnapshot(next.snapshot, fileURL)
                state.withLock { state in
                    if next.revision > state.lastWrittenRevision {
                        state.lastWrittenRevision = next.revision
                    }
                }
            } catch {
            }
        }
        finishOperation()
    }

    private func finishOperation() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.activeOperations -= 1
            guard state.activeOperations == 0, state.pending == nil else { return [] }
            let toResume = state.flushWaiters
            state.flushWaiters.removeAll()
            return toResume
        }
        for waiter in waiters {
            waiter.resume()
        }
    }
}
#endif

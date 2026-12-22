import Foundation
import os

final class ProblemReportPart<Value: Sendable>: Sendable {
    private struct State: Sendable {
        var value: Value?
        var done = false
        var waiters: [UUID: CheckedContinuation<Value?, Never>] = [:]
    }

    private let state: OSAllocatedUnfairLock<State>
    private let work: Task<Void, Never>

    init(_ make: @escaping @Sendable () async -> Value) {
        let state = OSAllocatedUnfairLock(initialState: State())
        self.state = state
        work = Task.detached(priority: .userInitiated) {
            let value = await make()
            Self.finish(state, with: Task.isCancelled ? nil : value)
        }
    }

    var ready: Value? { state.withLock { $0.value } }

    func value(before deadline: ContinuousClock.Instant) async -> Value? {
        let id = UUID()
        return await withCheckedContinuation { continuation in
            let finished: Value?? = state.withLock { state in
                guard !state.done else { return .some(state.value) }
                state.waiters[id] = continuation
                return .none
            }
            if let finished { return continuation.resume(returning: finished) }
            Task.detached(priority: .userInitiated) { [state] in
                try? await Task.sleep(until: deadline, clock: .continuous)
                state.withLock { $0.waiters.removeValue(forKey: id) }?.resume(returning: nil)
            }
        }
    }

    func cancel() {
        work.cancel()
        Self.finish(state, with: nil)
    }

    private static func finish(_ state: OSAllocatedUnfairLock<State>, with value: Value?) {
        let waiters = state.withLock { state -> [CheckedContinuation<Value?, Never>] in
            guard !state.done else { return [] }
            state.done = true
            state.value = value
            defer { state.waiters = [:] }
            return Array(state.waiters.values)
        }
        for waiter in waiters { waiter.resume(returning: value) }
    }
}

struct ProblemReportPreparation: Sendable {
    var screenshot: ProblemReportPart<ProblemReport.Attachment?>?
    var log: ProblemReportPart<ProblemReport.Attachment?>?
    var page: ProblemReportPart<[ProblemReport.Attachment]>?

    static func start(screenshot: (@Sendable () async -> ProblemReport.Attachment?)?,
                      log: @escaping @Sendable () async -> ProblemReport.Attachment?,
                      page: (@Sendable () async -> [ProblemReport.Attachment])?) -> ProblemReportPreparation {
        ProblemReportPreparation(screenshot: screenshot.map { ProblemReportPart($0) },
                                 log: ProblemReportPart(log),
                                 page: page.map { ProblemReportPart($0) })
    }

    func choosing(screenshot keepsScreenshot: Bool, page keepsPage: Bool) -> ProblemReportPreparation {
        var chosen = self
        if !keepsScreenshot { chosen.screenshot = nil }
        if !keepsPage { chosen.page = nil }
        return chosen
    }

    struct Prepared: Equatable, Sendable {
        var attachments: [ProblemReport.Attachment] = []
        var timedOut: [String] = []
    }

    var readyLog: ProblemReport.Attachment? { log?.ready ?? nil }

    func attachments(before deadline: ContinuousClock.Instant) async -> Prepared {
        var attachments: [ProblemReport.Attachment] = []
        var timedOut: [String] = []
        if let screenshot {
            if let result = await screenshot.value(before: deadline) {
                if let shot = result { attachments.append(shot) }
            } else {
                timedOut.append(ProblemReport.Attachment.Name.screenshot.rawValue)
            }
        }
        if let page {
            if let pageAttachments = await page.value(before: deadline) {
                attachments += pageAttachments
            } else {
                timedOut.append("page")
            }
        }
        if let log {
            if let result = await log.value(before: deadline) {
                if let file = result { attachments.append(file) }
            } else {
                timedOut.append(ProblemReport.Attachment.Name.log.rawValue)
            }
        }
        return Prepared(attachments: attachments, timedOut: timedOut)
    }

    func cancel() {
        screenshot?.cancel()
        log?.cancel()
        page?.cancel()
    }
}

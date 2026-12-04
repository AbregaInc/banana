#if BANANA_MODULE_PODCASTS
import Foundation

struct PerformedSkip: Equatable, Sendable {
    var spans: [SkipSpan]
    var from: Double
    var to: Double
    var at: Date

    var duration: Double { max(0, to - from) }

    var label: String {
        var seen: [String] = []
        for span in spans where !seen.contains(span.kind.label) { seen.append(span.kind.label) }
        return seen.joined(separator: " + ")
    }
}

struct SkipPlaybackEngine {
    var isEnabled = true

    private(set) var plan: EpisodeSkipPlan?

    private var watcher = SkipRewindWatcher()

    private(set) var lastSkip: PerformedSkip?

    private static let collapseTolerance: Double = 0.75

    @discardableResult
    mutating func load(_ candidate: EpisodeSkipPlan?,
                       corrections: SkipCorrectionBook,
                       audioByteCount: Int64?) -> Bool {
        watcher = SkipRewindWatcher()
        lastSkip = nil
        guard let candidate, candidate.isValid(forByteCount: audioByteCount) else {
            plan = nil
            return false
        }
        plan = corrections.applied(to: candidate)
        return true
    }

    mutating func clear() {
        plan = nil
        watcher = SkipRewindWatcher()
        lastSkip = nil
    }

    var hasAutomaticSpans: Bool { !(plan?.automaticSpans.isEmpty ?? true) }

    var automaticSpanStarts: [Double] {
        guard isEnabled, let plan else { return [] }
        return plan.automaticSpans.map(\.start).sorted()
    }

    func supersedesFixedPreRoll(ofSeconds seconds: Int) -> Bool {
        guard isEnabled, seconds > 0, let plan else { return false }
        return plan.automaticSpans.contains { $0.start < Double(seconds) }
    }

    static let minimumAdvance: Double = 0.25

    mutating func jump(from time: Double, now: Date = Date()) -> PerformedSkip? {
        guard isEnabled, let plan,
              let destination = plan.destination(from: time),
              destination - time >= Self.minimumAdvance
        else { return nil }
        let crossed = plan.automaticSpans
            .filter { $0.end > time && $0.end <= destination + 0.001 }
            .sorted { $0.start < $1.start }
        for span in crossed { watcher.recordSkip(span, now: now) }
        let performed = PerformedSkip(spans: crossed, from: time, to: destination, at: now)
        lastSkip = performed
        return performed
    }

    mutating func userSeeked(to time: Double, now: Date = Date()) -> SkipSpan? {
        watcher.userSeeked(to: time, now: now)
    }

    static let deliberateVisitLeadIn: Double = 3.0

    @discardableResult
    mutating func noteDeliberateVisit(to time: Double) -> [SkipSpan] {
        guard isEnabled, let plan else { return [] }
        let aimedAt = plan.automaticSpans.filter { span in
            span.contains(time) || (span.start > time && span.start - time <= Self.deliberateVisitLeadIn)
        }
        guard let first = aimedAt.min(by: { $0.start < $1.start }) else { return [] }
        let run = collapsedRun(containing: first)
        demoteForSession(run)
        return run
    }

    mutating func demoteForSession(_ spans: [SkipSpan]) {
        guard var working = plan, !spans.isEmpty else { return }
        let ids = Set(spans.map(\.id))
        working.spans = working.spans.map { span in
            guard ids.contains(span.id) else { return span }
            var demoted = span
            demoted.confidence = .offered
            return demoted
        }
        plan = working
        if let last = lastSkip, !ids.isDisjoint(with: Set(last.spans.map(\.id))) { lastSkip = nil }
    }

    func collapsedRun(containing span: SkipSpan) -> [SkipSpan] {
        guard let plan else { return [span] }
        let ordered = plan.automaticSpans.sorted { $0.start < $1.start }
        guard !ordered.isEmpty else { return [span] }
        var run: [SkipSpan] = []
        for candidate in ordered {
            if let previous = run.last, candidate.start - previous.end > Self.collapseTolerance {
                if run.contains(where: { $0.id == span.id }) { return run }
                run = []
            }
            run.append(candidate)
        }
        return run.contains(where: { $0.id == span.id }) ? run : [span]
    }
}
#endif

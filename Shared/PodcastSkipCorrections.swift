#if BANANA_MODULE_PODCASTS
import Foundation

struct SkipCorrectionBook: Codable, Sendable {
    private var counts: [String: Int] = [:]

    static func threshold(for source: SkipSource) -> Int {
        switch source {
        case .declaredByHost: return .max
        case .encoderSeam: return 2
        case .repeatedBoilerplate: return 2
        case .taglineBoundary: return 2
        case .silenceExtension: return 1
        case .sponsorRead: return 1
        }
    }

    static func key(podcastID: UUID, source: SkipSource, sponsor: String?) -> String {
        let suffix = sponsor.map { "|\($0.lowercased())" } ?? ""
        return "\(podcastID.uuidString)|\(source.rawValue)\(suffix)"
    }

    var allCounts: [String: Int] { counts }

    mutating func setCount(_ count: Int?, forKey key: String) {
        counts[key] = count
    }

    mutating func recordCorrection(for span: SkipSpan, podcastID: UUID) {
        let k = Self.key(podcastID: podcastID, source: span.source, sponsor: span.sponsor)
        counts[k, default: 0] += 1
    }

    func corrections(for span: SkipSpan, podcastID: UUID) -> Int {
        counts[Self.key(podcastID: podcastID, source: span.source, sponsor: span.sponsor)] ?? 0
    }

    func allowsAutomatic(_ span: SkipSpan, podcastID: UUID) -> Bool {
        corrections(for: span, podcastID: podcastID) < Self.threshold(for: span.source)
    }

    func applied(to plan: EpisodeSkipPlan) -> EpisodeSkipPlan {
        var out = plan
        out.spans = plan.spans.map { span in
            guard span.confidence.isAutomatic,
                  !allowsAutomatic(span, podcastID: plan.podcastID) else { return span }
            var demoted = span
            demoted.confidence = .offered
            return demoted
        }
        return out
    }

    func retiredDetectors(forShow podcastID: UUID) -> [SkipSource] {
        SkipSource.allCases.filter { source in
            let prefix = "\(podcastID.uuidString)|\(source.rawValue)"
            let hits = counts.filter { $0.key.hasPrefix(prefix) }.map(\.value).max() ?? 0
            return hits >= Self.threshold(for: source)
        }
    }
}

struct SkipRewindWatcher {
    var window: TimeInterval = 25

    private var recent: [(span: SkipSpan, at: Date, landedAt: Double)] = []

    mutating func recordSkip(_ span: SkipSpan, now: Date) {
        recent.append((span, now, span.end))
        recent = recent.filter { now.timeIntervalSince($0.at) <= window }
    }

    mutating func userSeeked(to time: Double, now: Date) -> SkipSpan? {
        recent = recent.filter { now.timeIntervalSince($0.at) <= window }
        guard let hit = recent.first(where: { $0.span.contains(time) && time < $0.landedAt }) else {
            return nil
        }
        recent.removeAll { $0.span == hit.span }
        return hit.span
    }
}
#endif

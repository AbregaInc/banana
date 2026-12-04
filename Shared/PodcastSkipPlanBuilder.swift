#if BANANA_MODULE_PODCASTS
import Foundation

enum SkipPlanBuilder {

    private static let overlapFraction = 0.5

    private static func authority(_ source: SkipSource) -> Int {
        switch source {
        case .declaredByHost: return 5
        case .encoderSeam: return 4
        case .repeatedBoilerplate: return 3
        case .taglineBoundary: return 2
        case .sponsorRead: return 2
        case .silenceExtension: return 1
        }
    }

    private static func agree(_ a: SkipSpan, _ b: SkipSpan) -> Bool {
        if a.kind == b.kind { return true }
        let pair: Set<SkipKind> = [a.kind, b.kind]
        if pair == [.adPod, .networkPromo] { return true }
        if pair == [.adPod, .showOpening] { return true }
        if pair == [.networkPromo, .showOpening] { return true }
        return false
    }

    private static func overlapRatio(_ a: SkipSpan, _ b: SkipSpan) -> Double {
        let lo = max(a.start, b.start), hi = min(a.end, b.end)
        let shared = max(0, hi - lo)
        let smaller = min(a.duration, b.duration)
        guard smaller > 0 else { return 0 }
        return shared / smaller
    }

    static func build(episodeID: String,
                      podcastID: UUID,
                      findings: [SkipSpan],
                      audioDuration: Double?,
                      audioByteCount: Int64?,
                      builtAt: Date,
                      corrections: SkipCorrectionBook = SkipCorrectionBook()) -> EpisodeSkipPlan {

        var usable = findings.filter { span in
            guard span.duration > 0.5 else { return false }
            if let d = audioDuration, span.end > d + 0.5 { return false }
            return span.start >= 0
        }
        usable.sort { $0.start < $1.start }

        var merged: [SkipSpan] = []
        for span in usable {
            guard let idx = merged.lastIndex(where: {
                overlapRatio($0, span) >= overlapFraction
            }) else {
                merged.append(span)
                continue
            }
            let existing = merged[idx]

            if agree(existing, span) {
                let winner = authority(span.source) > authority(existing.source) ? span : existing
                var combined = winner
                combined.start = min(existing.start, span.start)
                combined.end = max(existing.end, span.end)
                combined.confidence = (existing.confidence.isAutomatic && span.confidence.isAutomatic)
                    ? .automatic : .offered
                merged[idx] = combined
            } else {
                var narrowed = authority(span.source) > authority(existing.source) ? span : existing
                narrowed.start = max(existing.start, span.start)
                narrowed.end = min(existing.end, span.end)
                narrowed.confidence = .offered
                merged[idx] = narrowed
            }
        }

        let plan = EpisodeSkipPlan(episodeID: episodeID,
                                   podcastID: podcastID,
                                   spans: merged.filter { $0.duration > 0.5 },
                                   engineVersion: EpisodeSkipPlan.currentEngineVersion,
                                   builtAt: builtAt,
                                   audioByteCount: audioByteCount)
        return corrections.applied(to: plan)
    }
}
#endif

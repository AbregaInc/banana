#if BANANA_MODULE_PODCASTS
import Foundation

enum SkipKind: String, Codable, Sendable, CaseIterable {
    case adPod
    case networkPromo
    case showOpening
    case hostReadAd

    var label: String {
        switch self {
        case .adPod: return "Ad"
        case .networkPromo: return "Promo"
        case .showOpening: return "Intro"
        case .hostReadAd: return "Sponsor"
        }
    }
}

enum SkipSource: String, Codable, Sendable, CaseIterable {
    case declaredByHost
    case encoderSeam
    case repeatedBoilerplate
    case taglineBoundary
    case silenceExtension
    case sponsorRead

    var requiresTranscript: Bool {
        switch self {
        case .declaredByHost, .encoderSeam: return false
        case .repeatedBoilerplate, .taglineBoundary, .silenceExtension, .sponsorRead: return true
        }
    }

    var runsOnPartialAudio: Bool {
        switch self {
        case .declaredByHost, .encoderSeam: return true
        case .repeatedBoilerplate, .taglineBoundary, .silenceExtension, .sponsorRead: return false
        }
    }
}

enum SkipConfidence: String, Codable, Sendable {
    case automatic
    case offered

    var isAutomatic: Bool { self == .automatic }
}

struct SkipSpan: Codable, Hashable, Sendable, Identifiable {
    var id: String { "\(source.rawValue)-\(Int(start * 1000))-\(Int(end * 1000))" }

    var start: Double
    var end: Double
    var kind: SkipKind
    var source: SkipSource
    var confidence: SkipConfidence
    var sponsor: String?

    var duration: Double { max(0, end - start) }

    func overlaps(_ other: SkipSpan) -> Bool { start < other.end && other.start < end }

    func contains(_ time: Double) -> Bool { time >= start && time < end }
}

struct EpisodeSkipPlan: Codable, Hashable, Sendable {
    var episodeID: String
    var podcastID: UUID
    var spans: [SkipSpan] = []
    var engineVersion: Int = EpisodeSkipPlan.currentEngineVersion
    var builtAt: Date?
    var audioByteCount: Int64?

    static let currentEngineVersion = 1

    var automaticSpans: [SkipSpan] { spans.filter { $0.confidence.isAutomatic } }

    func span(at time: Double) -> SkipSpan? { spans.first { $0.contains(time) } }

    func destination(from time: Double, tolerance: Double = 0.75) -> Double? {
        var cursor = time
        var moved = false
        var guardCount = 0
        while guardCount < 16 {
            guardCount += 1
            guard let hit = automaticSpans
                .filter({ $0.contains(cursor) || ($0.start > cursor && $0.start - cursor <= tolerance) })
                .max(by: { $0.end < $1.end })
            else { break }
            if hit.end <= cursor { break }
            cursor = hit.end
            moved = true
        }
        return moved ? cursor : nil
    }
}

extension EpisodeSkipPlan {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        episodeID = try c.decode(String.self, forKey: .episodeID)
        podcastID = try c.decode(UUID.self, forKey: .podcastID)
        spans = (try c.decodeIfPresent(LossyArray<SkipSpan>.self, forKey: .spans))?.elements ?? []
        engineVersion = try c.decodeIfPresent(Int.self, forKey: .engineVersion) ?? 0
        builtAt = try c.decodeIfPresent(Date.self, forKey: .builtAt)
        audioByteCount = try c.decodeIfPresent(Int64.self, forKey: .audioByteCount)
    }

    func isValid(forByteCount bytes: Int64?) -> Bool {
        guard engineVersion == EpisodeSkipPlan.currentEngineVersion else { return false }
        guard let recorded = audioByteCount, let bytes else { return true }
        return recorded == bytes
    }
}
#endif

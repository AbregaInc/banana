#if BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
import Foundation

struct TranscriptWord: Codable, Hashable, Sendable {
    var text: String
    var start: TimeInterval
    var end: TimeInterval
    var speaker: Int?
}

struct Transcript: Codable, Hashable, Sendable {
    enum Source: String, Codable, Sendable {
        case feed
        case onDevice
        case parakeet

        nonisolated var qualityRank: Int {
            switch self {
            case .feed: return 3
            case .parakeet: return 2
            case .onDevice: return 1
            }
        }
    }

    var episodeID: String
    var source: Source
    var words: [TranscriptWord]
    var speakerNames: [Int: String] = [:]

    var speakerLabels: [Int: String] {
        var order: [Int] = []
        var seen = Set<Int>()
        for word in words {
            if let speaker = word.speaker, seen.insert(speaker).inserted { order.append(speaker) }
        }
        guard order.count > 1 else { return [:] }
        var labels: [Int: String] = [:]
        for (position, speaker) in order.enumerated() {
            let name = speakerNames[speaker]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            labels[speaker] = name.isEmpty ? "Speaker \(position + 1)" : name
        }
        return labels
    }

    func excerpt(around t: TimeInterval, before: TimeInterval = 30, after: TimeInterval = 4) -> String {
        guard !words.isEmpty else { return "" }
        let lo = t - before, hi = t + after
        let slice = words.filter { $0.end >= lo && $0.start <= hi }
        return slice.map(\.text).joined(separator: " ")
    }

    func index(at t: TimeInterval) -> Int? {
        guard !words.isEmpty else { return nil }
        var lo = 0, hi = words.count - 1, found: Int? = nil
        while lo <= hi {
            let mid = (lo + hi) / 2
            let w = words[mid]
            if t < w.start { hi = mid - 1 }
            else if t > w.end { lo = mid + 1 }
            else { found = mid; break }
        }
        if found == nil {
            let i = lo - 1
            if words.indices.contains(i) { found = i }
        }
        return found
    }
}

struct Phrase: Identifiable, Sendable, Equatable {
    let id: Int
    let range: Range<Int>
    let start: TimeInterval
    var speaker: Int? = nil
    var startsTurn = false

    func contains(_ wordIndex: Int?) -> Bool {
        guard let wordIndex else { return false }
        return range.contains(wordIndex)
    }

    static func segment(_ words: [TranscriptWord]) -> [Phrase] {
        var phrases: [Phrase] = []
        var start = 0
        var id = 0
        var lastSpeaker: Int?
        var current: Int?
        for i in words.indices {
            if let speaker = words[i].speaker, current == nil { current = speaker }
            let endsSentence = words[i].text.hasSuffix(".") || words[i].text.hasSuffix("?")
                || words[i].text.hasSuffix("!") || words[i].text.hasSuffix("…")
            let longRun = i - start >= 11
            let nextSpeaker = i + 1 < words.count ? words[i + 1].speaker : nil
            let handsOver = nextSpeaker != nil && current != nil && nextSpeaker != current
            if endsSentence || longRun || handsOver || i == words.count - 1 {
                let speaker = current ?? lastSpeaker
                phrases.append(Phrase(id: id, range: start..<(i + 1), start: words[start].start,
                                      speaker: speaker, startsTurn: speaker != nil && speaker != lastSpeaker))
                if let speaker { lastSpeaker = speaker }
                current = nil
                id += 1
                start = i + 1
            }
        }
        return phrases
    }
}

struct SpeakerTurn: Hashable {
    var speaker: Int
    var start: TimeInterval
    var end: TimeInterval
}

enum Diarization {
    static func turns(_ segments: [(speaker: String, start: TimeInterval, end: TimeInterval)]) -> [SpeakerTurn] {
        var index: [String: Int] = [:]
        return segments.sorted { $0.start < $1.start }.compactMap { segment in
            guard segment.end > segment.start else { return nil }
            let speaker = index[segment.speaker] ?? index.count
            index[segment.speaker] = speaker
            return SpeakerTurn(speaker: speaker, start: segment.start, end: segment.end)
        }
    }

    static func label(_ words: [TranscriptWord], with turns: [SpeakerTurn]) -> [TranscriptWord] {
        #if BANANA_FEATURE_VOICE
        SpeakerAttribution.labelWordsByOverlap(words, with: turns, nearestFallbackGap: nil)
        #else
        guard !turns.isEmpty else { return words }
        let sorted = turns.sorted { $0.start < $1.start }
        return words.map { word in
            let mid = (word.start + word.end) / 2
            var w = word
            w.speaker = sorted.first(where: { mid >= $0.start && mid <= $0.end })?.speaker
            return w
        }
        #endif
    }
}
#endif

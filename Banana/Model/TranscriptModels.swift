#if BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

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
    let text: String
    var speaker: Int? = nil
    var startsTurn = false

    func contains(_ wordIndex: Int?) -> Bool {
        guard let wordIndex else { return false }
        return range.contains(wordIndex)
    }

    static func activePhraseID(for wordIndex: Int?, in phrases: [Phrase]) -> Phrase.ID? {
        guard let wordIndex else { return nil }
        var low = 0
        var high = phrases.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let phrase = phrases[mid]
            if wordIndex < phrase.range.lowerBound {
                high = mid - 1
            } else if wordIndex >= phrase.range.upperBound {
                low = mid + 1
            } else {
                return phrase.id
            }
        }
        return nil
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
                let range = start..<(i + 1)
                let text = words[range].map(\.text).joined(separator: " ")
                phrases.append(Phrase(id: id, range: range, start: words[start].start, text: text,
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

struct TranscriptCursor: Equatable, Sendable {
    var wordIndex: Int? = nil
    var phraseID: Phrase.ID? = nil

    @discardableResult
    mutating func update(for time: TimeInterval, transcript: Transcript?, phrases: [Phrase]) -> Bool {
        let nextWordIndex = transcript?.index(at: time)
        let nextPhraseID = Phrase.activePhraseID(for: nextWordIndex, in: phrases)
        guard nextWordIndex != wordIndex || nextPhraseID != phraseID else { return false }
        wordIndex = nextWordIndex
        phraseID = nextPhraseID
        return true
    }
}

#if canImport(SwiftUI)
extension Phrase {
    func attributedText(
        in words: [TranscriptWord],
        activeWord: Int?,
        accent: Color,
        activeFont: Font = .title3.weight(.bold)
    ) -> AttributedString {
        guard let activeWord,
              range.contains(activeWord),
              range.lowerBound >= 0,
              range.upperBound <= words.count
        else {
            return AttributedString(text)
        }

        var out = AttributedString()
        if activeWord > range.lowerBound {
            let prefix = words[range.lowerBound..<activeWord].map(\.text).joined(separator: " ") + " "
            out += AttributedString(prefix)
        }

        var highlighted = AttributedString(words[activeWord].text)
        highlighted.foregroundColor = accent
        highlighted.font = activeFont
        out += highlighted

        if activeWord + 1 < range.upperBound {
            let suffix = " " + words[(activeWord + 1)..<range.upperBound].map(\.text).joined(separator: " ")
            out += AttributedString(suffix)
        }

        return out
    }
}
#endif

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

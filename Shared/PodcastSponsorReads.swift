#if BANANA_MODULE_PODCASTS
import Foundation

struct PodcastSponsorSlate: Codable, Hashable, Sendable {

    static let handoffPhrases = [
        "now is a great time to thank our",
        "now is a great time to thank one of our",
        "now is a great time to tell you about one of our favorite companies",
        "now is a great time to tell you about one of our favourite companies",
        "great time to thank our presenting partner",
        "great time to thank our longtime friend",
    ]

    static let sponsorNamingWindow: TimeInterval = 15

    static let sponsorReadWindow: TimeInterval = 180

    static let minimumMatchedKeyLength = 5

    static let maximumNameWordCount = 4

    static let maximumRoleWordCount = 8

    static let maximumSponsorCount = 24
    static let retainedEpisodeIDCount = 8

    struct LearnedSponsor: Codable, Hashable, Sendable {
        var name: String
        var key: String
        var episodeIDs: [String]
    }

    var podcastID: UUID
    private(set) var sponsors: [LearnedSponsor] = []

    init(podcastID: UUID) {
        self.podcastID = podcastID
    }

    mutating func learn(episodeID: String, words: [SpokenWord]) {
        for handoff in Self.handoffs(in: words) {
            guard let name = Self.sponsorName(after: handoff, in: words) else { continue }
            note(name: name, episodeID: episodeID)
        }
    }

    private mutating func note(name: String, episodeID: String) {
        let key = Self.folded(name)
        guard key.count >= Self.minimumMatchedKeyLength else { return }

        if let existing = sponsors.firstIndex(where: {
            $0.key.hasPrefix(key) || key.hasPrefix($0.key)
        }) {
            var merged = sponsors[existing]
            if key.count < merged.key.count {
                merged.key = key
                merged.name = name
            }
            if !merged.episodeIDs.contains(episodeID) {
                merged.episodeIDs.append(episodeID)
                if merged.episodeIDs.count > Self.retainedEpisodeIDCount {
                    merged.episodeIDs.removeFirst(merged.episodeIDs.count - Self.retainedEpisodeIDCount)
                }
            }
            sponsors[existing] = merged
            return
        }

        sponsors.append(LearnedSponsor(name: name, key: key, episodeIDs: [episodeID]))
        if sponsors.count > Self.maximumSponsorCount {
            sponsors.removeFirst(sponsors.count - Self.maximumSponsorCount)
        }
    }

    mutating func retire(sponsorNamed name: String) {
        let key = Self.folded(name)
        guard key.count >= Self.minimumMatchedKeyLength else {
            sponsors.removeAll { $0.key == key }
            return
        }
        sponsors.removeAll { $0.key.hasPrefix(key) || key.hasPrefix($0.key) }
    }

    func spans(in words: [SpokenWord], episodeID: String) -> [SkipSpan] {
        let known = sponsors.filter { sponsor in
            sponsor.episodeIDs.contains { $0 != episodeID }
        }
        guard !known.isEmpty else { return [] }

        let handoffs = Self.handoffs(in: words)
        guard !handoffs.isEmpty else { return [] }

        var mentionsByKey: [String: [Mention]] = [:]
        for sponsor in known where mentionsByKey[sponsor.key] == nil {
            mentionsByKey[sponsor.key] = Self.mentions(of: sponsor.key, in: words)
        }

        var out: [SkipSpan] = []
        for handoff in handoffs {
            let start = words[handoff.wordRange.lowerBound].start

            var named: LearnedSponsor?
            var namedAt = TimeInterval.greatestFiniteMagnitude
            for sponsor in known {
                let first = (mentionsByKey[sponsor.key] ?? []).first { mention in
                    mention.start >= start && mention.start - start <= Self.sponsorNamingWindow
                }
                guard let mention = first, mention.start < namedAt else { continue }
                named = sponsor
                namedAt = mention.start
            }
            guard let sponsor = named else { continue }

            let ends = (mentionsByKey[sponsor.key] ?? [])
                .filter { $0.start >= start && $0.start - start <= Self.sponsorReadWindow }
                .map(\.end)
            guard let end = ends.max(), end > start else { continue }

            out.append(SkipSpan(start: start,
                                end: end,
                                kind: .hostReadAd,
                                source: .sponsorRead,
                                confidence: .automatic,
                                sponsor: sponsor.name))
        }
        return out
    }

    private struct Handoff {
        var wordRange: Range<Int>
        var endsOnRoleComma: Bool
    }

    private static let handoffPhraseTokens: [[String]] = handoffPhrases.map { phrase in
        phrase.split(separator: " ").map { PodcastBoilerplateCorpus.normalized(String($0)) }
    }

    private static func handoffs(in words: [SpokenWord]) -> [Handoff] {
        var tokens: [(token: String, wordIndex: Int)] = []
        tokens.reserveCapacity(words.count)
        for (index, word) in words.enumerated() {
            let token = PodcastBoilerplateCorpus.normalized(word.text)
            if !token.isEmpty { tokens.append((token, index)) }
        }

        var out: [Handoff] = []
        var i = 0
        while i < tokens.count {
            var matched = 0
            for phrase in handoffPhraseTokens where phrase.count > matched && phrase.count <= tokens.count - i {
                var isMatch = true
                for (offset, expected) in phrase.enumerated() {
                    if tokens[i + offset].token != expected { isMatch = false; break }
                }
                if isMatch { matched = phrase.count }
            }
            guard matched > 0 else { i += 1; continue }
            let length = matched
            let lastWordIndex = tokens[i + length - 1].wordIndex
            out.append(Handoff(wordRange: tokens[i].wordIndex..<(lastWordIndex + 1),
                               endsOnRoleComma: words[lastWordIndex].text.hasSuffix(",")))
            i += length
        }
        return out
    }

    private static func sponsorName(after handoff: Handoff, in words: [SpokenWord]) -> String? {
        var index = handoff.wordRange.upperBound
        if !handoff.endsOnRoleComma {
            let limit = min(words.count, index + maximumRoleWordCount)
            while index < limit, !words[index].text.hasSuffix(",") {
                if isSentenceEnd(words[index].text) { return nil }
                index += 1
            }
            guard index < limit, words[index].text.hasSuffix(",") else { return nil }
            index += 1
        }

        var parts: [String] = []
        while index < words.count, parts.count < maximumNameWordCount {
            let text = words[index].text
            parts.append(text)
            if isSentenceEnd(text) { break }
            index += 1
        }

        let name = parts.joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,!?"))
        return name.isEmpty ? nil : name
    }

    private static func isSentenceEnd(_ text: String) -> Bool {
        guard let last = text.unicodeScalars.last, last == "." || last == "!" || last == "?" else {
            return false
        }
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        return letters.count > 2
    }

    static func folded(_ name: String) -> String {
        var stripped = String.UnicodeScalarView()
        for scalar in name.lowercased().unicodeScalars {
            switch scalar {
            case "a"..."z", "0"..."9": stripped.append(scalar)
            default: continue
            }
        }
        let source = Array(String(stripped))
        var out: [Character] = []
        out.reserveCapacity(source.count)
        for (i, character) in source.enumerated() {
            var folded = character
            if folded == "z" {
                folded = "s"
            } else if folded == "c", i + 1 < source.count, "eiy".contains(source[i + 1]) {
                folded = "s"
            }
            if out.last == folded { continue }
            out.append(folded)
        }
        return String(out)
    }

    private struct Mention {
        var start: TimeInterval
        var end: TimeInterval
    }

    private static func mentions(of key: String, in words: [SpokenWord]) -> [Mention] {
        guard key.count >= minimumMatchedKeyLength else { return [] }
        var out: [Mention] = []
        var i = 0
        while i < words.count {
            var matchedLength: Int?
            var joined = ""
            for length in 1...maximumNameWordCount {
                let index = i + length - 1
                guard index < words.count else { break }
                joined += words[index].text
                let candidate = folded(joined)
                guard candidate.count >= minimumMatchedKeyLength else { continue }
                if candidate.hasPrefix(key) || key.hasPrefix(candidate) { matchedLength = length }
            }
            guard let length = matchedLength else { i += 1; continue }
            out.append(Mention(start: words[i].start, end: words[i + length - 1].end))
            i += length
        }
        return out
    }

    private enum CodingKeys: String, CodingKey {
        case podcastID
        case sponsors
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        podcastID = try c.decode(UUID.self, forKey: .podcastID)
        sponsors = (try? c.decodeIfPresent(LossyArray<LearnedSponsor>.self, forKey: .sponsors))
            .flatMap { $0?.elements } ?? []
        sponsors.removeAll { $0.key.count < Self.minimumMatchedKeyLength || $0.name.isEmpty }
        if sponsors.count > Self.maximumSponsorCount {
            sponsors.removeFirst(sponsors.count - Self.maximumSponsorCount)
        }
    }
}

struct PodcastSponsorLibrary: Codable, Sendable {
    static let fileName = "podcast-sponsors.json"

    private(set) var slates: [String: PodcastSponsorSlate] = [:]

    init() {}

    subscript(podcastID: UUID) -> PodcastSponsorSlate {
        get { slates[podcastID.uuidString] ?? PodcastSponsorSlate(podcastID: podcastID) }
        set { slates[podcastID.uuidString] = newValue }
    }

    mutating func learn(podcastID: UUID, episodeID: String, words: [SpokenWord]) {
        var slate = self[podcastID]
        slate.learn(episodeID: episodeID, words: words)
        self[podcastID] = slate
    }

    mutating func retire(sponsorNamed name: String, forShow podcastID: UUID) {
        var slate = self[podcastID]
        slate.retire(sponsorNamed: name)
        self[podcastID] = slate
    }

    static func load(from directory: URL) -> PodcastSponsorLibrary {
        let url = directory.appendingPathComponent(fileName)
        switch SnapshotLoader.load(from: url, as: PodcastSponsorLibrary.self) {
        case .loaded(let library): return library
        case .empty, .corrupt: return PodcastSponsorLibrary()
        }
    }

    func save(to directory: URL) throws {
        let url = directory.appendingPathComponent(Self.fileName)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    private enum CodingKeys: String, CodingKey { case slates }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slates = (try? c.decodeIfPresent(LossyDictionary<PodcastSponsorSlate>.self, forKey: .slates))
            .flatMap { $0?.elements } ?? [:]
    }
}
#endif

#if BANANA_MODULE_PODCASTS
import Foundation

struct SpokenWord: Codable, Hashable, Sendable {
    var text: String
    var start: TimeInterval
    var end: TimeInterval

    init(text: String, start: TimeInterval, end: TimeInterval) {
        self.text = text
        self.start = start
        self.end = end
    }
}

struct PodcastBoilerplateCorpus: Codable, Hashable, Sendable {

    static let repeatedPhraseWordFloor = 8

    static let corroboratingEpisodeFloor = 3

    static let agreementRunFloor = 3

    static let learningHorizon: TimeInterval = 400

    static let retainedEpisodeCount = 8

    static let silentGapFloor: TimeInterval = 8

    static let silentGapCeiling: TimeInterval = 60

    static let silentGapHorizon: TimeInterval = 300

    struct LearnedOpening: Codable, Hashable, Sendable {
        var episodeID: String
        var tokens: [String]
    }

    var podcastID: UUID
    private(set) var openings: [LearnedOpening] = []

    init(podcastID: UUID) {
        self.podcastID = podcastID
    }

    var learnedEpisodeCount: Int { openings.count }

    mutating func learn(episodeID: String, words: [SpokenWord]) {
        let tokens = Self.normalizedTokens(in: words, before: Self.learningHorizon).map(\.token)
        guard !tokens.isEmpty else { return }
        openings.removeAll { $0.episodeID == episodeID }
        openings.append(LearnedOpening(episodeID: episodeID, tokens: tokens))
        if openings.count > Self.retainedEpisodeCount {
            openings.removeFirst(openings.count - Self.retainedEpisodeCount)
        }
    }

    func repeatedBoilerplateSpans(in words: [SpokenWord], episodeID: String) -> [SkipSpan] {
        let target = Self.normalizedTokens(in: words, before: Self.learningHorizon)
        guard target.count >= Self.repeatedPhraseWordFloor else { return [] }

        let others = openings.filter { $0.episodeID != episodeID }
        let neededElsewhere = Self.corroboratingEpisodeFloor - 1
        guard neededElsewhere > 0, others.count >= neededElsewhere else { return [] }

        var seenIn: [String: Int] = [:]
        for opening in others {
            for phrase in Self.phrases(of: opening.tokens) {
                seenIn[phrase, default: 0] += 1
            }
        }

        var covered = [Bool](repeating: false, count: target.count)
        let targetTokens = target.map(\.token)
        for start in 0...(target.count - Self.repeatedPhraseWordFloor) {
            let phrase = targetTokens[start..<(start + Self.repeatedPhraseWordFloor)].joined(separator: " ")
            guard (seenIn[phrase] ?? 0) >= neededElsewhere else { continue }
            for i in start..<(start + Self.repeatedPhraseWordFloor) { covered[i] = true }
        }

        return Self.runs(of: covered).map { range in
            let first = words[target[range.lowerBound].wordIndex]
            let last = words[target[range.upperBound - 1].wordIndex]
            let text = target[range].map { words[$0.wordIndex].text }.joined(separator: " ")
            return SkipSpan(start: first.start,
                            end: last.end,
                            kind: Self.kind(ofBoilerplate: text),
                            source: .repeatedBoilerplate,
                            confidence: .automatic,
                            sponsor: nil)
        }
    }

    func taglineSpan(in words: [SpokenWord],
                     episodeID: String,
                     startingAfter cutoff: TimeInterval = 0) -> SkipSpan? {
        let target = Self.normalizedTokens(in: words, before: Self.learningHorizon)
        guard target.count >= Self.repeatedPhraseWordFloor else { return nil }

        let others = openings.filter { $0.episodeID != episodeID }
        let neededElsewhere = Self.corroboratingEpisodeFloor - 1
        guard neededElsewhere > 0, others.count >= neededElsewhere else { return nil }

        let targetTokens = target.map(\.token)
        var votes = [Int](repeating: 0, count: target.count)
        for opening in others {
            let agreed = Self.tokensAgreeing(targetTokens, with: opening.tokens)
            for (i, isAgreed) in agreed.enumerated() where isAgreed { votes[i] += 1 }
        }
        let confirmed = votes.map { $0 >= neededElsewhere }

        let candidates = Self.runs(of: confirmed)
            .filter { $0.count >= Self.repeatedPhraseWordFloor }
            .filter { words[target[$0.lowerBound].wordIndex].start >= cutoff }
        guard let range = candidates.last else { return nil }

        return SkipSpan(start: words[target[range.lowerBound].wordIndex].start,
                        end: words[target[range.upperBound - 1].wordIndex].end,
                        kind: .showOpening,
                        source: .taglineBoundary,
                        confidence: .automatic,
                        sponsor: nil)
    }

    static func silenceExtensionSpan(in words: [SpokenWord], openingEnd: TimeInterval) -> SkipSpan? {
        guard openingEnd > 0, words.count >= 2 else { return nil }
        for (a, b) in zip(words, words.dropFirst()) {
            guard b.start > openingEnd else { continue }
            let gapStart = max(a.end, openingEnd)
            guard gapStart <= silentGapHorizon else { return nil }
            let gap = b.start - gapStart
            guard gap >= silentGapFloor else { continue }
            guard gap <= silentGapCeiling else { return nil }
            return SkipSpan(start: openingEnd,
                            end: b.start,
                            kind: .showOpening,
                            source: .silenceExtension,
                            confidence: .automatic,
                            sponsor: nil)
        }
        return nil
    }

    func openingSpans(in words: [SpokenWord], episodeID: String) -> [SkipSpan] {
        var spans = repeatedBoilerplateSpans(in: words, episodeID: episodeID)
        let boilerplateEnd = spans.last?.end ?? 0

        if let tagline = taglineSpan(in: words, episodeID: episodeID, startingAfter: boilerplateEnd) {
            spans.append(tagline)
        }

        let openingEnd = spans.last?.end ?? 0
        if openingEnd > 0, let bed = Self.silenceExtensionSpan(in: words, openingEnd: openingEnd) {
            spans.append(bed)
        }
        return spans
    }

    static func normalized(_ token: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in token.lowercased().unicodeScalars {
            switch scalar {
            case "a"..."z", "0"..."9", "'": out.append(scalar)
            default: continue
            }
        }
        return String(out)
    }

    private static func normalizedTokens(in words: [SpokenWord],
                                         before horizon: TimeInterval) -> [(token: String, wordIndex: Int)] {
        var out: [(String, Int)] = []
        out.reserveCapacity(words.count)
        for (index, word) in words.enumerated() where word.start < horizon {
            let token = normalized(word.text)
            if !token.isEmpty { out.append((token, index)) }
        }
        return out
    }

    private static func phrases(of tokens: [String]) -> Set<String> {
        guard tokens.count >= repeatedPhraseWordFloor else { return [] }
        var out = Set<String>()
        for start in 0...(tokens.count - repeatedPhraseWordFloor) {
            out.insert(tokens[start..<(start + repeatedPhraseWordFloor)].joined(separator: " "))
        }
        return out
    }

    private static func tokensAgreeing(_ target: [String], with other: [String]) -> [Bool] {
        var agreed = [Bool](repeating: false, count: target.count)
        guard target.count >= agreementRunFloor, other.count >= agreementRunFloor else { return agreed }

        var runs = Set<String>()
        for start in 0...(other.count - agreementRunFloor) {
            runs.insert(other[start..<(start + agreementRunFloor)].joined(separator: " "))
        }
        for start in 0...(target.count - agreementRunFloor) {
            let run = target[start..<(start + agreementRunFloor)].joined(separator: " ")
            guard runs.contains(run) else { continue }
            for i in start..<(start + agreementRunFloor) { agreed[i] = true }
        }
        return agreed
    }

    private static func runs(of flags: [Bool]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var i = 0
        while i < flags.count {
            guard flags[i] else { i += 1; continue }
            var j = i
            while j < flags.count, flags[j] { j += 1 }
            out.append(i..<j)
            i = j
        }
        return out
    }

    private static let networkPromoMarkers = [
        "is a production of",
        "support the show",
        "premium feed",
    ]

    private static func kind(ofBoilerplate text: String) -> SkipKind {
        let tokens = text.split(separator: " ").map { normalized(String($0)) }.filter { !$0.isEmpty }
        let haystack = " " + tokens.joined(separator: " ") + " "
        for marker in networkPromoMarkers {
            let needle = " " + marker.split(separator: " ").map(String.init).joined(separator: " ") + " "
            if haystack.contains(needle) { return .networkPromo }
        }
        return .showOpening
    }

    private enum CodingKeys: String, CodingKey {
        case podcastID
        case openings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        podcastID = try c.decode(UUID.self, forKey: .podcastID)
        openings = (try? c.decodeIfPresent(LossyArray<LearnedOpening>.self, forKey: .openings))
            .flatMap { $0?.elements } ?? []
        if openings.count > Self.retainedEpisodeCount {
            openings.removeFirst(openings.count - Self.retainedEpisodeCount)
        }
    }
}

struct PodcastBoilerplateLibrary: Codable, Sendable {
    static let fileName = "podcast-boilerplate.json"

    private(set) var corpora: [String: PodcastBoilerplateCorpus] = [:]

    init() {}

    subscript(podcastID: UUID) -> PodcastBoilerplateCorpus {
        get { corpora[podcastID.uuidString] ?? PodcastBoilerplateCorpus(podcastID: podcastID) }
        set { corpora[podcastID.uuidString] = newValue }
    }

    mutating func learn(podcastID: UUID, episodeID: String, words: [SpokenWord]) {
        var corpus = self[podcastID]
        corpus.learn(episodeID: episodeID, words: words)
        self[podcastID] = corpus
    }

    static func load(from directory: URL) -> PodcastBoilerplateLibrary {
        let url = directory.appendingPathComponent(fileName)
        switch SnapshotLoader.load(from: url, as: PodcastBoilerplateLibrary.self) {
        case .loaded(let library): return library
        case .empty, .corrupt: return PodcastBoilerplateLibrary()
        }
    }

    func save(to directory: URL) throws {
        let url = directory.appendingPathComponent(Self.fileName)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    private enum CodingKeys: String, CodingKey { case corpora }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        corpora = (try? c.decodeIfPresent(LossyDictionary<PodcastBoilerplateCorpus>.self, forKey: .corpora))
            .flatMap { $0?.elements } ?? [:]
    }
}
#endif

#if BANANA_MODULE_NOTES
import Foundation

struct GroundedItem: Codable, Hashable, Sendable, Identifiable {
    var id: UUID = UUID()
    var text: String
    var speaker: String?
    var timestamp: TimeInterval?
    var quote: String?

    init(
        id: UUID = UUID(),
        text: String,
        speaker: String? = nil,
        timestamp: TimeInterval? = nil,
        quote: String? = nil
    ) {
        self.id = id
        self.text = text
        self.speaker = speaker
        self.timestamp = timestamp
        self.quote = quote
    }
}

struct MeetingSummary: Codable, Hashable, Sendable {
    var overview: String
    var decisions: [GroundedItem]
    var commitments: [GroundedItem]
    var actionItems: [GroundedItem]
    var generatedAt: Date

    init(
        overview: String,
        decisions: [GroundedItem] = [],
        commitments: [GroundedItem] = [],
        actionItems: [GroundedItem] = [],
        generatedAt: Date = Date()
    ) {
        self.overview = overview
        self.decisions = decisions
        self.commitments = commitments
        self.actionItems = actionItems
        self.generatedAt = generatedAt
    }
}

struct SpeakerTurnLine: Hashable, Sendable {
    var second: Int
    var speakerID: Int?
    var speaker: String
    var text: String
}

struct VoiceNote: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var updatedAt: Date?
    var archivedAt: Date?
    var audioFilename: String
    var transcript: String?
    var kind: Kind = .general
    var source: Source?
    var context: Context?
    var reminderID: String?
    var status: Status = .pendingTranscription
    var traceparent: String?
    var timedWords: [TranscriptWord]?
    var speakerNames: [Int: String]?
    var userNotes: String?
    var summary: MeetingSummary?

    enum Kind: String, Codable, Sendable {
        case podcastCapture
        case meeting
        case journal
        case workoutFeedback
        case general
    }

    enum Source: String, Codable, Sendable {
        case iPhone
        case watch
        case mac

        var title: String {
            switch self {
            case .iPhone: "iPhone"
            case .watch: "Apple Watch"
            case .mac: "Mac"
            }
        }
    }

    enum Status: String, Codable, Sendable {
        case pendingTranscription
        case transcribed
        case failed
    }

    struct Context: Codable, Hashable, Sendable {
        var episodeID: String?
        var episodeTitle: String?
        var podcastTitle: String?
        var timestamp: TimeInterval?
        var transcriptExcerpt: String?
        var eventID: String?
        var eventTitle: String?
        var eventStart: Date?
        var attendees: [String]?

        var anchorLine: String? {
            if let episodeTitle {
                let at = timestamp.map { " @ \(Self.clock($0))" } ?? ""
                let show = podcastTitle.map { "\($0) — " } ?? ""
                return "🎧 \(show)\(episodeTitle)\(at)"
            }
            if let eventTitle {
                let when = eventStart.map { " · \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
                return "🗓️ \(eventTitle)\(when)"
            }
            return nil
        }

        static func clock(_ s: TimeInterval) -> String {
            let h = Int(s) / 3600, m = (Int(s) % 3600) / 60, sec = Int(s) % 60
            return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
        }
    }

    var displayTitle: String {
        if let t = transcript, !t.isEmpty { return t }
        if let u = userNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !u.isEmpty { return u }
        switch status {
        case .pendingTranscription: return "Transcribing…"
        case .failed:               return "Voice note (couldn't transcribe)"
        case .transcribed:          return "Voice note"
        }
    }

    var displayHeader: String {
        if kind == .meeting, let title = context?.eventTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return displayTitle
    }

    var resolvedSpeakerLabels: [Int: String] {
        var labels = speakerNames ?? [:]
        guard let words = timedWords, !words.isEmpty else { return labels }
        var order: [Int] = []
        var seen = Set<Int>()
        for word in words {
            if let speaker = word.speaker, seen.insert(speaker).inserted { order.append(speaker) }
        }
        for (position, speaker) in order.enumerated() {
            let custom = labels[speaker]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            labels[speaker] = custom.isEmpty ? "Speaker \(position + 1)" : custom
        }
        return labels
    }

    func speakerTurns() -> [SpeakerTurnLine] {
        guard let words = timedWords, !words.isEmpty else {
            let text = transcript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { return [] }
            let defaultSpeaker = speakerNames?[0]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (defaultSpeaker?.isEmpty == false ? defaultSpeaker! : "Speaker 1")
            return [SpeakerTurnLine(second: 0, speakerID: 0, speaker: name, text: text)]
        }
        let labels = resolvedSpeakerLabels
        let defaultName = labels[0] ?? speakerNames?[0]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = (defaultName?.isEmpty == false ? defaultName! : "Speaker 1")
        let phrases = Phrase.segment(words)
        var lines: [SpeakerTurnLine] = []
        for phrase in phrases {
            let phraseText = words[phrase.range].map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phraseText.isEmpty else { continue }
            let speakerID = phrase.speaker
            let speakerName = speakerID.flatMap { labels[$0] } ?? fallbackName
            let second = max(0, Int(phrase.start.rounded(.down)))
            if let last = lines.last,
               last.speakerID == speakerID,
               last.speaker == speakerName,
               second - last.second < 30,
               last.text.count + phraseText.count + 1 <= 260 {
                lines[lines.count - 1].text += " " + phraseText
            } else {
                lines.append(SpeakerTurnLine(second: second, speakerID: speakerID, speaker: speakerName, text: phraseText))
            }
        }
        return lines
    }

    var syncDate: Date { updatedAt ?? createdAt }

    func isNewerForSync(than other: VoiceNote) -> Bool {
        (syncDate.timeIntervalSince1970 * 1000).rounded()
            > (other.syncDate.timeIntervalSince1970 * 1000).rounded()
    }

    var isWritten: Bool { audioFilename.isEmpty }

    var displaysAsWrittenNote: Bool { isWritten && timedWords?.isEmpty != false }

    private static let searchStopwords: Set<String> = [
        "and", "or", "the", "with", "for", "about", "from", "in", "on", "of", "to", "my", "me", "notes", "note"
    ]

    static func searchTokens(from query: String) -> [String] {
        var seen = Set<String>()
        return query
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .punctuationCharacters).lowercased() }
            .filter { $0.count >= 2 && !searchStopwords.contains($0) && seen.insert($0).inserted }
    }

    static func visibleMatches(in text: String, terms: [String]) -> [Range<String.Index>] {
        var matches: [Range<String.Index>] = []
        for term in terms where !term.isEmpty {
            var start = text.startIndex
            while start < text.endIndex,
                  let range = text.range(of: term, options: .caseInsensitive, range: start..<text.endIndex, locale: .current),
                  !range.isEmpty {
                matches.append(range)
                start = range.upperBound
            }
        }
        return matches
    }

    func matchesAllSearchTokens(_ tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return true }
        let haystack = [
            transcript,
            userNotes,
            context?.eventTitle,
            context?.episodeTitle,
            context?.podcastTitle,
            context?.transcriptExcerpt,
        ].compactMap { $0 }.joined(separator: " ")
        return tokens.allSatisfy { (haystack as NSString).localizedCaseInsensitiveContains($0) }
    }
}

extension VoiceNote {
    private enum CodingKeys: String, CodingKey {
        case id, createdAt, updatedAt, archivedAt, audioFilename, transcript, kind, source, context,
             reminderID, status, traceparent, timedWords, speakerNames, userNotes, summary
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        archivedAt = try c.decodeIfPresent(Date.self, forKey: .archivedAt)
        audioFilename = try c.decode(String.self, forKey: .audioFilename)
        transcript = try c.decodeIfPresent(String.self, forKey: .transcript)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .general
        source = try c.decodeIfPresent(Source.self, forKey: .source)
        context = try c.decodeIfPresent(Context.self, forKey: .context)
        reminderID = try c.decodeIfPresent(String.self, forKey: .reminderID)
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? .pendingTranscription
        traceparent = try c.decodeIfPresent(String.self, forKey: .traceparent)
        timedWords = try c.decodeIfPresent([TranscriptWord].self, forKey: .timedWords)
        speakerNames = try c.decodeIfPresent([Int: String].self, forKey: .speakerNames)
        userNotes = try c.decodeIfPresent(String.self, forKey: .userNotes)
        summary = try c.decodeIfPresent(MeetingSummary.self, forKey: .summary)
    }
}

enum NoteReminderLink {
    static func scheme(beta: Bool) -> String { beta ? "banananotebeta" : "banananote" }
    static func url(_ id: UUID, beta: Bool) -> URL {
        URL(string: "\(scheme(beta: beta))://note/\(id.uuidString)")!
    }
    static func noteID(_ url: URL, beta: Bool) -> UUID? {
        guard url.scheme == scheme(beta: beta), url.host == "note", url.query == nil,
              url.fragment == nil, url.pathComponents.count == 2 else { return nil }
        return UUID(uuidString: url.lastPathComponent)
    }
}
#endif

#if BANANA_MODULE_NOTES
import Foundation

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

    enum Kind: String, Codable, Sendable {
        case podcastCapture
        case journal
        case workoutFeedback
        case general
    }

    enum Source: String, Codable, Sendable {
        case iPhone
        case watch

        var title: String {
            switch self {
            case .iPhone: "iPhone"
            case .watch: "Apple Watch"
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

        var anchorLine: String? {
            guard let episodeTitle else { return nil }
            let at = timestamp.map { " @ \(Self.clock($0))" } ?? ""
            let show = podcastTitle.map { "\($0) — " } ?? ""
            return "🎧 \(show)\(episodeTitle)\(at)"
        }

        static func clock(_ s: TimeInterval) -> String {
            let h = Int(s) / 3600, m = (Int(s) % 3600) / 60, sec = Int(s) % 60
            return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
        }
    }

    var displayTitle: String {
        if let t = transcript, !t.isEmpty { return t }
        switch status {
        case .pendingTranscription: return "Transcribing…"
        case .failed:               return "Voice note (couldn't transcribe)"
        case .transcribed:          return "Voice note"
        }
    }

    var syncDate: Date { updatedAt ?? createdAt }

    func isNewerForSync(than other: VoiceNote) -> Bool {
        (syncDate.timeIntervalSince1970 * 1000).rounded()
            > (other.syncDate.timeIntervalSince1970 * 1000).rounded()
    }

    var isWritten: Bool { audioFilename.isEmpty }
}

extension VoiceNote {
    private enum CodingKeys: String, CodingKey {
        case id, createdAt, updatedAt, archivedAt, audioFilename, transcript, kind, source, context,
             reminderID, status, traceparent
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

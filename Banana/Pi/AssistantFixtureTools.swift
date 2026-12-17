#if BANANA_AI
#if DEBUG && BANANA_MODULE_NOTES
import Foundation

@MainActor
enum AssistantFixtureTools {
    static func execute(_ raw: String, directory: URL) throws -> String {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let request = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let name = request["name"] as? String, let args = request["arguments"] as? [String: Any] else {
            throw AssistantFailure(message: "Invalid diagnostic action")
        }
        let file = directory.appendingPathComponent("fixture-notes.json")
        var notes = (try? JSONDecoder().decode([VoiceNote].self, from: Data(contentsOf: file))) ?? []
        let value: Any
        switch name {
        case "create_note":
            guard let operation = request["operationId"] as? String, let id = UUID(uuidString: operation), let text = args["text"] as? String else {
                throw AssistantFailure(message: "Invalid diagnostic note")
            }
            if !notes.contains(where: { $0.id == id }) {
                notes.append(VoiceNote(id: id, audioFilename: "", transcript: text, status: .transcribed))
                try JSONEncoder().encode(notes).write(to: file, options: .atomic)
            }
            value = ["id": id.uuidString, "saved": true, "count": notes.count] as [String: Any]
        case "list_notes":
            let query = (args["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = (args["kind"] as? String).flatMap(VoiceNote.Kind.init(rawValue:))
            let eventID = args["eventId"] as? String
            let matching = notes.filter { note in
                if let kind, note.kind != kind { return false }
                if let eventID, !eventID.isEmpty, note.context?.eventID != eventID { return false }
                guard !query.isEmpty else { return true }
                return [note.transcript, note.userNotes, note.context?.eventTitle]
                    .compactMap { $0 }
                    .contains { $0.localizedCaseInsensitiveContains(query) }
            }
            value = [
                "notes": matching.map { AssistantCapabilities.noteSummaryPayload($0) },
                "totalCount": matching.count,
                "returnedCount": matching.count,
                "hasMore": false,
            ] as [String: Any]
        case "read_note":
            if let note = notes.first(where: { $0.id.uuidString == args["id"] as? String }) {
                let offset = max(0, args["offset"] as? Int ?? 0)
                let limit = min(60, max(1, args["limit"] as? Int ?? 40))
                value = AssistantCapabilities.noteDetailPayload(note, offset: offset, limit: limit)
            } else {
                value = ""
            }
        case "find_free_time":
            let calendar = Calendar.app
            let day = AssistantLocalDay.key("tomorrow", now: Date(), calendar: calendar)
            value = ["date": day, "timeZone": calendar.timeZone.identifier, "minimumMinutes": 30,
                     "windows": [["date": day, "start": "10:30", "end": "13:00"],
                                 ["date": day, "start": "14:00", "end": "15:30"]]] as [String: Any]
        case "day_plan":
            value = ["date": "2026-12-07", "timeZone": "America/New_York", "hasMore": false,
                     "isComplete": true, "sampleData": true,
                     "items": [["title": "Project review", "kind": "event", "hasScheduledTime": true,
                                "start": "2026-12-07T13:00:00Z", "end": "2026-12-07T13:30:00Z"]]] as [String: Any]
        default: throw AssistantFailure(message: "Unknown diagnostic action")
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]), as: UTF8.self)
    }
}
#endif

#endif

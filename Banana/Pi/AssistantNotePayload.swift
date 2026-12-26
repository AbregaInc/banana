#if BANANA_MODULE_NOTES
import Foundation

enum AssistantNotePayload {
    static func summary(_ note: VoiceNote, timeZone: TimeZone = .current) -> [String: Any] {
        let stamp = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: timeZone)
        let rawText = note.transcript ?? ""
        let speakerCount = Set(note.timedWords?.compactMap(\.speaker) ?? []).count
        var entry: [String: Any] = [
            "id": note.id.uuidString,
            "kind": note.kind.rawValue,
            "text": String(rawText.prefix(280)),
            "truncated": rawText.count > 280,
            "createdAt": note.createdAt.formatted(stamp),
            "hasTimedTranscript": !(note.timedWords?.isEmpty ?? true),
            "speakerCount": speakerCount,
            "hasSummary": note.summary != nil,
        ]
        if let eventID = note.context?.eventID { entry["eventId"] = eventID }
        if let eventTitle = note.context?.eventTitle { entry["eventTitle"] = eventTitle }
        if let eventStart = note.context?.eventStart { entry["eventStart"] = eventStart.formatted(stamp) }
        if let userNotes = note.userNotes, !userNotes.isEmpty {
            entry["userNotesPreview"] = String(userNotes.prefix(160))
        }
        return entry
    }

    static func detail(_ note: VoiceNote, offset: Int = 0, limit: Int = 40, timeZone: TimeZone = .current) -> [String: Any] {
        let stamp = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: timeZone)
        let text = note.transcript ?? ""
        var payload: [String: Any] = [
            "id": note.id.uuidString,
            "kind": note.kind.rawValue,
            "createdAt": note.createdAt.formatted(stamp),
            "text": String(text.prefix(2400)),
            "truncated": text.count > 2400,
        ]
        if let title = note.context?.eventTitle { payload["eventTitle"] = title }
        if let eventID = note.context?.eventID { payload["eventId"] = eventID }
        if let eventStart = note.context?.eventStart { payload["eventStart"] = eventStart.formatted(stamp) }
        if let attendees = note.context?.attendees, !attendees.isEmpty { payload["attendees"] = attendees }
        if let userNotes = note.userNotes, !userNotes.isEmpty { payload["userNotes"] = userNotes }
        if let speakerNames = note.speakerNames, !speakerNames.isEmpty {
            payload["speakerNames"] = Dictionary(uniqueKeysWithValues: speakerNames.map { (String($0.key), $0.value) })
        }
        if let summary = note.summary {
            func encodeItems(_ items: [GroundedItem]) -> [[String: Any]] {
                items.map { item in
                    var dict: [String: Any] = ["text": item.text]
                    if let speaker = item.speaker { dict["speaker"] = speaker }
                    if let timestamp = item.timestamp { dict["second"] = Int(timestamp.rounded(.down)) }
                    return dict
                }
            }
            payload["summary"] = [
                "overview": summary.overview,
                "decisions": encodeItems(summary.decisions),
                "commitments": encodeItems(summary.commitments),
                "actionItems": encodeItems(summary.actionItems),
            ] as [String: Any]
        }
        let allTurns = note.speakerTurns()
        if !allTurns.isEmpty {
            let safeOffset = max(0, min(offset, allTurns.count))
            let slice = Array(allTurns.dropFirst(safeOffset).prefix(max(1, limit)))
            payload["turns"] = slice.map { [$0.second, $0.speaker, $0.text] as [Any] }
            payload["totalTurns"] = allTurns.count
            payload["turnOffset"] = safeOffset
            payload["hasMoreTurns"] = safeOffset + slice.count < allTurns.count
        }
        return payload
    }
}
#endif

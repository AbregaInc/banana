#if BANANA_MODULE_NOTES
import Foundation

final class NoteQueryCache {
    private struct Key: Hashable {
        let search: String
        let archived: Bool
        var filter: LiveFilter?
        var day: Date?
        var kind: VoiceNote.Kind?
        var eventID: String?
    }
    private var results: [Key: [VoiceNote]] = [:]
    private var search = ""
    private var locale = Locale.current.identifier

    func invalidate() { results.removeAll(keepingCapacity: true) }

    func matching(_ notes: [VoiceNote], search query: String, archived: Bool,
                  filter: LiveFilter? = nil, kind: VoiceNote.Kind? = nil, eventID: String? = nil) -> [VoiceNote] {
        if locale != Locale.current.identifier {
            locale = Locale.current.identifier
            invalidate()
        }
        if !query.isEmpty && query != search {
            results = results.filter { $0.key.search.isEmpty }
            search = query
        }
        let key = Key(search: query, archived: archived, filter: filter,
                      day: filter?.interval()?.start, kind: kind, eventID: eventID)
        if results.count >= 4 && results[key] == nil { results.removeAll(keepingCapacity: true) }
        if let result = results[key] { return result }
        let match = filter?.predicate()
        let result = notes.filter { note in
            guard (note.archivedAt != nil) == archived else { return false }
            if let kind, note.kind != kind { return false }
            if let eventID, !eventID.isEmpty, note.context?.eventID != eventID { return false }
            if let value = filter?.value("archived"), (value == "true") != archived { return false }
            if filter?.isEmpty == true { return true }
            if let match {
                let text = [note.transcript, note.context?.episodeTitle, note.context?.podcastTitle,
                            note.context?.transcriptExcerpt, note.context?.eventTitle, note.userNotes]
                    .compactMap { $0 }.joined(separator: "\n")
                return match(note.createdAt, text, nil, nil)
            }
            guard !query.isEmpty else { return true }
            return note.transcript.map { ($0 as NSString).localizedCaseInsensitiveContains(query) } == true
                || note.context?.episodeTitle.map { ($0 as NSString).localizedCaseInsensitiveContains(query) } == true
                || note.context?.podcastTitle.map { ($0 as NSString).localizedCaseInsensitiveContains(query) } == true
                || note.context?.transcriptExcerpt.map { ($0 as NSString).localizedCaseInsensitiveContains(query) } == true
                || note.context?.eventTitle.map { ($0 as NSString).localizedCaseInsensitiveContains(query) } == true
                || note.userNotes.map { ($0 as NSString).localizedCaseInsensitiveContains(query) } == true
        }
        results[key] = result
        return result
    }
}
#endif

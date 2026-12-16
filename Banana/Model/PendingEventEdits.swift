import Foundation

@MainActor
final class PendingEventEditStore {
    private(set) var edits: [String: PendingEventEdit] = [:]

    func begin(_ edit: PendingEventEdit) { edits[edit.eventID] = edit }
    func markWritten(_ eventID: String) { edits[eventID]?.isWritten = true }
    func end(_ eventID: String) { edits[eventID] = nil }

    var signature: String {
        edits.keys.sorted().map { key in
            let edit = edits[key]
            return "\(key)|\(edit?.isWritten == true ? "1" : "0")\(edit?.isFailed == true ? "!" : "")\(edit?.response?.rawValue ?? "")"
        }.joined(separator: ",")
    }

    func applied(to occurrences: [Occurrence]) -> [Occurrence] {
        Self.apply(edits, to: occurrences)
    }

    static func apply(_ edits: [String: PendingEventEdit], to occurrences: [Occurrence]) -> [Occurrence] {
        guard !edits.isEmpty else { return occurrences }
        return occurrences.map { occurrence in
            guard let id = occurrence.externalEventID, let edit = edits[id] else { return occurrence }
            var edited = occurrence
            if let title = edit.title { edited.title = title }
            if let start = edit.start { edited.start = start }
            if let end = edit.end { edited.end = end }
            if edit.isFailed { edited.syncState = .failed } else if !edit.isWritten { edited.syncState = .syncing }
            if var meeting = edited.meeting {
                if let title = edit.title { meeting.title = title }
                if let start = edit.start { meeting.start = start }
                if let end = edit.end { meeting.end = end }
                if let location = edit.location { meeting.address = location.isEmpty ? nil : location }
                if let response = edit.response { meeting.myResponse = response }
                edited.meeting = meeting
            }
            return edited
        }
    }
}

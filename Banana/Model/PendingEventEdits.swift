import Foundation

struct PendingEventEdit: Equatable {
    let eventID: String
    var title: String
    var start: Date
    var end: Date
    var location: String
    var isWritten: Bool = false
}

@MainActor
final class PendingEventEditStore {
    private(set) var edits: [String: PendingEventEdit] = [:]

    func begin(_ edit: PendingEventEdit) { edits[edit.eventID] = edit }
    func markWritten(_ eventID: String) { edits[eventID]?.isWritten = true }
    func end(_ eventID: String) { edits[eventID] = nil }

    var signature: String {
        edits.keys.sorted().map { "\($0)|\(edits[$0]?.isWritten == true ? "1" : "0")" }.joined(separator: ",")
    }

    func applied(to occurrences: [Occurrence]) -> [Occurrence] {
        Self.apply(edits, to: occurrences)
    }

    static func apply(_ edits: [String: PendingEventEdit], to occurrences: [Occurrence]) -> [Occurrence] {
        guard !edits.isEmpty else { return occurrences }
        return occurrences.map { occurrence in
            guard let id = occurrence.externalEventID, let edit = edits[id] else { return occurrence }
            var edited = occurrence
            edited.title = edit.title
            edited.start = edit.start
            edited.end = edit.end
            if !edit.isWritten { edited.syncState = .syncing }
            if var meeting = edited.meeting {
                meeting.title = edit.title
                meeting.start = edit.start
                meeting.end = edit.end
                meeting.address = edit.location.isEmpty ? nil : edit.location
                edited.meeting = meeting
            }
            return edited
        }
    }
}

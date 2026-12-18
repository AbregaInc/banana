import Foundation

struct PendingEventEdit: Equatable {
    let eventID: String
    var title: String? = nil
    var start: Date? = nil
    var end: Date? = nil
    var location: String? = nil
    var response: MeetingResponse? = nil
    var isWritten: Bool = false
    var isFailed: Bool = false
}

extension PendingEventEdit {
    var isPending: Bool { !isFailed && !isWritten }

    func applied(to fields: GoogleEventPatch.Fields) -> GoogleEventPatch.Fields {
        guard !isFailed else { return fields }
        var shown = fields
        if let title { shown.title = title }
        if let start { shown.start = start }
        if let end { shown.end = end }
        if let location { shown.location = location }
        return shown
    }
}

enum CalendarChange: Codable, Sendable, Equatable {
    case delete(Delete)
    case reply(Reply)
    case edit(Edit)
    case invitation(Invitation)

    struct Delete: Codable, Sendable, Equatable {
        var eventID: String
        var title: String
        var start: Date
        var span: CalendarEditSpan
    }

    struct Reply: Codable, Sendable, Equatable {
        var eventID: String
        var title: String
        var response: GoogleCalendarRSVP
        var account: String?
    }

    struct Edit: Codable, Sendable, Equatable {
        var eventID: String
        var title: String
        var start: Date
        var end: Date
        var location: String
        var saved: String
        var request: Data
    }

    struct Invitation: Codable, Sendable, Equatable {
        var account: String
        var uid: String
        var recurrenceID: String?
        var sequence: Int?
        var title: String
        var response: GoogleCalendarRSVP
        var attendee: String
        var organizer: String
        var organizerName: String?
        var subject: String
        var note: String
        var calendar: String
        var copy: Data?

        var key: String { Self.key(account: account, uid: uid, recurrenceID: recurrenceID) }

        static func key(account: String, uid: String, recurrenceID: String?) -> String {
            "invitation:" + account.lowercased() + "\n" + uid + (recurrenceID.map { "\n" + $0 } ?? "")
        }
    }

    var eventID: String {
        switch self {
        case .delete(let delete): delete.eventID
        case .reply(let reply): reply.eventID
        case .edit(let edit): edit.eventID
        case .invitation(let invitation): invitation.key
        }
    }

    var title: String {
        switch self {
        case .delete(let delete): delete.title
        case .reply(let reply): reply.title
        case .edit(let edit): edit.title
        case .invitation(let invitation): invitation.title
        }
    }
}

enum CalendarChangeRules {
    typealias Entry = PendingChange<CalendarChange>

    static func hidden(_ entries: [Entry]) -> Set<String> {
        Set(entries.compactMap { entry in
            guard !entry.isFailed else { return nil }
            switch entry.change {
            case .delete(let delete): return delete.span.hiding(delete.eventID, start: delete.start)
            case .reply(let reply): return reply.response == .declined ? reply.eventID : nil
            case .edit, .invitation: return nil
            }
        })
    }

    static func overlays(_ entries: [Entry], written: Set<UUID> = [], moves: [CalendarMoveIntent] = [],
                         refusedMoves: Set<UUID> = []) -> [String: PendingEventEdit] {
        enum Step { case change(Entry), move(CalendarMoveIntent) }
        let steps = entries.map { ($0.createdAt, Step.change($0)) } + moves.map { ($0.createdAt, Step.move($0)) }
        let ordered = steps.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }
        var result: [String: PendingEventEdit] = [:]
        for (_, (_, step)) in ordered {
            switch step {
            case .change(let entry): apply(entry, written: written, to: &result)
            case .move(let move): apply(move, refused: refusedMoves.contains(move.id), to: &result)
            }
        }
        return result
    }

    private static func apply(_ entry: Entry, written: Set<UUID>, to result: inout [String: PendingEventEdit]) {
        let id = entry.change.eventID
        var overlay = result[id] ?? PendingEventEdit(eventID: id, isWritten: true)
        switch entry.change {
        case .delete:
            guard entry.isFailed else { return }
        case .invitation:
            return
        case .reply(let reply) where reply.response == .declined:
            guard entry.isFailed else { return }
        case .reply(let reply):
            overlay.response = reply.response == .accepted ? .accepted : .tentative
        case .edit(let edit):
            guard !entry.isFailed else { break }
            overlay.title = edit.title
            overlay.start = edit.start
            overlay.end = edit.end
            overlay.location = edit.location
        }
        overlay.isFailed = overlay.isFailed || entry.isFailed
        overlay.isWritten = overlay.isWritten && !entry.isFailed && written.contains(entry.id)
        result[id] = overlay
    }

    private static func apply(_ move: CalendarMoveIntent, refused: Bool, to result: inout [String: PendingEventEdit]) {
        var overlay = result[move.eventID] ?? PendingEventEdit(eventID: move.eventID)
        if refused {
            overlay.isFailed = true
        } else {
            overlay.start = move.destination
            overlay.end = move.originalEnd.map { move.destination.addingTimeInterval($0.timeIntervalSince(move.originalStart)) }
        }
        overlay.isWritten = false
        result[move.eventID] = overlay
    }

    static func supersedes(_ incoming: CalendarChange) -> (CalendarChange) -> Bool {
        { existing in
            guard existing.eventID == incoming.eventID else { return false }
            switch (existing, incoming) {
            case (.reply, .reply), (.edit, .edit), (.invitation, .invitation): return true
            default: return false
            }
        }
    }

    static func needingAttention(_ entries: [Entry]) -> [Entry] {
        entries.filter { $0.isFailed || $0.isRetrying }
    }

    static func describe(_ change: CalendarChange) -> String {
        switch change {
        case .delete(let delete):
            delete.span == .futureEvents ? "Delete this and following" : "Delete"
        case .reply(let reply): describe(reply.response)
        case .invitation(let invitation): describe(invitation.response)
        case .edit: "Save changes"
        }
    }

    private static func describe(_ response: GoogleCalendarRSVP) -> String {
        switch response {
        case .accepted: "Reply Yes"
        case .tentative: "Reply Maybe"
        case .declined: "Reply No"
        }
    }

    static func answer(account: String, uid: String, recurrenceID: String?, eventID: String?,
                       in entries: [Entry]) -> GoogleCalendarRSVP? {
        let key = CalendarChange.Invitation.key(account: account, uid: uid, recurrenceID: recurrenceID)
        return entries.last { entry in
            guard !entry.isFailed else { return false }
            return switch entry.change {
            case .invitation(let invitation): invitation.key == key
            case .reply(let reply): eventID != nil && reply.eventID == eventID
            case .delete, .edit: false
            }
        }.flatMap { entry in
            switch entry.change {
            case .invitation(let invitation): invitation.response
            case .reply(let reply): reply.response
            case .delete, .edit: nil
            }
        }
    }

    static func failure(_ change: CalendarChange, reason: String) -> String {
        let name = "\u{201C}\(change.title)\u{201D}"
        switch change {
        case .delete: return "Couldn\u{2019}t delete \(name): \(reason)"
        case .reply: return "Couldn\u{2019}t reply to \(name): \(reason)"
        case .invitation: return "Couldn\u{2019}t finish replying to \(name): \(reason)"
        case .edit: return "Couldn\u{2019}t save \(name): \(reason)"
        }
    }

    static func deleted(title: String, span: CalendarEditSpan) -> String {
        span == .futureEvents
            ? "Deleted \u{201C}\(title)\u{201D} and what follows"
            : "Deleted \u{201C}\(title)\u{201D}"
    }

    static func barTitle(moves: Int, entries: [Entry], moveProblem: Bool) -> String? {
        let attention = needingAttention(entries)
        let count = moves + attention.count
        guard count > 0 else { return moveProblem ? "Calendar move recovery needs attention" : nil }
        return attention.contains(where: \.isFailed) || moveProblem
            ? "Calendar changes not saved (\(count))"
            : "Calendar changes (\(count))"
    }
}

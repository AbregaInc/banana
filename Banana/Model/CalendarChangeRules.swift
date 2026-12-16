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

enum CalendarChange: Codable, Sendable, Equatable {
    case delete(Delete)
    case reply(Reply)
    case edit(Edit)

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

    var eventID: String {
        switch self {
        case .delete(let delete): delete.eventID
        case .reply(let reply): reply.eventID
        case .edit(let edit): edit.eventID
        }
    }

    var title: String {
        switch self {
        case .delete(let delete): delete.title
        case .reply(let reply): reply.title
        case .edit(let edit): edit.title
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
            case .edit: return nil
            }
        })
    }

    static func overlays(_ entries: [Entry], written: Set<UUID> = []) -> [String: PendingEventEdit] {
        var result: [String: PendingEventEdit] = [:]
        for entry in entries {
            let id = entry.change.eventID
            var overlay = result[id] ?? PendingEventEdit(eventID: id, isWritten: true)
            switch entry.change {
            case .delete:
                guard entry.isFailed else { continue }
            case .reply(let reply) where reply.response == .declined:
                guard entry.isFailed else { continue }
            case .reply(let reply):
                overlay.response = reply.response == .accepted ? .accepted : .tentative
            case .edit(let edit):
                overlay.title = edit.title
                overlay.start = edit.start
                overlay.end = edit.end
                overlay.location = edit.location
            }
            overlay.isFailed = overlay.isFailed || entry.isFailed
            overlay.isWritten = overlay.isWritten && !entry.isFailed && written.contains(entry.id)
            result[id] = overlay
        }
        return result
    }

    static func supersedes(_ incoming: CalendarChange) -> (CalendarChange) -> Bool {
        { existing in
            guard existing.eventID == incoming.eventID else { return false }
            switch (existing, incoming) {
            case (.reply, .reply), (.edit, .edit): return true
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
        case .reply(let reply):
            switch reply.response {
            case .accepted: "Reply Yes"
            case .tentative: "Reply Maybe"
            case .declined: "Reply No"
            }
        case .edit: "Save changes"
        }
    }

    static func failure(_ change: CalendarChange, reason: String) -> String {
        let name = "\u{201C}\(change.title)\u{201D}"
        switch change {
        case .delete: return "Couldn\u{2019}t delete \(name): \(reason)"
        case .reply: return "Couldn\u{2019}t reply to \(name): \(reason)"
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

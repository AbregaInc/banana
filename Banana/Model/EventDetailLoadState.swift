import Foundation

enum DetailsLoadState: Equatable, Sendable {
    case loading
    case loaded
    case failed(String)

    static let fallbackErrorMessage = "Couldn\u{2019}t load event details."

    static func canEdit(detailsCanEditPersonal: Bool?) -> Bool {
        detailsCanEditPersonal == true
    }

    static func afterFailure(_ error: Error, isCancelled: Bool = false) -> DetailsLoadState? {
        if isCancelled || error is CancellationError { return nil }
        if let urlError = error as? URLError, urlError.code == .cancelled { return nil }
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(message.isEmpty ? fallbackErrorMessage : message)
    }
}

struct EventDetailLoadKey: Equatable, Sendable {
    let meetingID: String
    let attempt: Int
}

enum EventDetailLoadOverride: Equatable, Sendable {
    case loadedWithoutDetails(notes: AttributedString? = nil)
}

struct EventDetailLoadTracker<Details: Sendable>: Sendable {
    private(set) var details: Details?
    private(set) var loadState: DetailsLoadState = .loading
    private(set) var notesText: AttributedString?

    mutating func beginLoad() {
        details = nil
        notesText = nil
        loadState = .loading
    }

    mutating func finishLoad(_ loaded: Details, notes: AttributedString? = nil) {
        details = loaded
        notesText = notes
        loadState = .loaded
    }

    mutating func markLoadedWithoutDetails(notes: AttributedString? = nil) {
        notesText = notes
        loadState = .loaded
    }

    mutating func failLoad(_ error: Error, isCancelled: Bool = false) {
        guard let next = DetailsLoadState.afterFailure(error, isCancelled: isCancelled) else { return }
        details = nil
        notesText = nil
        loadState = next
    }

    @MainActor
    static func reload(
        override: EventDetailLoadOverride? = nil,
        fetch: () async throws -> Details,
        notes: (Details) -> AttributedString? = { _ in nil },
        apply: ((inout EventDetailLoadTracker<Details>) -> Void) -> Void
    ) async {
        apply { $0.beginLoad() }
        if let override {
            switch override {
            case .loadedWithoutDetails(let previewNotes):
                apply { $0.markLoadedWithoutDetails(notes: previewNotes) }
            }
            return
        }
        do {
            let loaded = try await fetch()
            guard !Task.isCancelled else { return }
            let renderedNotes = notes(loaded)
            apply { $0.finishLoad(loaded, notes: renderedNotes) }
        } catch {
            let cancelled = Task.isCancelled
            apply { $0.failLoad(error, isCancelled: cancelled) }
        }
    }
}

enum InvitationReplyFailure: LocalizedError, Equatable, Sendable {
    case notInCalendar
    case couldNotSave

    var errorDescription: String? {
        switch self {
        case .notInCalendar:
            return "That event is no longer in your calendar."
        case .couldNotSave:
            return "Couldn\u{2019}t save your decline on this device."
        }
    }
}

enum InvitationReplyDecline {
    static func run(_ meeting: MeetingInfo, accountEmail: String? = nil,
                    enqueue: (_ eventID: String, _ title: String, _ accountEmail: String?) -> UUID?) throws {
        guard let id = meeting.eventID else { throw InvitationReplyFailure.notInCalendar }
        guard enqueue(id, meeting.title, accountEmail) != nil else { throw InvitationReplyFailure.couldNotSave }
    }
}

struct EventRSVPSelectionState: Equatable, Sendable {
    struct Snapshot: Equatable, Sendable {
        let reply: MeetingResponse?
        let declined: Bool
        let generation: Int
    }

    private(set) var reply: MeetingResponse?
    private(set) var declined = false
    private(set) var isPending = false
    private var generation = 0

    var hasSelection: Bool { reply != nil || declined }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reply == rhs.reply && lhs.declined == rhs.declined && lhs.isPending == rhs.isPending
    }

    func isSelected(_ rsvp: GoogleCalendarRSVP, fallback: MeetingResponse?) -> Bool {
        switch rsvp {
        case .declined:
            return declined
        case .accepted:
            return !declined && (reply ?? fallback) == .accepted
        case .tentative:
            return !declined && (reply ?? fallback) == .tentative
        }
    }

    @discardableResult
    mutating func begin(_ rsvp: GoogleCalendarRSVP) -> Snapshot {
        isPending = true
        let previousReply = reply
        let previousDeclined = declined
        generation += 1
        switch rsvp {
        case .accepted:
            declined = false
            reply = .accepted
        case .tentative:
            declined = false
            reply = .tentative
        case .declined:
            declined = true
            reply = nil
        }
        return Snapshot(reply: previousReply, declined: previousDeclined, generation: generation)
    }

    mutating func confirm(_ snapshot: Snapshot) {
        guard isPending, generation == snapshot.generation else { return }
        isPending = false
    }

    mutating func rollback(to snapshot: Snapshot) {
        guard isPending, generation == snapshot.generation else { return }
        isPending = false
        reply = snapshot.reply
        declined = snapshot.declined
    }

    mutating func reset() {
        isPending = false
        generation += 1
        reply = nil
        declined = false
    }
}

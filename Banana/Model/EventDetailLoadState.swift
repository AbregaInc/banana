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

struct EventDetailLoadTracker<Details: Sendable>: Sendable {
    private(set) var details: Details?
    private(set) var loadState: DetailsLoadState = .loading

    mutating func beginLoad() {
        details = nil
        loadState = .loading
    }

    mutating func finishLoad(_ loaded: Details) {
        details = loaded
        loadState = .loaded
    }

    mutating func markLoadedWithoutDetails() {
        loadState = .loaded
    }

    mutating func failLoad(_ error: Error, isCancelled: Bool = false) {
        guard let next = DetailsLoadState.afterFailure(error, isCancelled: isCancelled) else { return }
        details = nil
        loadState = next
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

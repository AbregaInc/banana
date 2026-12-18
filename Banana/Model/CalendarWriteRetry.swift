import Foundation

enum GoogleCalendarError: LocalizedError {
    case notConnected
    case permissionMissing
    case noPresentationContext
    case malformedResponse
    case eventUnavailable
    case notEditable
    case changedElsewhere
    case notYours
    case api(status: Int, message: String?)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "Connect Google Calendar in Banana Settings and try again."
        case .permissionMissing:
            return "Google Calendar permission wasn’t granted. Reconnect the account in Settings and allow both calendar permissions."
        case .noPresentationContext:
            return "Banana couldn’t open Google sign-in. Bring the app window forward and try again."
        case .malformedResponse:
            return "Google Calendar returned data Banana couldn’t read."
        case .eventUnavailable:
            return "That Google Calendar event is no longer available."
        case .notEditable:
            return "Banana keeps this block up to date itself, so it can\u{2019}t be edited."
        case .notYours:
            return "Only the organizer can change this event\u{2019}s time."
        case .changedElsewhere:
            return "This event changed in Google Calendar since you opened it. Open it again to see the change, then make yours."
        case .api(let status, let message):
            if status == 403 {
                return message ?? "Google Calendar denied this request. Confirm the Calendar API and OAuth scopes are enabled in Google Cloud."
            }
            if status == 401 { return "Google refused Banana’s sign-in for this calendar. Reconnect the account in Settings." }
            return message ?? "Google Calendar request failed (\(status))."
        }
    }

    static func isStale(_ error: Error) -> Bool {
        if case .changedElsewhere? = error as? GoogleCalendarError { return true }
        return false
    }
}

struct CloudOperationHeld: LocalizedError, Equatable {
    var seconds: TimeInterval
    var reason: String

    var errorDescription: String? { "Banana is still finishing this change." }
}

struct CloudOperationHolds: Equatable {
    static let serviceLease: TimeInterval = 60
    static let margin: TimeInterval = 5

    private var until: [String: Date] = [:]

    mutating func remaining(_ key: String, at now: Date) -> TimeInterval? {
        until = until.filter { $0.value > now }
        return until[key].map { $0.timeIntervalSince(now) }
    }

    mutating func unanswered(_ key: String, after error: Error, sentAt: Date, now: Date) -> TimeInterval? {
        let end = sentAt.addingTimeInterval(Self.serviceLease + Self.margin)
        guard Self.mayHaveArrived(error), end > now else {
            until[key] = nil
            return nil
        }
        until[key] = end
        return end.timeIntervalSince(now)
    }

    mutating func answered(_ key: String, status: Int, settled: Bool, now: Date) -> TimeInterval? {
        guard status == 409, !settled else {
            until[key] = nil
            return nil
        }
        let wait = Self.serviceLease + Self.margin
        until[key] = now.addingTimeInterval(wait)
        return wait
    }

    static func mayHaveArrived(_ error: Error) -> Bool {
        if error is CloudCalendarSnapshot.Failure { return false }
        guard let failure = error as? URLError else { return true }
        switch failure.code {
        case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .internationalRoamingOff, .dataNotAllowed, .callIsActive, .secureConnectionFailed,
             .appTransportSecurityRequiresSecureConnection, .badURL, .unsupportedURL:
            return false
        default:
            return true
        }
    }
}

enum CalendarWriteOutcome {
    static func result(of error: Error, goneMeansDone: Bool = false) -> PendingChangeResult {
        if let held = error as? CloudOperationHeld {
            return .held(held.localizedDescription, seconds: held.seconds)
        }
        if let failure = error as? GoogleCalendarError, case .api(let status, let message) = failure {
            if goneMeansDone, status == 404 || status == 410 { return .done }
            let rateLimited = status == 403 && (message ?? "").localizedCaseInsensitiveContains("rate limit")
            if status == 408 || status == 429 || status >= 500 || rateLimited {
                return .temporary(error.localizedDescription)
            }
        }
        if let failure = error as? CloudCalendarSnapshot.Failure {
            switch failure {
            case .unavailable, .contextChanged: return .temporary(error.localizedDescription)
            case .signedOut, .invalidWindow, .unsupportedResponse: break
            }
        }
        return PendingChangeRules.result(of: error)
    }
}

extension CloudCalendarSnapshot.Failure {
    static func withoutSession(signedIn: Bool, provingAgain: Bool) -> Self {
        if signedIn { return .unavailable }
        return provingAgain ? .contextChanged : .signedOut
    }
}

enum CalendarWriteJournal {
    enum Phase: String { case saved, sending, sent, failed, retry }

    struct Line: Equatable {
        var event: String
        var detail: String
    }

    static func line(_ phase: Phase, kind: String, operation: UUID, event: String?,
                     status: String? = nil, next: Date? = nil, now: Date = Date()) -> Line {
        var parts = [kind, "op", short(operation), "event", shortEvent(event)]
        if let status { parts.append(status) }
        if let next { parts.append("next \(max(0, Int(next.timeIntervalSince(now).rounded())))s") }
        return Line(event: "📅 change \(phase.rawValue)", detail: parts.joined(separator: " "))
    }

    static func line(after result: PendingChangeResult, kind: String, operation: UUID, event: String?,
                     status: String?, next: Date?, now: Date = Date()) -> Line {
        switch result {
        case .done: line(.sent, kind: kind, operation: operation, event: event, status: "ok", now: now)
        case .temporary, .held: line(.retry, kind: kind, operation: operation, event: event,
                                    status: status, next: next, now: now)
        case .refused: line(.failed, kind: kind, operation: operation, event: event, status: status, now: now)
        }
    }

    static func line(_ progress: CalendarMoveRecoveryStore.Progress, move: CalendarMoveIntent,
                     now: Date = Date()) -> Line {
        switch progress {
        case .saved: line(.saved, kind: "move", operation: move.id, event: move.eventID, now: now)
        case .sending: line(.sending, kind: "move", operation: move.id, event: move.eventID, now: now)
        case .sent: line(.sent, kind: "move", operation: move.id, event: move.eventID, status: "ok", now: now)
        case .retry(let status, let next):
            line(.retry, kind: "move", operation: move.id, event: move.eventID, status: status, next: next, now: now)
        case .failed(let status):
            line(.failed, kind: "move", operation: move.id, event: move.eventID, status: status, now: now)
        }
    }

    static func short(_ id: UUID) -> String { String(id.uuidString.lowercased().prefix(8)) }

    static func shortEvent(_ id: String?) -> String {
        guard let id, !id.isEmpty else { return "-" }
        let raw = GoogleCalendarIDs.rawEventRoute(from: id)?.eventID ?? id
        let local = raw.split(separator: "@").first.map(String.init) ?? raw
        guard let cut = local.lastIndex(of: "_") else { return String(local.prefix(8)) }
        return String(local[..<cut].prefix(8)) + "_" + String(local[local.index(after: cut)...].prefix(8))
    }

    static func status(of error: Error) -> String {
        switch error {
        case let held as CloudOperationHeld:
            return held.reason
        case let failure as GoogleCalendarError:
            switch failure {
            case .api(let status, _): return String(status)
            case .changedElsewhere: return "412"
            case .notConnected: return "not-connected"
            case .permissionMissing: return "no-permission"
            case .noPresentationContext: return "no-window"
            case .malformedResponse: return "unreadable"
            case .eventUnavailable: return "gone"
            case .notEditable, .notYours: return "not-allowed"
            }
        case let failure as CloudCalendarSnapshot.Failure:
            switch failure {
            case .unavailable: return "unreachable"
            case .contextChanged: return "context-changed"
            case .signedOut: return "signed-out"
            case .invalidWindow, .unsupportedResponse: return "unreadable"
            }
        case let failure as URLError:
            switch failure.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return "offline"
            case .timedOut: return "timeout"
            default: return "network \(failure.code.rawValue)"
            }
        case is CancellationError:
            return "cancelled"
        default:
            return String(describing: type(of: error))
        }
    }
}

extension CalendarChange {
    var journalKind: String {
        switch self {
        case .delete: "delete"
        case .reply: "reply"
        case .edit: "edit"
        case .invitation: "invite"
        }
    }

    var journalEvent: String {
        if case .invitation(let invitation) = self { return invitation.uid }
        return eventID
    }
}

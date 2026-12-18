#if !BANANA_PUBLIC
import CryptoKit
import Foundation

enum MailInviteRoute: Equatable {
    struct Copy: Equatable {
        var calendarID: String
        var eventID: String
    }

    case google(calendarID: String, eventID: String)
    case email(copy: Copy?)
    case emailOnly
    case cancelled

    static func decide(_ found: [(calendarID: String, events: [GoogleEvent])], recurrenceID: String?,
                       sequence: Int) -> MailInviteRoute {
        var copy: Copy?
        var cancelled = false, removed = false
        for (calendarID, events) in found {
            for event in MailInviteEvent.candidates(events, recurrenceID: recurrenceID) where event.status != "cancelled" {
                guard let id = event.id else { continue }
                if MailInviteEvent.isCopy(event) {
                    if copy == nil { copy = Copy(calendarID: calendarID, eventID: id) }
                } else if event.attendees?.contains(where: { $0.selfAttendee == true }) == true {
                    return .google(calendarID: calendarID, eventID: id)
                }
            }
            if let cancellation = MailInviteEvent.cancellation(events, recurrenceID: recurrenceID) {
                if MailInviteEvent.cancels(cancellation, sequence: sequence) { cancelled = true } else { removed = true }
            }
        }
        if cancelled { return .cancelled }
        return removed && copy == nil ? .emailOnly : .email(copy: copy)
    }
}

struct MailInviteDelivery {
    typealias Found = [(calendarID: String, events: [GoogleEvent])]

    var find: @MainActor (_ account: String, _ uid: String) async throws -> Found?
    var respond: @MainActor (_ account: String, _ calendarID: String, _ eventID: String,
                             _ response: GoogleCalendarRSVP) async throws -> Void
    var mail: @MainActor (_ account: String, _ request: GmailDraftMutation) async throws -> Data
    var importCopy: @MainActor (_ account: String, _ calendarID: String, _ body: Data) async throws -> Void
    var answerCopy: @MainActor (_ account: String, _ calendarID: String, _ eventID: String, _ attendee: String,
                                _ response: GoogleCalendarRSVP) async throws -> Void
    var calendarOutcome: (Error) -> PendingChangeResult

    @MainActor
    func deliver(_ answer: CalendarChange.Invitation, id: UUID, age: TimeInterval) async -> PendingChangeResult {
        Self.settled(await attempt(answer, id: id, age: age), age: age)
    }

    @MainActor
    private func attempt(_ answer: CalendarChange.Invitation, id: UUID, age: TimeInterval) async -> PendingChangeResult {
        let found: Found?
        do { found = try await find(answer.account, answer.uid) } catch { return calendarOutcome(error) }
        let route = found.map { MailInviteRoute.decide($0, recurrenceID: answer.recurrenceID, sequence: answer.sequence ?? 0) }
        switch route ?? .emailOnly {
        case .cancelled:
            return .refused("the event was cancelled")
        case .google(let calendarID, let eventID):
            do { try await respond(answer.account, calendarID, eventID, answer.response) } catch { return calendarOutcome(error) }
            return .done
        case .emailOnly:
            return await sendReply(answer, id: id, age: age)
        case .email(let copy):
            let replied = await sendReply(answer, id: id, age: age)
            guard replied == .done else { return replied }
            do {
                if let copy {
                    try await answerCopy(answer.account, copy.calendarID, copy.eventID, answer.attendee, answer.response)
                } else if let body = answer.copy {
                    try await importCopy(answer.account, answer.account, body)
                }
            } catch {
                guard case .refused(let reason) = calendarOutcome(error) else { return calendarOutcome(error) }
                return .refused("the reply was sent, but it couldn\u{2019}t be added to your calendar (\(reason))")
            }
            return .done
        }
    }

    static func composition(_ answer: CalendarChange.Invitation) -> GmailDraftComposition {
        GmailDraftComposition(from: .init(address: answer.account, name: nil),
                              to: [.init(address: answer.organizer, name: answer.organizerName)], cc: [], bcc: [],
                              subject: answer.subject, plain: answer.note, html: "", attachments: [],
                              inReplyTo: nil, references: nil, threadID: nil,
                              calendar: .init(method: "REPLY", content: answer.calendar))
    }

    static func operation(_ id: UUID, _ step: String) -> String {
        var bytes = Array(SHA256.hash(data: Data((id.uuidString.lowercased() + ":" + step).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
            .uuidString.lowercased()
    }

    static let retryWindow: TimeInterval = 7 * 24 * 60 * 60

    static let unconfirmed = "Outcome is not confirmed."

    static let retryableConflicts = [
        "Operation is still running.",
        "An earlier operation on this item is still unresolved.",
        "Outcome changed; read the operation again.",
        "Operation ownership changed before dispatch.",
    ]

    static func settled(_ result: PendingChangeResult, age: TimeInterval) -> PendingChangeResult {
        guard age >= retryWindow else { return result }
        switch result {
        case .temporary(let reason), .held(let reason, _): return .refused("it kept failing for a week (\(reason))")
        case .done, .refused: return result
        }
    }

    static func mailOutcome(_ error: Error) -> PendingChangeResult {
        if let rejection = error as? GmailDraftRejection {
            struct Envelope: Decodable { struct Detail: Decodable { var message: String? }; var error: Detail? }
            let detail = (try? JSONDecoder().decode(Envelope.self, from: rejection.body))?.error?.message
            if rejection.status == 409, detail?.hasPrefix(unconfirmed) == true {
                return .refused("the email may already have been sent")
            }
            let reason = "the email couldn\u{2019}t be sent" + (detail.map { " (\($0))" } ?? "")
            if rejection.terminal || rejection.badRequest { return .refused(reason) }
            if rejection.status == 409 {
                return retryableConflicts.contains(where: { detail?.hasPrefix($0) == true }) ? .temporary(reason) : .refused(reason)
            }
            return (400..<500).contains(rejection.status) && ![401, 408, 429].contains(rejection.status)
                ? .refused(reason) : .temporary(reason)
        }
        if let failure = error as? GmailError {
            switch failure {
            case .unknownOutcome, .networkDisabled, .neverLeft, .server, .limited: return .temporary(error.localizedDescription)
            default: return .refused("the email couldn\u{2019}t be sent")
            }
        }
        if error is DecodingError { return .refused("the email service answered unexpectedly") }
        return PendingChangeRules.result(of: error)
    }

    @MainActor
    private func sendReply(_ answer: CalendarChange.Invitation, id: UUID, age: TimeInterval) async -> PendingChangeResult {
        guard age < Self.retryWindow else { return .refused("it\u{2019}s more than a week old") }
        do {
            let create = GmailDraftMutation(operationID: Self.operation(id, "create"), email: answer.account, action: .create,
                                            id: nil, expectedMessageID: nil, content: Self.composition(answer))
            let draft = try JSONDecoder().decode(GmailDraftReference.self, from: try await mail(answer.account, create))
            let send = GmailDraftMutation(operationID: Self.operation(id, "send"), email: answer.account, action: .send,
                                          id: draft.id, expectedMessageID: draft.message.id, content: nil)
            _ = try await mail(answer.account, send)
            return .done
        } catch {
            return Self.mailOutcome(error)
        }
    }
}
#endif

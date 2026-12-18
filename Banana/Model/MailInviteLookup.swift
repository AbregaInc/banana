#if !BANANA_PUBLIC
import Foundation
import Combine

@MainActor
final class MailInviteLookup: ObservableObject {
    enum Phase: Equatable {
        case loading, missing, failed
        case ready(MailInviteEvent)
    }
    @Published private(set) var phase = Phase.loading
    private var generation = 0

    func load(account: String, uid: String,
              find: @MainActor (String, String) async throws -> MailInviteEvent?) async {
        generation += 1
        let request = generation
        phase = .loading
        do {
            let event = try await find(account, uid)
            guard request == generation, !Task.isCancelled else { return }
            phase = event.map(Phase.ready) ?? .missing
        } catch {
            guard request == generation, !Task.isCancelled else { return }
            phase = .failed
        }
    }

    static func calendarIDs(account: String, connected: [String], calendars: [GoogleCalendar]) -> [String] {
        let account = account.lowercased()
        guard connected.contains(where: { $0.lowercased() == account }) else { return [] }
        return [account] + Set(calendars.filter {
            $0.accountEmail.lowercased() == account && $0.accessRole == "owner" && $0.deleted != true && $0.id != account
        }.map(\.id)).sorted()
    }

    static func find(uid: String, recurrenceID: String? = nil, sequence: Int = 0, calendars: [String],
                     cachedAfterFailure: @MainActor (String, Error) -> [GoogleEvent] = { _, _ in [] },
                     fetch: @MainActor (String) async throws -> [GoogleEvent]) async throws -> MailInviteEvent? {
        guard !uid.isEmpty else { return nil }
        var failures: [(calendar: String, error: Error)] = []
        var cancelled: MailInviteEvent?
        for calendar in calendars {
            try Task.checkCancellation()
            do {
                guard let event = MailInviteEvent.pick(try await fetch(calendar), calendarID: calendar,
                                                       recurrenceID: recurrenceID, sequence: sequence) else { continue }
                if !event.isCancelled { return event }
                cancelled = cancelled ?? event
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                failures.append((calendar, error))
            }
        }
        for (calendar, error) in failures {
            try Task.checkCancellation()
            let matches = cachedAfterFailure(calendar, error).filter { $0.iCalUID == uid }
            if let event = MailInviteEvent.pick(matches, calendarID: calendar, recurrenceID: recurrenceID, sequence: sequence),
               !event.isCancelled {
                return event
            }
        }
        if let failure = failures.first { throw failure.error }
        return cancelled
    }
}
#endif

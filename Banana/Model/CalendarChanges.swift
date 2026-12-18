import Foundation
import Combine
#if os(iOS)
import UIKit
#else
import AppKit
#endif

@MainActor
final class CalendarChanges: ObservableObject {
    static let shared = CalendarChanges(directory: AppSupport.directory)

    @Published private(set) var entries: [PendingChange<CalendarChange>] = []
    let queue: PendingChangeQueue<CalendarChange>
    private var written: Set<UUID> = []
    private var moves: [CalendarMoveIntent] = []
    private var refusedMoves: Set<UUID> = []
    private var shownOverlays: [String: PendingEventEdit] = [:]
    private var reported: Set<UUID> = []
    private var statuses: [UUID: String] = [:]
    private var watchers: [AnyCancellable] = []
    private var started = false

    init(directory: URL) {
        queue = PendingChangeQueue(file: directory.appendingPathComponent("pending-calendar-changes.json"))
        reported = Set(queue.changes.filter(\.isFailed).map(\.id))
        watchers.append(queue.$changes.sink { [weak self] in self?.publish($0) })
        queue.onSettled = { [weak self] entry, result in self?.journal(entry, after: result) }
    }

    var needingAttention: [PendingChange<CalendarChange>] { CalendarChangeRules.needingAttention(entries) }

    func start() {
        guard !started else { return }
        started = true
        queue.start { [weak self] entry in
            guard let self else { return .temporary("Banana closed before saving.") }
            return await self.send(entry)
        }
        let recovery = CalendarMoveRecoveryStore.shared
        watchers.append(recovery.$pending.combineLatest(recovery.$refused).sink { [weak self] pending, refused in
            guard let self else { return }
            moves = pending
            refusedMoves = refused
            publish(queue.changes)
        })
        watchers.append(NetworkMonitor.shared.$isOnline.removeDuplicates().filter { $0 }
            .sink { [weak self] _ in self?.resumeAll() })
        #if os(iOS)
        let active = UIApplication.didBecomeActiveNotification
        #else
        let active = NSApplication.didBecomeActiveNotification
        #endif
        watchers.append(NotificationCenter.default.publisher(for: active)
            .sink { [weak self] _ in self?.resumeAll() })
    }

    private func resumeAll() {
        queue.resume()
        CalendarMoveRecoveryStore.shared.resume()
    }

    @discardableResult
    func delete(eventID: String, title: String, start: Date, span: CalendarEditSpan) -> UUID? {
        let change = CalendarChange.delete(.init(eventID: eventID, title: title, start: start, span: span))
        return holdWithUndo(change, message: CalendarChangeRules.deleted(title: title, span: span))
    }

    @discardableResult
    func decline(eventID: String, title: String, account: String?) -> UUID? {
        let change = CalendarChange.reply(.init(eventID: eventID, title: title, response: .declined, account: account))
        return holdWithUndo(change, message: GoogleCalendarRSVP.declined.confirmation(title: title))
    }

    @discardableResult
    func reply(_ response: GoogleCalendarRSVP, eventID: String, title: String, account: String?) throws -> UUID {
        let change = CalendarChange.reply(.init(eventID: eventID, title: title, response: response, account: account))
        return try enqueue(change)
    }

    @discardableResult
    func answer(_ invitation: CalendarChange.Invitation) throws -> UUID {
        let change = CalendarChange.invitation(invitation)
        return try enqueue(change)
    }

    func answer(account: String, uid: String, recurrenceID: String?, eventID: String?) -> GoogleCalendarRSVP? {
        CalendarChangeRules.answer(account: account, uid: uid, recurrenceID: recurrenceID, eventID: eventID, in: entries)
    }

    @discardableResult
    func edit(_ edit: SmartScheduleStore.EventEdit) throws -> UUID {
        var edit = edit
        let earlier = queue.changes.flatMap { entry -> [GoogleCalendarEvent] in
            guard case .edit(let queued) = entry.change, queued.eventID == edit.edited.id,
                  let prior = try? JSONDecoder().decode(SmartScheduleStore.EventEdit.self, from: queued.request) else {
                return []
            }
            return (prior.earlier ?? []) + [prior.edited]
        }
        if !earlier.isEmpty { edit.earlier = (edit.earlier ?? []) + earlier }
        let change = CalendarChange.edit(.init(
            eventID: edit.edited.id, title: edit.edited.title, start: edit.edited.start, end: edit.edited.end,
            location: edit.edited.location, saved: edit.message, request: try JSONEncoder().encode(edit)))
        return try enqueue(change)
    }

    func retry(_ id: UUID) { queue.retry(id) }
    func discard(_ id: UUID) { queue.discard(id) }
    func sendDue() async { await queue.drain() }

    private func enqueue(_ change: CalendarChange, holdUntil: Date? = nil) throws -> UUID {
        let id = try queue.enqueue(change, holdUntil: holdUntil, replacing: CalendarChangeRules.supersedes(change))
        CalendarWriteJournal.record(CalendarWriteJournal.line(.saved, kind: change.journalKind, operation: id,
                                                              event: change.journalEvent))
        return id
    }

    private func journal(_ entry: PendingChange<CalendarChange>, after result: PendingChangeResult) {
        let status = statuses.removeValue(forKey: entry.id) ?? "error"
        CalendarWriteJournal.record(CalendarWriteJournal.line(
            after: result, kind: entry.change.journalKind, operation: entry.id,
            event: entry.change.journalEvent, status: status, next: entry.retryAt))
    }

    private func noting(_ entry: PendingChange<CalendarChange>, _ error: Error) {
        statuses[entry.id] = CalendarWriteJournal.status(of: error)
    }

    private func holdWithUndo(_ change: CalendarChange, message: String) -> UUID? {
        let id: UUID
        do {
            id = try enqueue(change, holdUntil: Date().addingTimeInterval(ToastCenter.window.timeInterval + 2))
        } catch {
            ToastCenter.shared.notify(CalendarChangeRules.failure(change, reason: "it couldn\u{2019}t be kept on this device."))
            return nil
        }
        let queue = queue
        Task {
            await ToastCenter.shared.deferCommit(message: message,
                                                 undo: { queue.discard(id) },
                                                 commit: { queue.release(id) })
        }
        return id
    }

    private func send(_ entry: PendingChange<CalendarChange>) async -> PendingChangeResult {
        let google = GoogleCalendarService.shared
        CalendarWriteJournal.record(CalendarWriteJournal.line(.sending, kind: entry.change.journalKind,
                                                              operation: entry.id, event: entry.change.journalEvent))
        switch entry.change {
        case .delete(let delete):
            do {
                try await google.deleteEvent(eventInfoID: delete.eventID, scope: delete.span.googleScope)
            } catch {
                noting(entry, error)
                let result = GoogleCalendarService.pendingResult(of: error, goneMeansDone: true)
                guard result == .done else { return result }
            }
            await settle("Google Calendar event deleted")
            return .done
        case .reply(let reply):
            guard let route = GoogleCalendarIDs.rawEventRoute(from: reply.eventID) else {
                return .refused("That event is no longer in your calendar.")
            }
            do {
                try await google.respondToInvite(calendarID: route.calendarID, eventID: route.eventID,
                                                 with: reply.response, accountEmail: reply.account)
            } catch {
                noting(entry, error)
                return GoogleCalendarService.pendingResult(of: error)
            }
            await settle("replied to an invitation")
            return .done
        case .invitation(let invitation):
            #if BANANA_PUBLIC
            return .refused("This build can\u{2019}t answer invitations by email.")
            #else
            let result = await MailInviteDelivery.live.deliver(invitation, id: entry.id,
                                                               age: Date().timeIntervalSince(entry.createdAt))
            if result == .done { await settle("answered an invitation") }
            return result
            #endif
        case .edit(let change):
            guard let edit = try? JSONDecoder().decode(SmartScheduleStore.EventEdit.self, from: change.request) else {
                return .refused("This change could not be read back.")
            }
            return await SmartScheduleStore.shared.sendEventEdit(edit, firstAttempt: entry.attempts == 0,
                                                                 failed: { [weak self] in self?.noting(entry, $0) }) { [weak self] in
                self?.written.insert(entry.id)
                self?.publish(self?.queue.changes ?? [])
            }
        }
    }

    private func settle(_ reason: String) async {
        await SmartScheduleStore.shared.refreshAgenda()
        await OccurrenceStore.shared.recompute(reason: reason)
    }

    private func publish(_ queued: [PendingChange<CalendarChange>]) {
        let next = PendingChangeRules.live(queued)
        entries = next
        written.formIntersection(next.map(\.id))
        ToastCenter.shared.holdHidden(CalendarChangeRules.hidden(next), for: "calendar")
        let overlays = CalendarChangeRules.overlays(next, written: written, moves: moves, refusedMoves: refusedMoves)
        if overlays != shownOverlays {
            let occurrences = OccurrenceStore.shared
            for id in shownOverlays.keys where overlays[id] == nil { occurrences.endEventEdit(id) }
            for (id, overlay) in overlays where shownOverlays[id] != overlay { occurrences.beginEventEdit(overlay) }
            shownOverlays = overlays
        }
        reportFailures(next)
    }

    private func reportFailures(_ next: [PendingChange<CalendarChange>]) {
        let failed = next.filter(\.isFailed)
        reported.formIntersection(failed.map(\.id))
        for entry in failed where reported.insert(entry.id).inserted {
            let message = CalendarChangeRules.failure(entry.change, reason: entry.lastError ?? "it was refused.")
            let queue = queue
            Task { await ToastCenter.shared.offerRetry(message) { queue.retry(entry.id) } }
        }
    }
}

extension CalendarWriteJournal {
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var quiet = Quiet()

        func admits(_ line: Line) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return quiet.admits(line, now: Date())
        }
    }

    private static let gate = Gate()

    static func record(_ line: Line) {
        guard gate.admits(line) else { return }
        PlaybackDiagnostics.shared.log(line.event, line.detail)
    }
}

#if !BANANA_PUBLIC
extension MailInviteDelivery {
    private static let draftAPI = GmailHTTP(draftTransport: { reference, body in
        try await BananaAccount.shared.mailDraftRequest(reference: reference, body: body)
    }, networkAllowed: { FeatureAccessStore.network.allows("email") })

    @MainActor static var live: MailInviteDelivery {
        let service = GoogleCalendarService.shared
        return MailInviteDelivery(
            find: { account, uid in
                await service.restoreIfNeeded()
                let ids = MailInviteLookup.calendarIDs(account: account, connected: service.accounts.map(\.id),
                                                       calendars: service.calendars)
                guard !ids.isEmpty else { return nil }
                var found: Found = []
                for calendar in ids {
                    found.append((calendar, try await service.events(calendarID: calendar, iCalUID: uid, accountEmail: account)))
                }
                return found
            },
            respond: { account, calendarID, eventID, response in
                try await service.respondToInvite(calendarID: calendarID, eventID: eventID, with: response, accountEmail: account)
            },
            mail: { account, request in
                let reference = try await MailCloudAccess().mailAccessToken(accountID: account).value
                return try await draftAPI.mutateDraft(token: reference, request: request)
            },
            importCopy: { account, calendarID, body in
                try await service.importEvent(calendarID: calendarID, body: body, accountEmail: account)
            },
            answerCopy: { account, calendarID, eventID, attendee, response in
                try await service.answerCopy(calendarID: calendarID, eventID: eventID, attendee: attendee,
                                             with: response, accountEmail: account)
            },
            calendarOutcome: { GoogleCalendarService.pendingResult(of: $0) })
    }
}
#endif

private extension Duration {
    var timeInterval: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}

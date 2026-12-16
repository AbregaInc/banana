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
    private var shownOverlays: [String: PendingEventEdit] = [:]
    private var reported: Set<UUID> = []
    private var watchers: [AnyCancellable] = []
    private var started = false

    init(directory: URL) {
        queue = PendingChangeQueue(file: directory.appendingPathComponent("pending-calendar-changes.json"))
        reported = Set(queue.changes.filter(\.isFailed).map(\.id))
        watchers.append(queue.$changes.sink { [weak self] in self?.publish($0) })
    }

    var needingAttention: [PendingChange<CalendarChange>] { CalendarChangeRules.needingAttention(entries) }

    func start() {
        guard !started else { return }
        started = true
        queue.start { [weak self] entry in
            guard let self else { return .temporary("Banana closed before saving.") }
            return await self.send(entry)
        }
        watchers.append(NetworkMonitor.shared.$isOnline.removeDuplicates().filter { $0 }
            .sink { [weak self] _ in self?.queue.resume() })
        #if os(iOS)
        let active = UIApplication.didBecomeActiveNotification
        #else
        let active = NSApplication.didBecomeActiveNotification
        #endif
        watchers.append(NotificationCenter.default.publisher(for: active)
            .sink { [weak self] _ in self?.queue.resume() })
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
        return try queue.enqueue(change, replacing: CalendarChangeRules.supersedes(change))
    }

    @discardableResult
    func edit(_ edit: SmartScheduleStore.EventEdit) throws -> UUID {
        let change = CalendarChange.edit(.init(
            eventID: edit.edited.id, title: edit.edited.title, start: edit.edited.start, end: edit.edited.end,
            location: edit.edited.location, saved: edit.message, request: try JSONEncoder().encode(edit)))
        return try queue.enqueue(change, replacing: CalendarChangeRules.supersedes(change))
    }

    func retry(_ id: UUID) { queue.retry(id) }
    func discard(_ id: UUID) { queue.discard(id) }
    func sendDue() async { await queue.drain() }

    private func holdWithUndo(_ change: CalendarChange, message: String) -> UUID? {
        let id: UUID
        do {
            id = try queue.enqueue(change, holdUntil: Date().addingTimeInterval(ToastCenter.window.timeInterval + 2),
                                   replacing: CalendarChangeRules.supersedes(change))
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
        switch entry.change {
        case .delete(let delete):
            do {
                try await google.deleteEvent(eventInfoID: delete.eventID, scope: delete.span.googleScope)
            } catch {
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
                return GoogleCalendarService.pendingResult(of: error)
            }
            await settle("replied to an invitation")
            return .done
        case .edit(let change):
            guard let edit = try? JSONDecoder().decode(SmartScheduleStore.EventEdit.self, from: change.request) else {
                return .refused("This change could not be read back.")
            }
            return await SmartScheduleStore.shared.sendEventEdit(edit, firstAttempt: entry.attempts == 0) { [weak self] in
                self?.written.insert(entry.id)
                self?.publish(self?.queue.changes ?? [])
            }
        }
    }

    private func settle(_ reason: String) async {
        await SmartScheduleStore.shared.refreshAgenda()
        await OccurrenceStore.shared.recompute(reason: reason)
    }

    private func publish(_ next: [PendingChange<CalendarChange>]) {
        entries = next
        written.formIntersection(next.map(\.id))
        ToastCenter.shared.holdHidden(CalendarChangeRules.hidden(next), for: "calendar")
        let overlays = CalendarChangeRules.overlays(next, written: written)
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

private extension Duration {
    var timeInterval: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}

import Foundation
import EventKit

struct TaskInfo: Identifiable, Hashable {
    var id: String
    var externalID: String? = nil
    var title: String
    var due: Date?
    var hasTime: Bool
    var isCompleted: Bool
    var priority: Int
    var recurrence: CalendarItemRecurrence = .never
    var completedAt: Date? = nil
}

enum ReminderCreationError: LocalizedError {
    case accessDenied
    case noDefaultList
    case emptyTitle
    case saveFailed(String)
    case betaReadOnly

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "Banana needs Reminders access to create reminders. Enable it in Settings and try again."
        case .noDefaultList:
            return "Choose a default list in Apple Reminders, then try again."
        case .emptyTitle:
            return "Enter a name for the reminder."
        case .saveFailed(let detail):
            return "Apple Reminders couldn’t save this reminder: \(detail)"
        case .betaReadOnly:
            return "This build only changes reminders in its own \u{201C}\(AppVariant.betaRemindersList)\u{201D} list."
        }
    }
}

final class RemindersService {
    let store = EKEventStore()

    struct ReminderListInfo: Identifiable, Hashable {
        let id: String
        let title: String
        let sourceID: String
        let sourceTitle: String
        let isDefault: Bool
    }

    struct CreatedTask {
        let id: String
        let externalID: String?
    }

    struct EditableTask {
        let id: String
        let title: String
        let notes: String
        let due: Date
        let hasTime: Bool
        let priority: Int
        let recurrence: CalendarItemRecurrence
        let listID: String
    }

    var authorized: Bool {
        if Self.isAuthorized { return true }
        #if os(macOS)
        if EKEventStore.authorizationStatus(for: .reminder) == .notDetermined,
           !store.calendars(for: .reminder).isEmpty {
            return true
        }
        #endif
        return false
    }

    static var isAuthorized: Bool { EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }

    @discardableResult
    func requestAccess() async -> Bool {
        let before = EKEventStore.authorizationStatus(for: .reminder)
        Log.sync.notice("reminders authorization request started status=\(before.rawValue, privacy: .public)")

        if before == .denied || before == .restricted || before == .writeOnly {
            Log.sync.error("reminders authorization skipped terminalStatus=\(before.rawValue, privacy: .public)")
            return false
        }

        var systemSaidGranted = false
        do {
            systemSaidGranted = try await store.requestFullAccessToReminders()
        } catch {
            Log.sync.error("reminders authorization request failed error=\(error.localizedDescription, privacy: .public)")
        }
        let after = EKEventStore.authorizationStatus(for: .reminder)
        Log.sync.notice("reminders authorization finished systemSaidGranted=\(systemSaidGranted, privacy: .public) status=\(after.rawValue, privacy: .public)")
        if systemSaidGranted && after != .fullAccess {
            Log.sync.error("reminders authorization partial grant status=\(after.rawValue, privacy: .public)")
        }
        return after == .fullAccess
    }

    func dueTasks(within days: Int = 14) async -> [TaskInfo]? {
        guard authorized else { return nil }
        let horizonEnd = Calendar.current.date(byAdding: .day, value: days, to: Date())
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: horizonEnd, calendars: nil)
        return await fetchTasks(matching: predicate)
    }

    func dueTasks(from start: Date, to end: Date) async -> [TaskInfo] {
        guard authorized else { return [] }
        let predicate = store.predicateForIncompleteReminders(
            withDueDateStarting: start,
            ending: end,
            calendars: nil
        )
        return await fetchTasks(matching: predicate) ?? []
    }

    private func fetchTasks(matching predicate: NSPredicate) async -> [TaskInfo]? {
        let reminders: [EKReminder]? = await withCheckedContinuation { cont in
            store.fetchReminders(matching: predicate) { cont.resume(returning: $0) }
        }
        return reminders?.compactMap { r in
            guard let comps = r.dueDateComponents, let due = Calendar.current.date(from: comps) else { return nil }
            return TaskInfo(id: r.calendarItemIdentifier,
                            externalID: r.calendarItemExternalIdentifier,
                            title: r.title?.isEmpty == false ? r.title! : "Task",
                            due: due, hasTime: comps.hour != nil,
                            isCompleted: r.isCompleted, priority: r.priority,
                            recurrence: recurrence(for: r))
        }
    }

    func completedTodayTasks() async -> [TaskInfo]? {
        guard authorized else { return nil }
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date())
        let end = cal.date(byAdding: .day, value: 1, to: start)
        let predicate = store.predicateForCompletedReminders(withCompletionDateStarting: start, ending: end, calendars: nil)
        let reminders: [EKReminder]? = await withCheckedContinuation { cont in
            store.fetchReminders(matching: predicate) { cont.resume(returning: $0) }
        }
        return reminders?.compactMap { r in
            guard let comps = r.dueDateComponents, let due = cal.date(from: comps) else { return nil }
            return TaskInfo(id: r.calendarItemIdentifier,
                            externalID: r.calendarItemExternalIdentifier,
                            title: r.title?.isEmpty == false ? r.title! : "Task",
                            due: due, hasTime: comps.hour != nil, isCompleted: true, priority: r.priority,
                            completedAt: r.completionDate)
        }
    }

    func completedTasks(from start: Date, to end: Date) async -> [TaskInfo] {
        guard authorized else { return [] }
        let predicate = store.predicateForCompletedReminders(withCompletionDateStarting: start, ending: end, calendars: nil)
        let reminders: [EKReminder] = await withCheckedContinuation { cont in
            store.fetchReminders(matching: predicate) { cont.resume(returning: $0 ?? []) }
        }
        return reminders.compactMap { r in
            guard let completedAt = r.completionDate else { return nil }
            let comps = r.dueDateComponents
            return TaskInfo(id: r.calendarItemIdentifier,
                            externalID: r.calendarItemExternalIdentifier,
                            title: r.title?.isEmpty == false ? r.title! : "Task",
                            due: comps.flatMap { Calendar.current.date(from: $0) },
                            hasTime: comps?.hour != nil, isCompleted: true, priority: r.priority,
                            recurrence: recurrence(for: r), completedAt: completedAt)
        }
    }

    struct EndedRepeat {
        let id: String
        let rules: [EKRecurrenceRule]
        let due: DateComponents?
        let wasCompleted: Bool
    }

    func endRepeat(_ id: String) throws -> EndedRepeat {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw ReminderCreationError.saveFailed("The reminder no longer exists.")
        }
        let rules = (reminder.recurrenceRules ?? []).compactMap { $0.copy() as? EKRecurrenceRule }
        guard !rules.isEmpty else { throw ReminderCreationError.saveFailed("The reminder doesn\u{2019}t repeat.") }
        let ended = EndedRepeat(id: id, rules: rules, due: reminder.dueDateComponents,
                                wasCompleted: reminder.isCompleted)
        do {
            for rule in reminder.recurrenceRules ?? [] { reminder.removeRecurrenceRule(rule) }
            try save(reminder, commit: true)
        } catch {
            store.reset()
            throw ReminderCreationError.saveFailed(error.localizedDescription)
        }
        do {
            reminder.isCompleted = true
            try save(reminder, commit: true)
        } catch {
            store.reset()
            try? restoreRepeat(ended)
            throw ReminderCreationError.saveFailed(error.localizedDescription)
        }
        return ended
    }

    func restoreRepeat(_ ended: EndedRepeat) throws {
        guard let reminder = store.calendarItem(withIdentifier: ended.id) as? EKReminder else {
            throw ReminderCreationError.saveFailed("The reminder no longer exists.")
        }
        reminder.isCompleted = ended.wasCompleted
        for rule in reminder.recurrenceRules ?? [] { reminder.removeRecurrenceRule(rule) }
        for rule in ended.rules { reminder.addRecurrenceRule(rule) }
        if reminder.dueDateComponents != ended.due { reminder.dueDateComponents = ended.due }
        do {
            try save(reminder, commit: true)
        } catch {
            store.reset()
            throw ReminderCreationError.saveFailed(error.localizedDescription)
        }
    }

    @discardableResult
    func createTask(
        title: String,
        due: Date,
        hasTime: Bool,
        listID: String? = nil,
        notes: String? = nil,
        priority: Int = 0,
        recurrence: CalendarItemRecurrence = .never
    ) async throws -> CreatedTask {
        let trace = Signpost.begin("taskAuthoringCommit")
        defer { Signpost.end(trace) }
        let diagnostic = DiagnosticJournal.shared.startSpan(
            "reminder.taskAuthoring",
            attributes: [
                "has_time": hasTime ? "true" : "false",
                "has_explicit_list": listID == nil ? "false" : "true",
                "recurrence": recurrence.rawValue,
            ])
        var diagnosticStatus = DiagnosticSpanStatus.failed
        var diagnosticReason = "task_creation_did_not_complete"
        defer {
            DiagnosticJournal.shared.finish(
                diagnostic,
                status: diagnosticStatus,
                reason: diagnosticReason)
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            diagnosticReason = "empty_title"
            throw ReminderCreationError.emptyTitle
        }
        if !authorized {
            do {
                guard try await store.requestFullAccessToReminders() else {
                    diagnosticReason = "access_denied"
                    throw ReminderCreationError.accessDenied
                }
            } catch let error as ReminderCreationError {
                throw error
            } catch {
                diagnosticReason = "access_request_failed"
                throw ReminderCreationError.saveFailed(error.localizedDescription)
            }
        }
        let calendar: EKCalendar
        if let listID {
            guard let selected = store.calendar(withIdentifier: listID),
                  selected.allowsContentModifications,
                  selected.allowedEntityTypes.contains(.reminder) else {
                diagnosticReason = "selected_list_unavailable"
                throw ReminderCreationError.noDefaultList
            }
            calendar = selected
        } else {
            guard let defaultList = listForNewReminders() else {
                diagnosticReason = "default_list_unavailable"
                throw ReminderCreationError.noDefaultList
            }
            calendar = defaultList
        }

        let reminder = EKReminder(eventStore: store)
        reminder.calendar = calendar
        reminder.title = cleanTitle
        let cleanNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        reminder.notes = cleanNotes?.isEmpty == false ? cleanNotes : nil
        reminder.priority = priority
        reminder.dueDateComponents = Calendar.current.dateComponents(
            hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day],
            from: due
        )
        if let frequency = recurrence.eventKitFrequency {
            reminder.addRecurrenceRule(EKRecurrenceRule(
                recurrenceWith: frequency,
                interval: 1,
                end: nil
            ))
        }
        do {
            try save(reminder, commit: true)
            diagnosticStatus = .succeeded
            diagnosticReason = "eventkit_save_committed"
            return CreatedTask(
                id: reminder.calendarItemIdentifier,
                externalID: reminder.calendarItemExternalIdentifier
            )
        } catch {
            diagnosticReason = "eventkit_save_failed"
            throw ReminderCreationError.saveFailed(error.localizedDescription)
        }
    }

    private func save(_ reminder: EKReminder, commit: Bool) throws {
        guard AppVariant.current.mayChangeReminder(inListTitled: reminder.calendar?.title) else {
            throw ReminderCreationError.betaReadOnly
        }
        try store.save(reminder, commit: commit)
    }

    private func listForNewReminders() -> EKCalendar? {
        let standard = store.defaultCalendarForNewReminders()
        guard let fenced = AppVariant.current.fencedRemindersList else { return standard }
        if let own = store.calendars(for: .reminder).first(where: {
            $0.title == fenced && $0.allowsContentModifications
        }) { return own }
        guard let source = standard?.source else { return nil }
        let list = EKCalendar(for: .reminder, eventStore: store)
        list.title = fenced
        list.source = source
        return (try? store.saveCalendar(list, commit: true)) != nil ? list : nil
    }

    func writableLists() -> [ReminderListInfo] {
        guard authorized else { return [] }
        let defaultID = listForNewReminders()?.calendarIdentifier
        return store.calendars(for: .reminder)
            .filter(\.allowsContentModifications)
            .filter { AppVariant.current.mayChangeReminder(inListTitled: $0.title) }
            .map {
                ReminderListInfo(
                    id: $0.calendarIdentifier,
                    title: $0.title,
                    sourceID: $0.source.sourceIdentifier,
                    sourceTitle: $0.source.title,
                    isDefault: $0.calendarIdentifier == defaultID
                )
            }
            .sorted {
                if $0.sourceTitle != $1.sourceTitle {
                    return $0.sourceTitle.localizedCaseInsensitiveCompare($1.sourceTitle) == .orderedAscending
                }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
    }

    func editableTask(_ id: String) -> EditableTask? {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder,
              let components = reminder.dueDateComponents,
              let due = Calendar.current.date(from: components) else { return nil }
        return EditableTask(
            id: reminder.calendarItemIdentifier,
            title: reminder.title ?? "",
            notes: reminder.notes ?? "",
            due: due,
            hasTime: components.hour != nil,
            priority: reminder.priority,
            recurrence: recurrence(for: reminder),
            listID: reminder.calendar.calendarIdentifier
        )
    }

    @discardableResult
    func updateTask(
        _ id: String,
        title: String,
        due: Date,
        hasTime: Bool,
        listID: String?,
        notes: String?,
        priority: Int,
        recurrence requestedRecurrence: CalendarItemRecurrence
    ) throws -> CreatedTask {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { throw ReminderCreationError.emptyTitle }
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw ReminderCreationError.saveFailed("The reminder no longer exists.")
        }
        guard AppVariant.current.mayChangeReminder(inListTitled: reminder.calendar?.title) else {
            throw ReminderCreationError.betaReadOnly
        }
        if let listID, listID != reminder.calendar.calendarIdentifier {
            guard let selected = store.calendar(withIdentifier: listID),
                  selected.allowsContentModifications,
                  selected.allowedEntityTypes.contains(.reminder) else {
                throw ReminderCreationError.noDefaultList
            }
            reminder.calendar = selected
        }

        reminder.title = cleanTitle
        let cleanNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        reminder.notes = cleanNotes?.isEmpty == false ? cleanNotes : nil
        reminder.priority = priority
        reminder.dueDateComponents = Calendar.current.dateComponents(
            hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day],
            from: due
        )

        if recurrence(for: reminder) != requestedRecurrence {
            for rule in reminder.recurrenceRules ?? [] {
                reminder.removeRecurrenceRule(rule)
            }
            if let frequency = requestedRecurrence.eventKitFrequency {
                reminder.addRecurrenceRule(EKRecurrenceRule(
                    recurrenceWith: frequency,
                    interval: 1,
                    end: nil
                ))
            }
        }

        do {
            try save(reminder, commit: true)
            return CreatedTask(
                id: reminder.calendarItemIdentifier,
                externalID: reminder.calendarItemExternalIdentifier
            )
        } catch {
            throw ReminderCreationError.saveFailed(error.localizedDescription)
        }
    }

    private func recurrence(for reminder: EKReminder) -> CalendarItemRecurrence {
        CalendarItemRecurrence(eventKitFrequency: reminder.recurrenceRules?.first?.frequency)
    }

    @discardableResult
    func create(
        title: String,
        notes: String?,
        parent: DiagnosticTraceContext? = nil
    ) -> String? {
        let diagnostic = DiagnosticJournal.shared.startSpan(
            "reminder.voiceNoteWriteBack",
            parent: parent)
        guard let calendar = listForNewReminders() else {
            DiagnosticJournal.shared.finish(
                diagnostic,
                status: .failed,
                reason: "default_list_unavailable")
            return nil
        }
        let r = EKReminder(eventStore: store)
        r.calendar = calendar
        r.title = title
        r.notes = notes
        do {
            try save(r, commit: true)
            DiagnosticJournal.shared.finish(
                diagnostic,
                status: .succeeded,
                reason: "eventkit_save_committed")
            return r.calendarItemIdentifier
        } catch {
            DiagnosticJournal.shared.finish(
                diagnostic,
                status: .failed,
                reason: "eventkit_save_failed",
                attributes: ["error": error.localizedDescription])
            return nil
        }
    }

    #if BANANA_MODULE_NOTES
    @MainActor
    func writeNoteReminder(noteID: UUID, previousID: String?, title: String, notes: String,
                           stillCurrent: () -> Bool) async -> String? {
        guard authorized else { return nil }
        let marker = NoteReminderLink.url(noteID, beta: AppVariant.current == .beta)
        return await NoteReminderWriter.write(previousID: previousID, marker: marker,
            title: title, notes: notes, stillCurrent: stillCurrent,
            lookup: { self.store.calendarItem(withIdentifier: $0) as? EKReminder },
            fetch: {
                let calendars = self.store.calendars(for: .reminder)
                let predicate = self.store.predicateForReminders(in: calendars)
                return await withCheckedContinuation { continuation in
                    self.store.fetchReminders(matching: predicate) { continuation.resume(returning: $0) }
                }
            }, create: {
                guard let calendar = self.listForNewReminders() else { return nil }
                let reminder = EKReminder(eventStore: self.store)
                reminder.calendar = calendar
                return reminder
            }, save: { reminder in
                guard self.authorized else { throw ReminderCreationError.accessDenied }
                try self.save(reminder, commit: true)
                return reminder.calendarItemIdentifier
            })
    }
    #endif

    func update(_ id: String, title: String?, notes: String?) {
        guard let r = store.calendarItem(withIdentifier: id) as? EKReminder else { return }
        if let title { r.title = title }
        if let notes { r.notes = notes }
        try? save(r, commit: true)
    }

    func setCompleted(_ id: String, _ completed: Bool) {
        _ = setCompleted([id: completed])
    }

    @discardableResult
    func setCompleted(_ changes: [String: Bool]) -> Bool {
        applyCompleted(changes).isEmpty
    }

    func applyCompleted(_ changes: [String: Bool], dueMoves: [String: Date] = [:]) -> [String: String] {
        var failures: [String: String] = [:]
        for (id, completed) in changes.sorted(by: { $0.key < $1.key }) {
            guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder,
                  reminder.isCompleted != completed else { continue }
            if let calendar = reminder.calendar, !calendar.allowsContentModifications {
                failures[id] = "This reminder list is read-only."
                continue
            }
            if completed, let due = dueMoves[id], !moveDue(id, to: due, commit: false) {
                store.reset()
                failures[id] = "Apple Reminders couldn\u{2019}t update this reminder."
                continue
            }
            reminder.isCompleted = completed
            do {
                try save(reminder, commit: true)
            } catch {
                store.reset()
                failures[id] = error.localizedDescription
            }
        }
        return failures
    }

    @discardableResult
    func moveDue(_ id: String, to target: Date, commit: Bool = false) -> Bool {
        guard let r = store.calendarItem(withIdentifier: id) as? EKReminder, let old = r.dueDateComponents else { return false }
        let calendar = Calendar.current
        var moved = calendar.dateComponents([.year, .month, .day], from: target)
        if old.hour != nil {
            moved.hour = calendar.component(.hour, from: target)
            moved.minute = calendar.component(.minute, from: target)
        }
        guard moved.year != old.year || moved.month != old.month || moved.day != old.day else { return true }
        r.dueDateComponents = moved
        do {
            try save(r, commit: commit)
            return true
        } catch {
            r.dueDateComponents = old
            return false
        }
    }

    func moveOn(_ id: String, past instanceDue: Date) -> (before: DateComponents, now: Date)? {
        guard let r = store.calendarItem(withIdentifier: id) as? EKReminder, let before = r.dueDateComponents,
              let next = ReminderRollover.next(after: instanceDue, recurrence: recurrence(for: r)),
              moveDue(id, to: next, commit: true) else { return nil }
        return (before, next)
    }

    @discardableResult
    func restoreDue(_ id: String, to components: DateComponents) -> Bool {
        guard let r = store.calendarItem(withIdentifier: id) as? EKReminder else { return false }
        let current = r.dueDateComponents
        r.dueDateComponents = components
        do {
            try save(r, commit: true)
            return true
        } catch {
            r.dueDateComponents = current
            return false
        }
    }

    func reschedule(_ id: String, to newDue: Date) -> Bool {
        guard let r = store.calendarItem(withIdentifier: id) as? EKReminder else { return false }
        let old = r.dueDateComponents
        r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: newDue)
        do {
            try save(r, commit: true)
            return true
        } catch {
            r.dueDateComponents = old
            return false
        }
    }

    func deleteTask(_ id: String) throws -> Bool {
        guard let r = store.calendarItem(withIdentifier: id) as? EKReminder else { return false }
        try store.remove(r, commit: true)
        return true
    }
}

extension CalendarItemRecurrence {
    var eventKitFrequency: EKRecurrenceFrequency? {
        switch self {
        case .never: return nil
        case .daily: return .daily
        case .weekly: return .weekly
        case .monthly: return .monthly
        case .yearly: return .yearly
        }
    }

    init(eventKitFrequency: EKRecurrenceFrequency?) {
        switch eventKitFrequency {
        case .daily: self = .daily
        case .weekly: self = .weekly
        case .monthly: self = .monthly
        case .yearly: self = .yearly
        default: self = .never
        }
    }
}

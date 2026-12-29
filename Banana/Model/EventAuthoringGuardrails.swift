import Foundation

struct TaskDurationDraft {
    private static let key = "taskAuthoringDurationMinutes"
    var minutes: Int

    init(defaultMinutes: Int, defaults: UserDefaults = .standard) {
        let saved = defaults.integer(forKey: Self.key)
        minutes = saved > 0 ? saved : defaultMinutes
    }

    @MainActor
    func save(isNew: Bool, hasTime: Bool, defaults: UserDefaults = .standard,
              write: (Int) async throws -> Void) async rethrows {
        try await write(minutes)
        if isNew && hasTime { defaults.set(minutes, forKey: Self.key) }
    }
}

enum EventEditorAlert: Equatable, Sendable {
    case saveFailed(String)
    case deleteFailed(String)

    static let saveFailureTitle = "Couldn\u{2019}t save event"
    static let deleteFailureTitle = "Couldn\u{2019}t delete event"
    static let defaultSaveFailureMessage = "Couldn\u{2019}t keep your changes on this device. Try again."
    static let defaultDeleteFailureMessage = "Couldn\u{2019}t keep this deletion on this device. Try again."

    var title: String {
        switch self {
        case .saveFailed:
            return Self.saveFailureTitle
        case .deleteFailed:
            return Self.deleteFailureTitle
        }
    }

    var message: String {
        switch self {
        case .saveFailed(let detail), .deleteFailed(let detail):
            return detail
        }
    }

    static func saveFailure(detail: String) -> EventEditorAlert {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .saveFailed(defaultSaveFailureMessage)
        }
        return .saveFailed("Couldn\u{2019}t keep your changes on this device: \(trimmed)")
    }

    static func deleteFailure(detail: String? = nil) -> EventEditorAlert {
        let trimmed = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            return .deleteFailed(defaultDeleteFailureMessage)
        }
        return .deleteFailed(trimmed)
    }
}

enum EventDeleteConfirmation: Equatable, Sendable {
    case single
    case recurring

    static func forEvent(isRecurring: Bool) -> EventDeleteConfirmation {
        isRecurring ? .recurring : .single
    }

    var title: String {
        switch self {
        case .single:
            return "Delete event?"
        case .recurring:
            return "Delete repeating event?"
        }
    }
}

enum EventTimeEditor {
    static func canSave(editable: Bool, personalChanges: Bool, calendarAvailable: Bool,
                        title: String, start: Date, end: Date) -> Bool {
        guard personalChanges else { return false }
        if !editable { return true }
        return calendarAvailable && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && start < end
    }

    static func compact(editable: Bool, calendarAvailable: Bool, allDay: Bool, recurring: Bool,
                        guests: Int, needsRoom: Bool, expanded: Bool) -> Bool {
        editable && calendarAvailable && !allDay && !recurring && guests == 0 && !needsRoom && !expanded
    }

    static func title(start: Date, end: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard start < end else { return "" }
        let pattern = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar,
                                       timeZone: calendar.timeZone).month(.abbreviated).day()
        let first = start.formatted(pattern)
        if calendar.isDate(start, inSameDayAs: end) {
            let hours = AvailabilityTimeText.period(start: start, end: end, allDay: false, calendar: calendar, locale: locale)
            return "\(first) · \(hours)"
        }
        let zoned = AvailabilityTimeText.needsZonePerSlot([DateInterval(start: start, end: end)], in: calendar.timeZone)
        func clock(_ date: Date) -> String {
            AvailabilityTimeText.period(start: date, end: nil, allDay: false, includeZone: zoned, calendar: calendar, locale: locale)
        }
        return "\(first) \(clock(start)) – \(end.formatted(pattern)) \(clock(end))"
    }

    static func overlaps(start: Date, end: Date, busy: DateInterval?, eventID: String?, copies: [String],
                         editing: Set<String>, sourceKey: String?) -> Bool {
        guard start < end, let busy, busy.duration > 0, busy.start < end, start < busy.end else { return false }
        if let eventID, editing.contains(eventID) { return false }
        if let sourceKey, copies == [sourceKey] { return false }
        return true
    }
}

struct EventEditDraftSnapshot: Equatable {
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var location: String
    var structuredLocation: CalendarEventLocation?
    var notes: String
    var availability: CalendarEventAvailability
    var destinationCalendarInfoID: String
    var firstAlert: Int
    var secondAlert: Int
    var recurrence: EventRecurrence
    var addedGuestEmails: [String]
    var removedGuests: Set<String>
    var guestQuery: String

    func hasUnsavedChanges(comparedTo baseline: EventEditDraftSnapshot) -> Bool {
        if !guestQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return normalizedForComparison() != baseline.normalizedForComparison()
    }

    private func normalizedForComparison() -> EventEditDraftSnapshot {
        EventEditDraftSnapshot(
            title: title,
            start: start,
            end: end,
            isAllDay: isAllDay,
            location: location,
            structuredLocation: structuredLocation,
            notes: notes,
            availability: availability,
            destinationCalendarInfoID: destinationCalendarInfoID,
            firstAlert: firstAlert,
            secondAlert: secondAlert,
            recurrence: recurrence,
            addedGuestEmails: addedGuestEmails.map { $0.lowercased() }.sorted(),
            removedGuests: Set(removedGuests.map { $0.lowercased() }),
            guestQuery: ""
        )
    }
}

struct NewEventDraftSnapshot: Equatable {
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var location: String
    var structuredLocation: CalendarEventLocation?
    var videoCallLink: String
    var hasGoogleMeet: Bool
    var notes: String
    var calendarID: String?
    var recurrence: EventRecurrence
    var alertMinutesBefore: Int
    var secondaryAlertMinutesBefore: Int
    var availability: CalendarEventAvailability
    var guestEmails: [String]
    var guestQuery: String

    func hasUnsavedChanges(comparedTo baseline: NewEventDraftSnapshot) -> Bool {
        if !guestQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return normalizedForComparison() != baseline.normalizedForComparison()
    }

    private func normalizedForComparison() -> NewEventDraftSnapshot {
        NewEventDraftSnapshot(
            title: title,
            start: start,
            end: end,
            isAllDay: isAllDay,
            location: location,
            structuredLocation: structuredLocation,
            videoCallLink: videoCallLink,
            hasGoogleMeet: hasGoogleMeet,
            notes: notes,
            calendarID: calendarID,
            recurrence: recurrence,
            alertMinutesBefore: alertMinutesBefore,
            secondaryAlertMinutesBefore: secondaryAlertMinutesBefore,
            availability: availability,
            guestEmails: guestEmails.map { $0.lowercased() }.sorted(),
            guestQuery: ""
        )
    }
}

struct NewEventSaveEligibility: Equatable, Sendable {
    var title: String
    var timeRangeIsValid: Bool
    var videoCallLinkIsValid: Bool
    var isSaving: Bool
    var isFilling: Bool = false
    var calendarID: String?

    var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && timeRangeIsValid
            && videoCallLinkIsValid
            && !isSaving
            && !isFilling
            && calendarID != nil
    }
}

enum NewEventCalendarNotice {
    static let assistantMessage = "Connect a writable Google calendar in Settings to save. Your draft stays in Assistant."
    static let standaloneMessage = "Connect a writable Google calendar to save this event."

    static func message(isAssistantDraft: Bool, hasWritableCalendars: Bool, calendarID: String?) -> String? {
        if isAssistantDraft {
            return calendarID == nil ? assistantMessage : nil
        }
        return hasWritableCalendars ? nil : standaloneMessage
    }
}

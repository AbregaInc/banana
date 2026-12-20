import Foundation

enum AssistantPlanTarget {
    struct OccurrenceCandidate: Equatable, Sendable {
        var id: String
        var start: Date
        var isTask: Bool
        var eventID: String? = nil
        var reminderID: String? = nil
    }

    static let occurrencePrefix = "plan:"
    static let eventPrefix = "plan-event:"
    static let taskPrefix = "plan-task:"
    static let dayPrefix = "plan-day:"

    static func eventItemID(eventKey: String?, date: String?) -> String? {
        let key = trimmed(eventKey)
        let day = normalizedDayKey(date)
        if let key, let day { return "\(eventPrefix)\(key)|\(day)" }
        if let key { return "\(eventPrefix)\(key)" }
        if let day { return "\(dayPrefix)\(day)" }
        return nil
    }

    static func taskItemID(id: String?, date: String?, due: String?) -> String? {
        let taskID = trimmed(id)
        let day = normalizedDayKey(date) ?? normalizedDayKey(due)
        if let taskID, let day { return "\(taskPrefix)\(taskID)|\(day)" }
        if let taskID { return "\(taskPrefix)\(taskID)" }
        if let day { return "\(dayPrefix)\(day)" }
        return nil
    }

    static func normalizedDayKey(_ raw: String?) -> String? {
        guard let text = trimmed(raw), text.count >= 10 else { return nil }
        let prefix = String(text.prefix(10))
        guard (try? AssistantCalendarQuery.parseDay(prefix)) != nil else { return nil }
        return prefix
    }

    static func resolve(
        itemID: String,
        occurrences: [OccurrenceCandidate],
        calendar: Calendar = .autoupdatingCurrent
    ) -> BananaService.BookingPushTarget? {
        if itemID.hasPrefix(occurrencePrefix) {
            let targetID = String(itemID.dropFirst(occurrencePrefix.count))
            guard let occurrence = occurrences.first(where: { $0.id == targetID }) else { return nil }
            if occurrence.isTask {
                return BananaService.BookingPushTarget(start: occurrence.start, taskID: occurrence.id)
            }
            let route = occurrence.eventID.flatMap(GoogleCalendarIDs.rawEventRoute(from:))
            return BananaService.BookingPushTarget(
                calendarID: route?.calendarID,
                eventID: route?.eventID,
                start: occurrence.start
            )
        }

        if itemID.hasPrefix(eventPrefix) {
            let (eventKey, fallbackDay) = splitIdentifierAndDay(String(itemID.dropFirst(eventPrefix.count)))
            if let occurrence = occurrences.first(where: { candidate in
                guard !candidate.isTask else { return false }
                if let rawEventID = trimmed(candidate.eventID),
                   AssistantCalendarQuery.eventKey(for: rawEventID) == eventKey {
                    return true
                }
                return AssistantCalendarQuery.eventKey(for: candidate.id) == eventKey
            }) {
                let route = occurrence.eventID.flatMap(GoogleCalendarIDs.rawEventRoute(from:))
                return BananaService.BookingPushTarget(
                    calendarID: route?.calendarID,
                    eventID: route?.eventID,
                    start: occurrence.start
                )
            }
            guard let fallbackDay,
                  let start = try? AssistantCalendarQuery.parseDay(fallbackDay, calendar: calendar) else {
                return nil
            }
            return BananaService.BookingPushTarget(start: start)
        }

        if itemID.hasPrefix(taskPrefix) {
            let (taskID, fallbackDay) = splitIdentifierAndDay(String(itemID.dropFirst(taskPrefix.count)))
            if let occurrence = occurrences.first(where: { candidate in
                candidate.isTask && (candidate.id == taskID || candidate.reminderID == taskID)
            }) {
                return BananaService.BookingPushTarget(start: occurrence.start, taskID: occurrence.id)
            }
            let start = fallbackDay.flatMap { try? AssistantCalendarQuery.parseDay($0, calendar: calendar) }
            return BananaService.BookingPushTarget(start: start, taskID: taskID)
        }

        if itemID.hasPrefix(dayPrefix) {
            let day = String(itemID.dropFirst(dayPrefix.count))
            guard let start = try? AssistantCalendarQuery.parseDay(day, calendar: calendar) else { return nil }
            return BananaService.BookingPushTarget(start: start)
        }

        return nil
    }

    private static func splitIdentifierAndDay(_ payload: String) -> (identifier: String, day: String?) {
        if let separator = payload.lastIndex(of: "|") {
            let candidateDay = String(payload[payload.index(after: separator)...])
            if let normalized = normalizedDayKey(candidateDay), normalized == candidateDay {
                let identifier = String(payload[..<separator])
                if !identifier.isEmpty {
                    return (identifier, normalized)
                }
            }
        }
        return (payload, nil)
    }

    private static func trimmed(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

enum AssistantRetryPrompt {
    struct Entry: Equatable, Sendable {
        var id: String
        var role: String
        var text: String
    }

    static func precedingUserPrompt(forErrorMessageID errorID: String, in messages: [Entry]) -> String? {
        guard let errorIndex = messages.lastIndex(where: { $0.id == errorID && $0.role == "error" }) else {
            return nil
        }
        guard let userMessage = messages[..<errorIndex].last(where: { $0.role == "user" }) else {
            return nil
        }
        let trimmed = userMessage.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum AssistantVoiceConsent {
    static let defaultsKey = "assistant.voiceConfirmed"

    static func hasConfirmed(in defaults: UserDefaults = .standard, key: String = defaultsKey) -> Bool {
        defaults.bool(forKey: key)
    }

    static func markConfirmed(in defaults: UserDefaults = .standard, key: String = defaultsKey) {
        defaults.set(true, forKey: key)
    }

    static func shouldShowConfirmation(in defaults: UserDefaults = .standard, key: String = defaultsKey) -> Bool {
        !hasConfirmed(in: defaults, key: key)
    }
}

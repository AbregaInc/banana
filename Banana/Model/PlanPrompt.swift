import Foundation

enum PlanPrompt: Equatable {
    case connectCalendar
    case placeQuestion
    case busyCalendars
    case notifications
    case reminders
    case finishSetup

    struct Open: Equatable {
        var busyCalendars = false
        var notifications = false
        var reminders = false
    }

    static func current(calendarConnected: Bool, hasPlaceQuestion: Bool, open: Open = Open()) -> PlanPrompt {
        if !calendarConnected { return .connectCalendar }
        if hasPlaceQuestion { return .placeQuestion }
        if open.busyCalendars { return .busyCalendars }
        if open.notifications { return .notifications }
        if open.reminders { return .reminders }
        return .finishSetup
    }
}

enum WriteBackStart {
    static func mayStartByDefault(questionAnswered: Bool, hasPreference: Bool, sharedChoice: Bool?) -> Bool {
        questionAnswered && !hasPreference && sharedChoice == nil
    }

    static func settled(questionAnswered: Bool, hasPreference: Bool, sharedChoice: Bool?) -> Bool {
        questionAnswered || hasPreference || sharedChoice != nil
    }

    static func needsAnswer(connected: Bool, ownsACalendar: Bool, questionAnswered: Bool,
                            hasPreference: Bool, sharedChoice: Bool?) -> Bool {
        connected && ownsACalendar && !questionAnswered && !hasPreference && sharedChoice == nil
    }
}

enum NextAlertSample {
    static func sample(candidates: [EventAlertPlan.Candidate], leads: [Int], now: Date,
                       formatter: DateFormatter) -> (title: String, body: String)? {
        guard let item = EventAlertPlan.items(from: candidates, leads: leads, now: now)
            .min(by: { $0.fireAt < $1.fireAt }) else { return nil }
        return (item.title, EventAlertPlan.body(for: item, now: item.fireAt, formatter: formatter))
    }
}

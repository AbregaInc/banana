import Foundation

extension Occurrence {
    var lastsADayOrLonger: Bool {
        behavior == .event && hasScheduledTime && AllDayEvents.lastsADayOrLonger(from: start, to: resolvedEnd)
    }

    var sitsInTopRow: Bool { behavior == .allDay || lastsADayOrLonger }

    var sitsAmongTheHours: Bool { hasScheduledTime && behavior != .block && !lastsADayOrLonger }

    var fillsTopRow: Bool { lastsADayOrLonger ? planBusyInterval != nil : blocksWholeDay }

    var topRowSpokenTime: String {
        lastsADayOrLonger
            ? AllDayEvents.spokenSpan(from: start, to: resolvedEnd)
            : "all day\(blocksWholeDay ? ", busy" : ", free")"
    }
}

import SwiftUI

extension Occurrence {
    func calendarStatus(conflict: Bool = false) -> CalendarEventStatus {
        CalendarEventStatus(completed: completed, skipped: skipped, task: behavior == .task, conflict: conflict,
                            needsReply: meeting?.myResponse == .needsAction, tentative: meeting?.myResponse == .tentative,
                            free: behavior != .allDay && showsAsFree)
    }
}

enum EventStateStyle {
    static func emphasis(_ occurrence: Occurrence, now: Date, conflict: Bool, saving: Bool) -> CalendarEmphasis {
        let status = occurrence.calendarStatus(conflict: conflict)
        return CalendarEmphasis.resolve(now: now, start: occurrence.start, end: occurrence.resolvedEnd,
            settled: status.settled, needsReply: status.needsReply,
            unsettled: saving || occurrence.syncState != nil || occurrence.pendingWriteID != nil, conflict: conflict)
    }

    static func fillOpacity(_ occurrence: Occurrence, emphasis: CalendarEmphasis = .usual) -> Double {
        if emphasis == .quieter { return DS.Event.quietFill }
        if occurrence.showsAsFree { return DS.Event.quietFill }
        return DS.Event.fill
    }

    static func ribbonColors(_ occurrence: Occurrence, tint: Color, colors: [String: String]) -> [Color] {
        guard occurrence.behavior == .event, let others = occurrence.meeting?.alsoOnCalendarIDs,
              !others.isEmpty else { return [tint] }
        return [tint] + others.compactMap { colors[$0].map(calendarTint) }
    }
}

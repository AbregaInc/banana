import SwiftUI

enum EventStateStyle {
    static func fillOpacity(_ occurrence: Occurrence) -> Double {
        if occurrence.showsAsFree { return DS.Event.quietFill }
        if occurrence.meeting?.myResponse == .needsAction { return DS.Event.quietFill }
        return DS.Event.fill
    }

    static func ribbonColors(_ occurrence: Occurrence, tint: Color, colors: [String: String]) -> [Color] {
        guard occurrence.behavior == .event, let others = occurrence.meeting?.alsoOnCalendarIDs,
              !others.isEmpty else { return [tint] }
        return [tint] + others.compactMap { colors[$0].map(calendarTint) }
    }
}

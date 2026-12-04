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

    static func ribbonInset(_ ribbons: [Color]) -> CGFloat { ribbons.count > 1 ? DS.Event.calendarDot + DS.Space.xs : 0 }
}

extension View {
    func eventStateTreatment(_ meeting: MeetingInfo?, tint: Color, cornerRadius: CGFloat = 4) -> some View {
        eventReplyTreatment(tentative: meeting?.myResponse == .tentative,
                            needsAction: meeting?.myResponse == .needsAction,
                            tint: tint, cornerRadius: cornerRadius)
    }
}

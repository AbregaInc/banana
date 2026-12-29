import SwiftUI

extension CalendarEventPaint {
    init(occurrence: Occurrence, tint: Color, ribbons: [Color], startText: String,
         timeRange: String, returnCaption: String?, conflict: Bool = false, selected: Bool = false,
         saving: Bool = false, now: Date = Date()) {
        self.init(title: occurrence.title, start: occurrence.start, startText: startText,
                  timeRange: timeRange, icon: occurrence.icon)
        isTask = occurrence.behavior == .task
        isEvent = occurrence.behavior == .event
        isMoment = occurrence.behavior == .cue || occurrence.behavior == .alarm
        hasScheduledTime = occurrence.hasScheduledTime
        completed = occurrence.completed
        skipped = occurrence.skipped
        othersDeclined = occurrence.meeting?.othersAllDeclined == true
        showsAsFree = occurrence.showsAsFree
        tentative = occurrence.meeting?.myResponse == .tentative
        needsAction = occurrence.meeting?.myResponse == .needsAction
        self.tint = tint
        self.ribbons = ribbons
        self.selected = selected
        self.conflict = conflict
        reservesSyncBadge = saving || occurrence.syncState != nil
        let treatment = EventStateStyle.emphasis(occurrence, now: now, conflict: conflict, saving: saving)
        emphasis = treatment
        fillOpacity = EventStateStyle.fillOpacity(occurrence, emphasis: treatment)
        self.returnCaption = returnCaption
        if let meeting = occurrence.meeting {
            if meeting.isVirtual { location = meeting.platform?.label ?? "Video call" }
            else if let address = meeting.address, !address.isEmpty { location = address }
        }
    }
}

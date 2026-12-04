import Foundation

extension PendingCalendarWrite {
    var optimisticOccurrence: Occurrence {
        Occurrence(
            id: "pending:\(id.uuidString)",
            seriesID: nil, slotID: nil,
            source: .external, behavior: .event,
            schedule: OccurrenceSchedule(mode: .fixed, moveable: false),
            writePolicy: .none,
            title: input.title,
            icon: "calendar",
            tint: .gray,
            start: input.start,
            end: input.isAllDay ? input.end : input.end,
            hasScheduledTime: !input.isAllDay,
            meeting: MeetingInfo(
                start: input.start,
                end: input.end,
                coordinate: nil,
                address: input.location,
                isVirtual: false,
                title: input.title,
                eventID: nil,
                calendarID: calendarID),
            syncState: state == .failed ? .failed : (PendingCalendarWriteRules.showsSyncIndicator(state: state) ? .syncing : nil),
            pendingWriteID: id)
    }
}

extension PendingCalendarWriteStore {
    var optimisticOccurrences: [Occurrence] { pending.map(\.optimisticOccurrence) }
}

extension PendingCalendarWriteStore {
    @discardableResult
    func reconcile(against occurrences: [Occurrence],
                   extraConfirmedIDs: Set<String> = [],
                   coveredRange: (start: Date, end: Date)? = nil,
                   coveredCalendarIDs: Set<String>? = nil,
                   readWasComplete: Bool = true,
                   now: Date = Date()) -> Bool {
        let ids = Set(occurrences.compactMap(\.externalEventID)).union(extraConfirmedIDs)
        let signatures = Set(occurrences.filter { $0.source == .external }
            .map { PendingCalendarWriteStore.signature(title: $0.title, start: $0.start) })
        return reconcile(confirmedRemoteIDs: ids, confirmedSignatures: signatures,
                         coveredRange: coveredRange, coveredCalendarIDs: coveredCalendarIDs,
                         readWasComplete: readWasComplete, now: now)
    }
}

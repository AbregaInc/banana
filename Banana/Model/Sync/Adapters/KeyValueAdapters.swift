import Foundation

enum KeyValueAdapters {
    @MainActor
    static func adapter(_ stores: SyncStores) -> BoundAdapter {
        let durations = stores.taskDurations, anchors = stores.reminderAnchors
        let missed = stores.missedRepeats, answers = stores.anchorSuggestions
        let byTitle: @Sendable (String) -> Bool = { $0.hasPrefix("title:") }
        return BoundAdapter("key-value", [
            .keyed(TaskDurationStore.syncType, shape: .fields,
                   entries: { durations.syncEntries },
                   set: { durations.applySynced($0) },
                   seedClock: { durations.syncEntry($0)?.updatedAt }),
            .keyed(ReminderAnchors.syncType, hashKey: byTitle,
                   entries: { [weak anchors] in anchors?.rules ?? [:] },
                   set: { [weak anchors] in anchors?.applySynced(rules: $0) }),
            .keyed(ReminderAnchors.syncUsualType, hashKey: byTitle,
                   entries: { [weak anchors] in anchors?.usual ?? [:] },
                   set: { [weak anchors] in anchors?.applySynced(usual: $0) }),
            .keyed(MissedRepeats.syncType, hashKey: byTitle,
                   entries: { [weak missed] in missed?.syncEntries ?? [:] },
                   set: { [weak missed] in missed?.applySynced($0) }),
            .keyed(AnchorSuggestionStore.syncDeclinedType,
                   entries: { [weak answers] in Dictionary(uniqueKeysWithValues: (answers?.syncDeclined ?? []).map { ($0, true) }) },
                   set: { [weak answers] changes in answers?.applySynced(declined: changes.mapValues { $0 ?? false }) }),
            .keyed(AnchorSuggestionStore.syncNotNowType,
                   entries: { [weak answers] in Dictionary(uniqueKeysWithValues: (answers?.syncNotNow ?? []).map { ($0, true) }) },
                   set: { [weak answers] changes in answers?.applySynced(notNow: changes.mapValues { $0 ?? false }) }),
            .keyed(GuestPicks.syncType, shape: .fields, hashKey: { _ in true },
                   entries: { GuestPicks.syncEntries },
                   set: { GuestPicks.applySynced($0) }),
        ])
    }
}

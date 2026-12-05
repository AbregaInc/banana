import Foundation

extension SyncAdapters {
    static func everythingElse(_ stores: SyncStores) -> [any RecordAdapter] {
        func control<T: Codable>(_ kind: ControlKind, _ source: CloudControlSource, _ model: T.Type,
                                 _ shape: SyncShape = .fields) -> SyncBinding {
            ControlsAdapter.binding(LegacyInventory.controlKinds[kind.rawValue]!, kind: kind, source: source,
                                    codec: .model(model, shape: shape), editedAt: { _, _ in nil })
        }
        var adapters: [any RecordAdapter] = [
            BoundAdapter("routines, alarms and wake sounds", [
                control(.routine, stores.routines, Routine.self),
                control(.alarm, stores.alarms, OneOffAlarm.self),
                control(.wake, stores.wake, WakeSource.self, .wrapped),
            ]),
            BoundAdapter("timeline", [
                control(.timelineOverride, stores.exceptions, ExceptionStore.Kind.self, .wrapped),
                control(.timelineExtra, stores.exceptions, ExceptionStore.Extra.self),
            ]),
        ]
        #if BANANA_MODULE_PODCASTS
        adapters += [
            BoundAdapter("podcast library", [
                control(.show, stores.library, PodcastSubscription.self),
                control(.podcast, stores.library, PodcastSettings.self),
                PodcastProgressAdapter.binding(stores.library),
            ]),
            ListenAdapter.adapter(stores.listenHistory),
            BoundAdapter("skip plans", [
                control(.skipPlan, stores.skipPlans, StoredSkipPlan.self),
                control(.adSlots, stores.skipPlans, DeclaredAdSlots.self),
                control(.skipCorrection, stores.skipPlans, Int.self, .wrapped),
            ]),
            BoundAdapter("narrator voices", [
                control(.narratorReading, stores.narratorVoices, NarratorVoiceStore.Reading.self),
                control(.narratorGender, stores.narratorVoices, NarratorVoiceStore.Reading.self),
                control(.narratorOverride, stores.narratorVoices, VoiceGender.self, .wrapped),
            ]),
            TranscriptAdapter.adapter(TranscriptStore.shared),
        ]
        #endif
        #if BANANA_MODULE_NOTES
        adapters.append(VoiceNoteAdapter.adapter(stores.voiceNotes))
        #endif
        adapters += [
            SettingsAdapters.adapter(stores),
            KeyValueAdapters.adapter(stores),
            BookingTypeAdapter.adapter(stores.bookingTypes),
            WhereaboutsAdapter.adapter(WhereaboutsStore.shared),
            AssistantConversationAdapter.adapter(assistantSyncSource),
        ]
        #if BANANA_MODULE_PODCASTS && BANANA_MODULE_NOTES
        assert(Set(adapters.flatMap(\.types)) == Set(EverythingElseTypes.all), "EverythingElseTypes is out of date")
        #endif
        return adapters
    }

    private static var assistantSyncSource: AssistantConversationSyncSource {
        #if BANANA_AI
        AssistantStore.shared
        #else
        emptyAssistantSyncSource
        #endif
    }

    #if !BANANA_AI
    @MainActor
    private final class EmptyAssistantConversationSyncSource: AssistantConversationSyncSource {
        func syncSnapshotConversations() -> [String: AssistantSyncedConversation] { [:] }
        func syncSeedClock(for syncId: String) -> Date? { nil }
        func adoptSyncedConversationsFromCloud(_ incoming: [AssistantSyncedConversation]) -> [String: SyncApplied] { [:] }
        func removeSyncedConversationsFromCloud(_ ids: [String]) {}
    }

    private static let emptyAssistantSyncSource = EmptyAssistantConversationSyncSource()
    #endif

    static func prepareEverythingElse() async {
        #if BANANA_MODULE_PODCASTS
        Task { await TranscriptStore.shared.prepareSyncIndex() }
        #endif
        #if BANANA_AI
        Task { await AssistantStore.shared.refreshSyncCache() }
        #endif
    }
}

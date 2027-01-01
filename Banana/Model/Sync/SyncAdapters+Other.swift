import Foundation

extension SyncAdapters {
    static func everythingElse(_ stores: SyncStores) -> [any RecordAdapter] {
        func control<T: Codable>(_ kind: ControlKind, _ source: CloudControlSource, _ model: T.Type,
                                 _ shape: SyncShape = .fields) -> SyncBinding {
            ControlsAdapter.binding(LegacyInventory.controlKinds[kind.rawValue]!, kind: kind, source: source,
                                    codec: .model(model, shape: shape), editedAt: { _, _ in nil })
        }
        var routines = control(.routine, stores.routines, Routine.self)
        let routineStore = stores.routines
        let routineType = routines.type
        routines.pullCompleted = {
            Task { @MainActor in
                let order = await SpaceSyncLaunch.accountOrder(type: routineType)
                routineStore.dropRedundantDefaults(order: Dictionary(uniqueKeysWithValues: order.compactMap { id, seq in
                    UUID(uuidString: id).map { ($0, seq) }
                }))
            }
        }
        routines.joinAccount = { records, deletedHere in
            Set(routineStore.joinAccount(records, deletedHere: Set(deletedHere.compactMap(UUID.init(uuidString:)))).map(\.uuidString))
        }
        var adapters: [any RecordAdapter] = [
            BoundAdapter("routines, alarms and wake sounds", [
                routines,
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
            MorningBriefingAdapter.adapter(morningBriefingSyncSource),
            MessagingSyncAdapter.adapter(messagingSyncSource),
            DesktopPeerSyncAdapter.adapter(desktopPeerSyncSource),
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

    private static var morningBriefingSyncSource: MorningBriefingSyncSource {
        #if BANANA_AI
        MorningBriefingStore.shared
        #else
        emptyMorningBriefingSyncSource
        #endif
    }

    #if !BANANA_AI
    @MainActor
    private final class EmptyMorningBriefingSyncSource: MorningBriefingSyncSource {
        func syncSnapshotBriefings() -> [String: MorningBriefingSnapshot] { [:] }
        func syncBriefingSeedClock(for dayKey: String) -> Date? { nil }
        func adoptSyncedBriefingsFromCloud(_ incoming: [MorningBriefingSnapshot]) -> [String: SyncApplied] { [:] }
        func removeSyncedBriefingsFromCloud(_ ids: [String]) {}
    }

    private static let emptyMorningBriefingSyncSource = EmptyMorningBriefingSyncSource()
    #endif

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

    private static var messagingSyncSource: MessagingRelaySyncSource {
        #if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        MacWhatsAppRelayHost.shared
        #elseif os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        MobileWhatsAppRelayClient.shared
        #else
        emptyMessagingSyncSource
        #endif
    }

    #if !(BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED && (os(macOS) || os(iOS)))
    @MainActor
    private final class EmptyMessagingRelaySyncSource: MessagingRelaySyncSource {
        func syncSnapshotMessagingStates() -> [String: MessagingRelayState] { [:] }
        func syncSnapshotMessagingThreads() -> [String: MessagingRelayThread] { [:] }
        func syncSnapshotMessagingActions() -> [String: MessagingRelayAction] { [:] }
        func adoptSyncedMessagingStates(_ incoming: [(id: String, state: MessagingRelayState)]) -> [String: SyncApplied] { [:] }
        func adoptSyncedMessagingThreads(_ incoming: [(id: String, thread: MessagingRelayThread)]) -> [String: SyncApplied] { [:] }
        func adoptSyncedMessagingActions(_ incoming: [(id: String, action: MessagingRelayAction)]) -> [String: SyncApplied] { [:] }
        func removeSyncedMessagingRecords(type: String, ids: [String]) {}
        func noteMissingMessagingSyncKey() {}
    }

    private static let emptyMessagingSyncSource = EmptyMessagingRelaySyncSource()
    #endif

    private static var desktopPeerSyncSource: DesktopPeerSyncSource {
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        DesktopAssistantLink.shared
        #else
        emptyDesktopPeerSyncSource
        #endif
    }

    #if !(BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT)
    @MainActor
    private final class EmptyDesktopPeerSyncSource: DesktopPeerSyncSource {
        func syncSnapshotDesktopPeers() -> [String: DesktopPeerRecord] { [:] }
        func adoptSyncedDesktopPeers(_ incoming: [(id: String, record: DesktopPeerRecord)]) -> [String: SyncApplied] { [:] }
        func removeSyncedDesktopPeers(_ ids: [String]) {}
        func noteMissingDesktopPeerSyncKey() {}
    }

    private static let emptyDesktopPeerSyncSource = EmptyDesktopPeerSyncSource()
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

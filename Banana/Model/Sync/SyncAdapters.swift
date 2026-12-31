import Foundation

@MainActor
struct SyncStores {
    let routines: RoutineStore
    let alarms: AlarmStore
    let wake: WakeStore
    let exceptions: ExceptionStore
    let taskDurations: TaskDurationStore
    let reminderAnchors: ReminderAnchors
    let missedRepeats: MissedRepeats
    let anchorSuggestions: AnchorSuggestionStore
    let bookingTypes: BookingTypeStore
    #if BANANA_MODULE_PODCASTS
    var library: PodcastLibrary! = nil
    var listenHistory: ListenHistoryStore! = nil
    var skipPlans: SkipPlanStore! = nil
    var narratorVoices: NarratorVoiceStore! = nil
    #endif
    #if BANANA_MODULE_NOTES
    var voiceNotes: VoiceNoteStore! = nil
    #endif
    #if BANANA_MODULE_WORKOUTS
    var fitness: FitnessStore! = nil
    var health: HealthKitStore! = nil
    var removalInbox: HealthRemovalInbox! = nil
    var revertInbox: WorkoutRevertInbox! = nil
    #endif
    #if BANANA_MODULE_FOOD
    var wellness: WellnessStore! = nil
    var myFoods: MyFoodsStore! = nil
    var mealInbox: MealInboxStore! = nil
    var mealPhotos: MealPhotoStore! = nil
    var mealPhotoLedger: MealPhotoLedger! = nil
    var mealPhotoScanReports: MealPhotoScanReports! = nil
    var mealEstimators: MealEstimators! = nil
    #endif
    let smart: SmartScheduleStore
    let settings: AppSettings
    let modules: ModuleStore
    let hubStatus: HubStatusStore
}

@MainActor
enum SyncAdapters {
    static func all(_ stores: SyncStores) -> [any RecordAdapter] {
        #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_FOOD
        healthAndFood(stores) + everythingElse(stores)
        #else
        everythingElse(stores)
        #endif
    }

    static func clearLocalData(_ stores: SyncStores, previousAccount: String? = nil) async -> Int? {
        guard LegacyTier.allCases.allSatisfy({ !LegacyCloud.mayWrite($0) }) else { return nil }
        #if BANANA_AI
        do { try AssistantStore.shared.eraseHistory(for: previousAccount ?? AssistantStore.shared.historyOwner) }
        catch { return nil }
        #endif
        await prepareEverythingElse()
        let reset: Set<String> = ["health.snapshot", "podcast.progress", "podcast.transcript"]
        var count = 0
        for adapter in all(stores) {
            for type in adapter.types where !reset.contains(type) {
                let ids = Array(adapter.snapshot(type).keys)
                guard !ids.isEmpty else { continue }
                adapter.remove(type, ids: ids.sorted())
                count += ids.count
            }
        }
        #if BANANA_MODULE_PODCASTS
        stores.library.clearProgressForAccountChange()
        TranscriptStore.shared.clearForAccountChange()
        #endif
        stores.settings.resetForAccountChange()
        stores.modules.resetForAccountChange()
        stores.smart.resetForAccountChange()
        stores.routines.resetForAccountChange()
        stores.hubStatus.resetForAccountChange()
        WhereaboutsStore.shared.resetForAccountChange()
        #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        MobileWhatsAppRelayClient.shared.clearAllLocalData()
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        await MobileWhatsApp.shared.discardHubArchive()
        #endif
        #elseif os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        MacWhatsAppRelayHost.shared.clearAllLocalData()
        #endif
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        DesktopAssistantLink.shared.clearSyncedPeerDataForAccountChange()
        #endif
        #if BANANA_MODULE_WORKOUTS
        stores.health.clearForAccountChange()
        stores.removalInbox.clearForAccountChange()
        stores.revertInbox.clearForAccountChange()
        #endif
        return count
    }
}

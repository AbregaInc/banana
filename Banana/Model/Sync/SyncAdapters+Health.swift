#if BANANA_MODULE_WORKOUTS
import Foundation

extension SyncAdapters {
    static func healthAndFood(_ stores: SyncStores) -> [any RecordAdapter] {
        let isHub = DeviceRole.current.isHub
        let hooks = HealthFood.EngineHooks(
            ensureBlob: { type, id, field in
                guard let engine = await MainActor.run(body: { SpaceSyncLaunch.engine }) else { return false }
                return await engine.ensureBlob(type: type, id: id, field: field)
            },
            replay: { types in
                guard let engine = await MainActor.run(body: { SpaceSyncLaunch.engine }) else { return }
                await engine.replay(types: types)
            })
        let directory = AppSupport.directory.appending(path: "SpaceSync", directoryHint: .isDirectory)

        let snapshot = HealthSnapshotAdapter(port: stores.health, isHub: isHub, directory: directory)
        stores.health.onSnapshotChange = { [weak snapshot] urgent in snapshot?.snapshotChanged(urgent: urgent) }
        let workouts = WorkoutAdapter(port: stores.fitness, isHub: isHub, hooks: hooks, directory: directory)
        stores.fitness.fetchSpaceSamples = { id in
            await hooks.ensureBlob(WorkoutAdapter.type, id.uuidString, WorkoutAdapter.samples)
        }
        if !reportingHealth {
            reportingHealth = true
            ControlChangeReporter.alsoReportHealthToSpace()
        }
        SpaceSyncQuestions.shared.hasHealthData = { [weak wellness = stores.wellness, weak fitness = stores.fitness,
                                                     weak health = stores.health] in
            !(wellness?.meals.isEmpty ?? true) || !(wellness?.supplements.isEmpty ?? true)
                || !(fitness?.summaries.isEmpty ?? true) || (isHub && health?.hasData == true)
        }

        SpaceSyncQuestions.shared.consentChanged = { [weak health = stores.health] consent in
            health?.setShowsNoHealth(!isHub && !consent)
        }

        let adapters: [any RecordAdapter] = [
            WellnessAdapter(port: stores.wellness),
            HealthFood.ControlSourceAdapter(source: stores.wellness, kinds: FoodKinds.wellnessControls, editedAt: { _, _ in nil }),
            HealthFood.ControlSourceAdapter(source: stores.myFoods, kinds: [FoodKinds.myFood], editedAt: { _, _ in nil }),
            HealthFood.ControlSourceAdapter(source: stores.mealInbox, kinds: [FoodKinds.mealInbox], editedAt: { _, _ in nil }),
            MealPhotoAdapter(photos: stores.mealPhotos, editedAt: { _, _ in nil }),
            HealthFood.ControlSourceAdapter(source: stores.mealPhotoLedger, kinds: [FoodKinds.mealPhotoFound], editedAt: { _, _ in nil }),
            HealthFood.KeyedValuesAdapter(type: FoodSearchPicks.spaceType, port: FoodSearchPicksPort(), whole: false),
            HealthFood.KeyedValuesAdapter(type: MealEstimators.spaceType, port: MealEstimatorsPort(stores.mealEstimators),
                                          whole: true) { $0.at },
            HealthFood.KeyedValuesAdapter(type: MealPhotoScanReports.spaceType, port: MealPhotoScanReportsPort(stores.mealPhotoScanReports),
                                          whole: true) { $0.checkedAt ?? $0.completedAt },
            snapshot,
            workouts,
            HealthRequestsAdapter(type: HealthRemovalInbox.spaceType, port: stores.removalInbox),
            HealthRequestsAdapter(type: WorkoutRevertInbox.spaceType, port: stores.revertInbox),
        ]
        assert(adapters.flatMap(\.types).sorted() == HealthFood.types.sorted(), "one adapter for each of HealthFood.types")
        return adapters
    }

    private static var reportingHealth = false

}
#endif

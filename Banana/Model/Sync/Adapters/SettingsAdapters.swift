import Foundation

enum SettingsAdapters {
    @MainActor
    static func adapter(_ stores: SyncStores) -> BoundAdapter {
        let settings = stores.settings, modules = stores.modules, smart = stores.smart, hub = stores.hubStatus
        var smartSettings = SyncBinding.stamped(
            SmartScheduleStore.syncSettingsType, id: SmartScheduleStore.syncSettingsID,
            value: { [weak smart] in smart?.syncSettingsSnapshot },
            stamp: { (value: SmartScheduleStore.CloudSettingsSnapshot) in value.updatedAt },
            ownStamp: { [weak smart] in smart?.syncSettingsUpdatedAt },
            adopt: { [weak smart] value in smart?.adoptSyncedSettings(value) })
        smartSettings.joinAccount = { [weak smart] records, _ in
            if let record = records.first(where: { $0.id == SmartScheduleStore.syncSettingsID && !$0.isDeleted }),
               let held = try? SyncShape.wrapped.decode(SmartScheduleStore.CloudSettingsSnapshot.self, from: record.fields) {
                smart?.joinAccount(held)
            }
            return []
        }
        return BoundAdapter("settings", [
            .single(AppSettings.syncType, id: AppSettings.syncID, shape: .fields,
                    value: { [weak settings] in settings?.syncSnapshot },
                    apply: { [weak settings] value, fields in
                        settings?.applySynced(value, cleared: Set(fields.filter { $0.value.isNull }.keys))
                        return .taken
                    },
                    defaultValue: { AppSettings.syncDefault }),
            .single(ModuleStore.syncType, id: ModuleStore.syncID, shape: .wrapped,
                    value: { [weak modules] in modules?.choice },
                    apply: { [weak modules] (value: ModuleChoice, _) in
                        modules?.applySynced(value)
                        return .taken
                    },
                    defaultValue: { ModuleChoice.everything }),
            smartSettings,
            .single(SmartScheduleStore.syncWakePlanType, id: SmartScheduleStore.syncWakePlanID, shape: .wrapped,
                    value: { [weak smart] in smart?.syncWakePlan },
                    apply: { [weak smart] (value: SmartScheduleStore.CloudWakePlanSnapshot, _) in
                        smart?.adoptSyncedWakePlan(value)
                        return .taken
                    },
                    seedClock: { [weak smart] in smart?.syncWakePlan?.generatedAt }),
            .single(HubStatusStore.syncStatusType, id: HubStatusStore.syncStatusID, shape: .wrapped,
                    value: { [weak hub] in
                        guard let status = hub?.status, status.updatedAt != .distantPast else { return nil }
                        return status
                    },
                    apply: { [weak hub] (value: HubStatus, _) in
                        hub?.adoptSynced(value)
                        return .taken
                    },
                    seedClock: { [weak hub] in hub?.status.updatedAt }),
            .single(HubStatusStore.syncRequestType, id: HubStatusStore.syncRequestID, shape: .fields,
                    value: { [weak hub] in
                        guard let requests = hub?.syncRequests, requests != HubRequests() else { return nil }
                        return requests
                    },
                    apply: { [weak hub] (value: HubRequests, _) in
                        hub?.adoptSynced(value)
                        return .taken
                    },
                    seedClock: { [weak hub] in hub?.syncRequests.watchResync }),
        ])
    }
}

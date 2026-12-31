import Foundation

enum PoolLength: String, Codable, CaseIterable, Identifiable {
    case yards25, meters25, meters33, meters50

    var id: String { rawValue }

    var meters: Double {
        switch self {
        case .yards25:  return 22.86
        case .meters25: return 25
        case .meters33: return 33.33
        case .meters50: return 50
        }
    }

    var label: String {
        switch self {
        case .yards25:  return "25 yards"
        case .meters25: return "25 meters"
        case .meters33: return "33⅓ meters"
        case .meters50: return "50 meters (long course)"
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    @Published var distanceUnit: DistanceUnit {
        didSet {
            #if BANANA_MODULE_WORKOUTS
            MetricKind.imperial = distanceUnit == .miles
            #endif
            save()
        }
    }
    @Published var poolLength: PoolLength { didSet { save() } }
    @Published var watchAudioQuality: WatchAudioQuality { didSet { save() } }
    @Published var recordListenLocation: Bool { didSet { save() } }
    @Published var automaticAdSkip: Bool { didSet { save() } }
    @Published var eventAlertLeads: [Int] { didSet { save() } }
    @Published var mapsProvider: MapsProvider? { didSet { save() } }

    @Published var sleepTimerMinutes: Int { didSet { save() } }
    @Published var autoSleepTimer: Bool { didSet { save() } }
    @Published var autoSleepAfterHour: Int { didSet { save() } }
    @Published var macMorningBriefing: Bool { didSet { save() } }
    @Published var mealPhotoScanEnabled: Bool { didSet { save(); Self.mealPhotoScanChanged() } }
    @Published var mealPhotoScanSince: Date? { didSet { save(); Self.mealPhotoScanChanged() } }
    @Published var mealPhotoAskEnabled: Bool { didSet { save(); Self.mealPhotoScanChanged() } }
    @Published var mailNotificationsEnabled: Bool { didSet { save(); Self.mailNotificationsChanged() } }
    @Published var mailDefaultReplyAll: Bool { didSet { UserDefaults.standard.set(mailDefaultReplyAll, forKey: Self.mailDefaultReplyAllKey); save() } }
    @Published var whatsAppCloudSyncEnabled: Bool { didSet { save(); Self.whatsAppCloudSyncChanged() } }

    static let mealPhotoScanDidChange = Notification.Name("AppSettings.mealPhotoScanDidChange")
    static let mailNotificationsDidChange = Notification.Name("AppSettings.mailNotificationsDidChange")
    static let whatsAppCloudSyncDidChange = Notification.Name("AppSettings.whatsAppCloudSyncDidChange")

    private(set) static weak var live: AppSettings?

    var onChange: (() -> Void)?

    static let sleepDurationOptions = [15, 30, 45, 60, 90]
    static let mailDefaultReplyAllKey = "mailDefaultReplyAll"

    private static let storageKey = "appSettings"
    private let key = AppSettings.storageKey

    private let cloud = LegacyKVS.shared
    private var applyingRemote = false

    struct Snapshot: Codable, Equatable {
        var distanceUnit: DistanceUnit?
        var poolLength: PoolLength?
        var watchAudioQuality: WatchAudioQuality?
        var recordListenLocation: Bool?
        var automaticAdSkip: Bool?
        var eventAlertLeads: [Int]?
        var mapsProvider: MapsProvider?
        var sleepTimerMinutes: Int?
        var autoSleepTimer: Bool?
        var autoSleepAfterHour: Int?
        var macMorningBriefing: Bool?
        var mealPhotoScanEnabled: Bool?
        var mealPhotoScanSince: Date?
        var mealPhotoAskEnabled: Bool?
        var mailNotificationsEnabled: Bool?
        var mailDefaultReplyAll: Bool?
        var whatsAppCloudSyncEnabled: Bool?
    }

    init() {
        let snapshot = Self.load(key: key)
        distanceUnit = snapshot?.distanceUnit ?? Self.localeDefault()
        poolLength = snapshot?.poolLength ?? .yards25
        watchAudioQuality = snapshot?.watchAudioQuality ?? .original
        #if BANANA_MODULE_WORKOUTS
        MetricKind.imperial = (snapshot?.distanceUnit ?? Self.localeDefault()) == .miles
        #endif
        recordListenLocation = snapshot?.recordListenLocation ?? false
        automaticAdSkip = snapshot?.automaticAdSkip ?? true
        eventAlertLeads = snapshot?.eventAlertLeads ?? EventAlertPlan.defaultLeads
        mapsProvider = snapshot?.mapsProvider
        sleepTimerMinutes = snapshot?.sleepTimerMinutes ?? 45
        autoSleepTimer = snapshot?.autoSleepTimer ?? true
        autoSleepAfterHour = snapshot?.autoSleepAfterHour ?? 21
        macMorningBriefing = snapshot?.macMorningBriefing ?? true
        mealPhotoScanEnabled = snapshot?.mealPhotoScanEnabled ?? false
        mealPhotoScanSince = snapshot?.mealPhotoScanSince
        mealPhotoAskEnabled = snapshot?.mealPhotoAskEnabled ?? true
        mailNotificationsEnabled = snapshot?.mailNotificationsEnabled ?? true
        mailDefaultReplyAll = snapshot?.mailDefaultReplyAll ?? true
        whatsAppCloudSyncEnabled = snapshot?.whatsAppCloudSyncEnabled ?? true
        UserDefaults.standard.set(mailDefaultReplyAll, forKey: Self.mailDefaultReplyAllKey)

        LegacyKVS.observeExternalChanges(tier: .personal) { [weak self] in self?.applyFromCloud() }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.cloud.synchronize()
            self.applyFromCloud()
        }
        LaunchClock.mark("settings.init")
        Self.live = self
    }

    #if BANANA_MODULE_FOOD
    var mealPhotoScan: MealPhotoScanPrefs {
        MealPhotoScanPrefs(enabled: mealPhotoScanEnabled, since: mealPhotoScanSince, ask: mealPhotoAskEnabled)
    }

    func setMealPhotoScan(_ on: Bool, now: Date = Date()) {
        guard on != mealPhotoScanEnabled else { return }
        if on { mealPhotoScanSince = MealPhotoScanPrefs.defaultSince(now: now) }
        mealPhotoScanEnabled = on
    }

    static var currentMealPhotoScan: MealPhotoScanPrefs {
        if let live { return live.mealPhotoScan }
        let cloud = LegacyKVS.shared.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        let local = load(key: storageKey)
        return MealPhotoScanPrefs(
            enabled: cloud?.mealPhotoScanEnabled ?? local?.mealPhotoScanEnabled ?? false,
            since: cloud?.mealPhotoScanSince ?? local?.mealPhotoScanSince,
            ask: cloud?.mealPhotoAskEnabled ?? local?.mealPhotoAskEnabled ?? true)
    }
    #endif

    private static func mealPhotoScanChanged() {
        NotificationCenter.default.post(name: mealPhotoScanDidChange, object: nil)
    }

    static var currentMailNotificationsEnabled: Bool {
        if let live { return live.mailNotificationsEnabled }
        let cloud = LegacyKVS.shared.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        let local = load(key: storageKey)
        return cloud?.mailNotificationsEnabled ?? local?.mailNotificationsEnabled ?? true
    }

    private static func mailNotificationsChanged() {
        NotificationCenter.default.post(name: mailNotificationsDidChange, object: nil)
    }

    static var currentWhatsAppCloudSyncEnabled: Bool {
        if let live { return live.whatsAppCloudSyncEnabled }
        let cloud = LegacyKVS.shared.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        let local = load(key: storageKey)
        return cloud?.whatsAppCloudSyncEnabled ?? local?.whatsAppCloudSyncEnabled ?? true
    }

    private static func whatsAppCloudSyncChanged() {
        NotificationCenter.default.post(name: whatsAppCloudSyncDidChange, object: nil)
    }

    private func save() {
        guard !applyingRemote else { return }
        let snapshot = Snapshot(distanceUnit: distanceUnit, poolLength: poolLength,
                                watchAudioQuality: watchAudioQuality,
                                recordListenLocation: recordListenLocation,
                                automaticAdSkip: automaticAdSkip,
                                eventAlertLeads: eventAlertLeads,
                                mapsProvider: mapsProvider,
                                sleepTimerMinutes: sleepTimerMinutes, autoSleepTimer: autoSleepTimer,
                                autoSleepAfterHour: autoSleepAfterHour, macMorningBriefing: macMorningBriefing,
                                mealPhotoScanEnabled: mealPhotoScanEnabled,
                                mealPhotoScanSince: mealPhotoScanSince,
                                mealPhotoAskEnabled: mealPhotoAskEnabled,
                                mailNotificationsEnabled: mailNotificationsEnabled,
                                mailDefaultReplyAll: mailDefaultReplyAll,
                                whatsAppCloudSyncEnabled: whatsAppCloudSyncEnabled)
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: key)
            cloud.set(data, forKey: key)
            cloud.synchronize()
        }
        SyncReport.changed(Self.syncType, [Self.syncID])
        onChange?()
    }

    private func applyFromCloud() {
        guard let data = cloud.data(forKey: key),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        applyingRemote = true
        var changed = false
        if let v = snap.distanceUnit, v != distanceUnit { distanceUnit = v; changed = true }
        if let v = snap.poolLength, v != poolLength { poolLength = v; changed = true }
        if let v = snap.watchAudioQuality, v != watchAudioQuality { watchAudioQuality = v; changed = true }
        if let v = snap.recordListenLocation, v != recordListenLocation { recordListenLocation = v; changed = true }
        if let v = snap.automaticAdSkip, v != automaticAdSkip { automaticAdSkip = v; changed = true }
        if let v = snap.eventAlertLeads, v != eventAlertLeads { eventAlertLeads = v; changed = true }
        if let v = snap.mapsProvider, v != mapsProvider { mapsProvider = v; changed = true }
        if let v = snap.sleepTimerMinutes, v != sleepTimerMinutes { sleepTimerMinutes = v; changed = true }
        if let v = snap.autoSleepTimer, v != autoSleepTimer { autoSleepTimer = v; changed = true }
        if let v = snap.autoSleepAfterHour, v != autoSleepAfterHour { autoSleepAfterHour = v; changed = true }
        if let v = snap.macMorningBriefing, v != macMorningBriefing { macMorningBriefing = v; changed = true }
        if let v = snap.mealPhotoScanSince, v != mealPhotoScanSince { mealPhotoScanSince = v; changed = true }
        if let v = snap.mealPhotoScanEnabled, v != mealPhotoScanEnabled { mealPhotoScanEnabled = v; changed = true }
        if let v = snap.mealPhotoAskEnabled, v != mealPhotoAskEnabled { mealPhotoAskEnabled = v; changed = true }
        if let v = snap.mailNotificationsEnabled, v != mailNotificationsEnabled { mailNotificationsEnabled = v; changed = true }
        if let v = snap.mailDefaultReplyAll, v != mailDefaultReplyAll { mailDefaultReplyAll = v; changed = true }
        if let v = snap.whatsAppCloudSyncEnabled, v != whatsAppCloudSyncEnabled { whatsAppCloudSyncEnabled = v; changed = true }
        applyingRemote = false
        guard changed else { return }
        UserDefaults.standard.set(data, forKey: key)
        LegacyCloud.applyingFromCloud { SyncReport.changed(Self.syncType, [Self.syncID]) }
        onChange?()
    }

    static let syncType = "core.appSettings"
    static let syncID = "appSettings"

    var syncSnapshot: Snapshot {
        Snapshot(distanceUnit: distanceUnit, poolLength: poolLength, watchAudioQuality: watchAudioQuality,
                 recordListenLocation: recordListenLocation, automaticAdSkip: automaticAdSkip,
                 eventAlertLeads: eventAlertLeads, mapsProvider: mapsProvider,
                 sleepTimerMinutes: sleepTimerMinutes, autoSleepTimer: autoSleepTimer,
                 autoSleepAfterHour: autoSleepAfterHour, macMorningBriefing: macMorningBriefing,
                 mealPhotoScanEnabled: mealPhotoScanEnabled,
                 mealPhotoScanSince: mealPhotoScanSince, mealPhotoAskEnabled: mealPhotoAskEnabled,
                 mailNotificationsEnabled: mailNotificationsEnabled,
                 mailDefaultReplyAll: mailDefaultReplyAll,
                 whatsAppCloudSyncEnabled: whatsAppCloudSyncEnabled)
    }

    static var syncDefault: Snapshot {
        Snapshot(distanceUnit: localeDefault(), poolLength: .yards25, watchAudioQuality: .original,
                 recordListenLocation: false, automaticAdSkip: true, eventAlertLeads: EventAlertPlan.defaultLeads,
                 mapsProvider: nil, sleepTimerMinutes: 45, autoSleepTimer: true, autoSleepAfterHour: 21,
                 macMorningBriefing: true, mealPhotoScanEnabled: false,
                 mealPhotoScanSince: nil, mealPhotoAskEnabled: true,
                 mailNotificationsEnabled: true,
                 mailDefaultReplyAll: true,
                 whatsAppCloudSyncEnabled: true)
    }

    func resetForAccountChange() {
        let fresh = Self.syncDefault
        applyingRemote = true
        distanceUnit = fresh.distanceUnit ?? Self.localeDefault()
        poolLength = fresh.poolLength ?? .yards25
        watchAudioQuality = fresh.watchAudioQuality ?? .original
        recordListenLocation = fresh.recordListenLocation ?? false
        automaticAdSkip = fresh.automaticAdSkip ?? true
        eventAlertLeads = fresh.eventAlertLeads ?? EventAlertPlan.defaultLeads
        mapsProvider = nil
        sleepTimerMinutes = fresh.sleepTimerMinutes ?? 45
        autoSleepTimer = fresh.autoSleepTimer ?? true
        autoSleepAfterHour = fresh.autoSleepAfterHour ?? 21
        macMorningBriefing = fresh.macMorningBriefing ?? true
        mealPhotoScanSince = nil
        mealPhotoScanEnabled = fresh.mealPhotoScanEnabled ?? false
        mealPhotoAskEnabled = fresh.mealPhotoAskEnabled ?? true
        mailNotificationsEnabled = fresh.mailNotificationsEnabled ?? true
        mailDefaultReplyAll = fresh.mailDefaultReplyAll ?? true
        whatsAppCloudSyncEnabled = fresh.whatsAppCloudSyncEnabled ?? true
        applyingRemote = false
        UserDefaults.standard.removeObject(forKey: key)
        onChange?()
    }

    func applySynced(_ snap: Snapshot, cleared: Set<String>) {
        applyingRemote = true
        var changed = false
        func take<T: Equatable>(_ value: T?, _ current: inout T) {
            if let value, value != current { current = value; changed = true }
        }
        func take<T: Equatable>(_ value: T?, _ current: inout T?, _ key: String) {
            if let value { if value != current { current = value; changed = true } }
            else if cleared.contains(key), current != nil { current = nil; changed = true }
        }
        take(snap.distanceUnit, &distanceUnit)
        take(snap.poolLength, &poolLength)
        take(snap.watchAudioQuality, &watchAudioQuality)
        take(snap.recordListenLocation, &recordListenLocation)
        take(snap.automaticAdSkip, &automaticAdSkip)
        take(snap.eventAlertLeads, &eventAlertLeads)
        take(snap.mapsProvider, &mapsProvider, "mapsProvider")
        take(snap.sleepTimerMinutes, &sleepTimerMinutes)
        take(snap.autoSleepTimer, &autoSleepTimer)
        take(snap.autoSleepAfterHour, &autoSleepAfterHour)
        take(snap.macMorningBriefing, &macMorningBriefing)
        take(snap.mealPhotoScanSince, &mealPhotoScanSince, "mealPhotoScanSince")
        take(snap.mealPhotoScanEnabled, &mealPhotoScanEnabled)
        take(snap.mealPhotoAskEnabled, &mealPhotoAskEnabled)
        take(snap.mailNotificationsEnabled, &mailNotificationsEnabled)
        take(snap.mailDefaultReplyAll, &mailDefaultReplyAll)
        take(snap.whatsAppCloudSyncEnabled, &whatsAppCloudSyncEnabled)
        applyingRemote = false
        guard changed else { return }
        save()
    }

    private static func load(key: String) -> Snapshot? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    private static func localeDefault() -> DistanceUnit {
        Locale.current.measurementSystem == .metric ? .kilometers : .miles
    }
}

#if BANANA_MODULE_FOOD
extension MealPhotoScanPrefs {
    @MainActor static var current: MealPhotoScanPrefs { AppSettings.currentMealPhotoScan }
}
#endif

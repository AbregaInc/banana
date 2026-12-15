import Foundation

enum LegacyCloudMode: String, Codable, Sendable, CaseIterable {
    case readWrite
    case readOnly
    case off

    var writes: Bool { self == .readWrite }
    var reads: Bool { self != .off }
}

enum LegacyTier: String, Codable, Sendable, CaseIterable {
    case personal, health

    init(type: String) { self = LegacyInventory.isHealth(type) ? .health : .personal }
}

struct LegacyCloudModes: Codable, Equatable, Sendable {
    var personal: LegacyCloudMode = .readWrite
    var health: LegacyCloudMode = .readWrite

    subscript(tier: LegacyTier) -> LegacyCloudMode {
        get { tier == .personal ? personal : health }
        set { if tier == .personal { personal = newValue } else { health = newValue } }
    }
}

struct DrainResult: Sendable, Equatable {
    var dirty: [String: Set<String>] = [:]
    var pendingDeletes: [String: Set<String>] = [:]
    var absent: [String: Set<String>] = [:]

    var isEmpty: Bool { dirty.isEmpty && pendingDeletes.isEmpty && absent.isEmpty }

    mutating func merge(_ other: DrainResult) {
        for (type, ids) in other.dirty where !ids.isEmpty { dirty[type, default: []].formUnion(ids) }
        for (type, ids) in other.pendingDeletes where !ids.isEmpty { pendingDeletes[type, default: []].formUnion(ids) }
        for (type, ids) in other.absent where !ids.isEmpty { absent[type, default: []].formUnion(ids) }
    }

    func only(_ types: Set<String>) -> DrainResult {
        DrainResult(dirty: dirty.filter { types.contains($0.key) },
                    pendingDeletes: pendingDeletes.filter { types.contains($0.key) },
                    absent: absent.filter { types.contains($0.key) })
    }

    mutating func note(_ keyPath: WritableKeyPath<DrainResult, [String: Set<String>]>, type: String, id: String) {
        self[keyPath: keyPath][type, default: []].insert(id)
    }
}

@MainActor protocol LegacyChannel: AnyObject {
    var name: String { get }
    var tier: LegacyTier { get }
    var types: Set<String> { get }
    func setMode(_ mode: LegacyCloudMode)
    func drainToEnd() async throws -> DrainResult
    func drainKept()
}

extension LegacyChannel {
    func drainKept() {}
}

final class HeldDeletes: @unchecked Sendable {
    private let lock = NSLock()
    private let defaults: UserDefaults
    private let key: String
    private let tierOf: @Sendable (String) -> LegacyTier
    private var handedOver: Set<String> = []

    init(key: String, defaults: UserDefaults = .standard, tierOf: @escaping @Sendable (String) -> LegacyTier = { _ in .personal }) {
        self.key = key
        self.defaults = defaults
        self.tierOf = tierOf
    }

    private var drainedKey: String { key + ".drained" }

    private var drained: Set<String> { Set(defaults.stringArray(forKey: drainedKey) ?? []) }

    var all: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(defaults.stringArray(forKey: key) ?? [])
    }

    func add(_ names: some Sequence<String>) {
        lock.lock()
        defer { lock.unlock() }
        let drained = drained
        var held = Set(defaults.stringArray(forKey: key) ?? [])
        let before = held.count
        held.formUnion(names.filter { !drained.contains(tierOf($0).rawValue) })
        if held.count != before { defaults.set(held.sorted(), forKey: key) }
    }

    func remove(_ names: some Sequence<String>) {
        lock.lock()
        defer { lock.unlock() }
        var held = Set(defaults.stringArray(forKey: key) ?? [])
        let before = held.count
        held.subtract(names)
        if held.count != before { defaults.set(held.sorted(), forKey: key) }
    }

    func handOver() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        handedOver = Set(defaults.stringArray(forKey: key) ?? [])
        return handedOver
    }

    func kept(tier: LegacyTier) {
        lock.lock()
        defer { lock.unlock() }
        let going = handedOver.filter { tierOf($0) == tier }
        handedOver.subtract(going)
        let held = Set(defaults.stringArray(forKey: key) ?? []).subtracting(going)
        defaults.set(held.sorted(), forKey: key)
        defaults.set(drained.union([tier.rawValue]).sorted(), forKey: drainedKey)
    }
}

final class LegacyCloudModeStore: @unchecked Sendable {
    private let lock = NSLock()
    private let defaults: UserDefaults
    let enabled: Bool
    private var account: String?
    private var modes: LegacyCloudModes
    private var floor: LegacyCloudModes

    init(defaults: UserDefaults, account: String?, enabled: Bool) {
        self.defaults = defaults
        self.enabled = enabled
        self.account = account
        modes = Self.load(defaults, account)
        floor = defaults.data(forKey: Self.floorKey).flatMap { try? JSONDecoder().decode(LegacyCloudModes.self, from: $0) }
            ?? LegacyCloudModes()
        raiseFloorWithoutAccount()
    }

    private func raiseFloorWithoutAccount() {
        guard enabled, account == nil else { return }
        raiseFloor(.personal)
        raiseFloor(.health)
    }

    private func raiseFloor(_ tier: LegacyTier) {
        guard floor[tier] == .readWrite else { return }
        floor[tier] = .readOnly
        if let data = try? JSONEncoder().encode(floor) { defaults.set(data, forKey: Self.floorKey) }
    }

    static func key(account: String) -> String { "legacyCloud.modes.\(account)" }
    static let didChange = Notification.Name("LegacyCloudModeStore.didChange")

    private func changed() { NotificationCenter.default.post(name: Self.didChange, object: self) }
    static let floorKey = "legacyCloud.floor"

    private static func higher(_ a: LegacyCloudMode, _ b: LegacyCloudMode) -> LegacyCloudMode {
        let order: [LegacyCloudMode] = [.readWrite, .readOnly, .off]
        return order.firstIndex(of: a)! >= order.firstIndex(of: b)! ? a : b
    }

    private func effective(_ tier: LegacyTier) -> LegacyCloudMode {
        let requiredFloor = Self.higher(floor[tier], tier == .health ? .readOnly : .readWrite)
        guard enabled else { return Self.higher(.readWrite, requiredFloor) }
        return Self.higher(account == nil ? Self.higher(modes[tier], .readOnly) : modes[tier], requiredFloor)
    }

    private static func load(_ defaults: UserDefaults, _ account: String?) -> LegacyCloudModes {
        guard let account, let data = defaults.data(forKey: key(account: account)),
              let modes = try? JSONDecoder().decode(LegacyCloudModes.self, from: data) else { return LegacyCloudModes() }
        return modes
    }

    func mode(_ tier: LegacyTier) -> LegacyCloudMode {
        lock.lock()
        defer { lock.unlock() }
        return effective(tier)
    }

    var all: LegacyCloudModes {
        lock.lock()
        defer { lock.unlock() }
        return LegacyCloudModes(personal: effective(.personal), health: effective(.health))
    }

    var boundAccount: String? {
        lock.lock()
        defer { lock.unlock() }
        return account
    }

    func bind(account: String?) {
        lock.lock()
        guard account != self.account else { lock.unlock(); return }
        self.account = account
        modes = Self.load(defaults, account)
        raiseFloorWithoutAccount()
        lock.unlock()
        changed()
    }

    @discardableResult
    func set(_ mode: LegacyCloudMode, for tier: LegacyTier) -> Bool {
        lock.lock()
        guard enabled, let account else { lock.unlock(); return false }
        modes[tier] = mode
        if let data = try? JSONEncoder().encode(modes) { defaults.set(data, forKey: Self.key(account: account)) }
        if !mode.writes { raiseFloor(tier) }
        lock.unlock()
        changed()
        return true
    }
}

enum LegacyCloud {
    static let boundAccountKey = "spaceSyncAccount"

    static let modes = LegacyCloudModeStore(
        defaults: .standard, account: UserDefaults.standard.string(forKey: boundAccountKey),
        enabled: SpaceSyncFlag.isOn)

    static func mode(_ tier: LegacyTier) -> LegacyCloudMode { modes.mode(tier) }
    static func mode(forType type: String) -> LegacyCloudMode { modes.mode(LegacyTier(type: type)) }
    static func mayWrite(_ tier: LegacyTier) -> Bool { mode(tier).writes }
    static func mayRead(_ tier: LegacyTier) -> Bool { mode(tier).reads }

    private final class WeakChannel {
        weak var channel: (any LegacyChannel)?
        init(_ channel: any LegacyChannel) { self.channel = channel }
    }
    @MainActor private static var registered: [WeakChannel] = []

    @MainActor static var channels: [any LegacyChannel] { registered.compactMap(\.channel) }

    @MainActor static func register(_ channel: any LegacyChannel) {
        registered.removeAll { $0.channel == nil || $0.channel === channel }
        registered.append(WeakChannel(channel))
    }

    @MainActor static func set(_ mode: LegacyCloudMode, for tier: LegacyTier) {
        guard modes.set(mode, for: tier) else { return }
        for channel in channels where channel.tier == tier { channel.setMode(mode) }
    }

    @MainActor static var drainExpired = false

    struct ApplyScope: Sendable {
        var types: [String: Set<String>?]
        var everything = false

        init(_ types: [String: Set<String>?]) { self.types = types }

        static let all: ApplyScope = { var scope = ApplyScope([:]); scope.everything = true; return scope }()

        func contains(type: String, id: String) -> Bool {
            if everything { return true }
            guard let ids = types[type] else { return false }
            return ids?.contains(id) ?? true
        }
    }

    @MainActor private static var scopes: [ApplyScope] = []

    @MainActor static var isApplyingFromCloud: Bool { !scopes.isEmpty }

    @MainActor static func isApplyingFromCloud(type: String, id: String) -> Bool {
        scopes.contains { $0.contains(type: type, id: id) }
    }

    @MainActor static func applyingFromCloud<T>(_ body: () throws -> T) rethrows -> T {
        scopes.append(.all)
        defer { scopes.removeLast() }
        return try body()
    }

    @MainActor static func applyingFromCloud<T>(_ scope: ApplyScope, _ body: () async throws -> T) async rethrows -> T {
        scopes.append(scope)
        defer { if let index = scopes.lastIndex(where: { $0.types == scope.types && $0.everything == scope.everything }) { scopes.remove(at: index) } }
        return try await body()
    }
}

enum LegacyDrainError: Error {
    case notRunning(String)
}

struct LegacyOutbox<Change> {
    let mode: () -> LegacyCloudMode
    let add: ([Change]) -> Void
    let remove: ([Change]) -> Void

    @discardableResult
    func queue(_ changes: [Change]) -> Bool {
        guard !changes.isEmpty else { return true }
        guard mode().writes else { return false }
        add(changes)
        return true
    }

    func unqueue(_ changes: [Change]) {
        guard !changes.isEmpty else { return }
        remove(changes)
    }
}

protocol LegacyKeyValueStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: LegacyKeyValueStore {}

final class LegacyKVS: @unchecked Sendable {
    static let keptKeys: Set<String> = ["googleCalendar.accountHint.v1", "podcastPeerGroupToken.v1"]

    static let shared = LegacyKVS(store: NSUbiquitousKeyValueStore.default, local: .standard,
                                  mode: { LegacyCloud.mode($0) }, notifying: NSUbiquitousKeyValueStore.default)

    static var ubiquitous: NSUbiquitousKeyValueStore { .default }

    private let store: LegacyKeyValueStore
    private let local: UserDefaults
    private let mode: @Sendable (LegacyTier) -> LegacyCloudMode
    let notifying: AnyObject
    private var takingChanges: NSObjectProtocol?

    init(store: LegacyKeyValueStore, local: UserDefaults, mode: @escaping @Sendable (LegacyTier) -> LegacyCloudMode,
         notifying: AnyObject) {
        self.store = store
        self.local = local
        self.mode = mode
        self.notifying = notifying
        takingChanges = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: notifying, queue: nil) { [weak self] note in
            let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? []
            self?.take(keys)
        }
    }

    deinit { if let takingChanges { NotificationCenter.default.removeObserver(takingChanges) } }

    static func localKey(_ key: String) -> String { "legacyKVS.local.\(key)" }

    func mode(forKey key: String) -> LegacyCloudMode {
        guard !Self.keptKeys.contains(key) else { return .readWrite }
        return mode(LegacyInventory.tier(ofKey: key))
    }

    func take(_ keys: [String]) {
        for key in keys where mode(forKey: key) == .readOnly {
            keep(store.object(forKey: key), forKey: key)
        }
    }

    private func keep(_ value: Any?, forKey key: String) {
        local.set(Self.entry(value), forKey: Self.localKey(key))
    }

    private static func entry(_ value: Any?) -> [String: Any] { value.map { ["v": $0] } ?? ["gone": true] }

    static func keepCopyIfMissing(forKey key: String, from store: LegacyKeyValueStore, local: UserDefaults) {
        guard !keptKeys.contains(key), local.dictionary(forKey: localKey(key)) == nil else { return }
        local.set(entry(store.object(forKey: key)), forKey: localKey(key))
    }

    func set(_ value: Any?, forKey key: String) {
        guard let value else { return removeObject(forKey: key) }
        if mode(forKey: key).writes { store.set(value, forKey: key) } else { keep(value, forKey: key) }
    }

    func removeObject(forKey key: String) {
        if mode(forKey: key).writes { store.removeObject(forKey: key) } else { keep(nil, forKey: key) }
    }

    func object(forKey key: String) -> Any? {
        guard !mode(forKey: key).writes else { return store.object(forKey: key) }
        if let kept = local.dictionary(forKey: Self.localKey(key)) { return kept["gone"] != nil ? nil : kept["v"] }
        let seen = store.object(forKey: key)
        keep(seen, forKey: key)
        return seen
    }

    func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    func string(forKey key: String) -> String? { object(forKey: key) as? String }
    func array(forKey key: String) -> [Any]? { object(forKey: key) as? [Any] }
    func dictionary(forKey key: String) -> [String: Any]? { object(forKey: key) as? [String: Any] }

    @discardableResult func synchronize() -> Bool { store.synchronize() }

    @MainActor @discardableResult
    func observeExternalChanges(tier: LegacyTier, _ handler: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                               object: notifying, queue: .main) { [mode] _ in
            MainActor.assumeIsolated {
                guard mode(tier).reads else { return }
                LegacyCloud.applyingFromCloud { handler() }
            }
        }
    }

    @MainActor @discardableResult
    static func observeExternalChanges(tier: LegacyTier, _ handler: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        shared.observeExternalChanges(tier: tier, handler)
    }
}

enum LegacyInventory {
    static let controls: Set<String> = [
        "plan.routine", "plan.alarm", "plan.wake", "podcast.settings", "podcast.show", "plan.override", "plan.extra",
        "podcast.listen", "podcast.skipPlan", "podcast.adSlots", "podcast.skipCorrection",
        "podcast.narratorReading", "podcast.narratorGender", "podcast.narratorOverride",
    ]
    static let controlsHealth: Set<String> = ["health.workoutPlan", "health.workoutCompletion", "food.correction", "food.myFood"]
    static let meals: Set<String> = ["food.mealInbox", "food.mealPhoto", "food.mealPhotoFound"]
    static let wellness: Set<String> = ["food.meal", "food.supplement", "food.dose"]
    static let progress: Set<String> = ["podcast.progress"]
    static let fitness: Set<String> = ["health.workout", "health.snapshot"]
    static let fitnessNotes: Set<String> = ["notes.voiceNote"]
    static let settings: Set<String> = ["core.smartSettings"]
    static let drive: Set<String> = ["podcast.transcript", "notes.voiceNote"]
    static let withoutLegacy: Set<String> = ["plan.bookingType", "plan.whereabouts", "assistant.conversation", "messaging.state", "messaging.thread", "messaging.action", "core.desktopPeer"]

    static let keys: [String: String] = [
        "appSettings": "core.appSettings",
        "modules": "core.modules",
        "smartScheduleSettings.v1": "core.smartSettings",
        "smartWakePlan.v1": "core.wakePlan",
        "hubStatus.v1": "core.hubStatus",
        "hubRequests.v1": "core.hubRequest",
        "healthRemovalRequests.v1": "health.removalRequest",
        "workoutRevertRequests.v1": "health.workoutRevert",
        "taskDurations.v1": "plan.taskDuration",
        "reminderAnchors.v1": "plan.reminderAnchor",
        "reminderAnchors.usual.v1": "plan.reminderAnchorUsual",
        "missedRepeats.v1": "plan.missedRepeat",
        "anchorSuggestions.declined.v1": "plan.declinedSuggestion",
        "reminderToTaken.notNow.v1": "plan.notNow",
        "guestPicks.v1": "core.guestPick",
        "foodSearchPicks.v1": "food.searchPick",
        "mealEstimators.v1": "food.estimatorStatus",
        "mealPhotoScan.reports": "food.photoScanReport",
    ]
    static var kvs: Set<String> { Set(keys.values.filter { !isHealth($0) }) }
    static var kvsHealth: Set<String> { Set(keys.values.filter(isHealth)) }

    static let controlKinds: [String: String] = [
        "routine": "plan.routine", "alarm": "plan.alarm", "wake": "plan.wake",
        "podcast": "podcast.settings", "show": "podcast.show",
        "timelineOverride": "plan.override", "timelineExtra": "plan.extra",
        "listen": "podcast.listen", "listenRoute": "podcast.listen",
        "skipPlan": "podcast.skipPlan", "adSlots": "podcast.adSlots", "skipCorrection": "podcast.skipCorrection",
        "narratorReading": "podcast.narratorReading", "narratorGender": "podcast.narratorGender",
        "narratorOverride": "podcast.narratorOverride",
        "workoutPlan": "health.workoutPlan", "workoutCompletion": "health.workoutCompletion",
        "foodCorrection": "food.correction", "myFood": "food.myFood",
        "mealInbox": "food.mealInbox", "mealPhoto": "food.mealPhoto", "mealPhotoFound": "food.mealPhotoFound",
    ]

    static func isHealth(_ type: String) -> Bool {
        type.hasPrefix("health.") || type.hasPrefix("food.") || healthElsewhere.contains(type)
    }
    private static let healthElsewhere: Set<String> = ["core.wakePlan"]

    static func tier(ofKey key: String) -> LegacyTier { LegacyTier(type: keys[key] ?? "core.unknown") }

    static func tier(ofControlKind kind: String) -> LegacyTier { LegacyTier(type: controlKinds[kind] ?? "core.unknown") }
}

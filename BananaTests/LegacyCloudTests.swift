import XCTest

final class FakeKeyValueStore: LegacyKeyValueStore {
    var values: [String: Any] = [:]
    private(set) var writes: [String] = []

    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) {
        writes.append(key)
        values[key] = value
    }
    func removeObject(forKey key: String) {
        writes.append(key)
        values[key] = nil
    }
    func synchronize() -> Bool { true }
}

@MainActor
final class LegacyCloudTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: "legacy-cloud-\(UUID().uuidString)")
    }

    private final class Modes: @unchecked Sendable {
        var personal = LegacyCloudMode.readWrite
        var health = LegacyCloudMode.readWrite
        func mode(_ tier: LegacyTier) -> LegacyCloudMode { tier == .personal ? personal : health }
    }

    func testReadWriteGoesToICloudAsToday() {
        let cloud = FakeKeyValueStore()
        let kvs = LegacyKVS(store: cloud, local: defaults, mode: { _ in .readWrite }, notifying: cloud)
        kvs.set(Data([1]), forKey: "appSettings")
        XCTAssertEqual(cloud.values["appSettings"] as? Data, Data([1]))
        XCTAssertEqual(kvs.data(forKey: "appSettings"), Data([1]))
        kvs.removeObject(forKey: "appSettings")
        XCTAssertNil(cloud.values["appSettings"])
    }

    func testReadOnlyNeverWritesICloudAndKeepsTheWriteOnThisDevice() {
        let cloud = FakeKeyValueStore()
        cloud.values["guestPicks.v1"] = ["sam": ["sam@old.com": 1]]
        let modes = Modes()
        modes.personal = .readOnly
        let kvs = LegacyKVS(store: cloud, local: defaults, mode: { modes.mode($0) }, notifying: cloud)

        kvs.set(["sam": ["sam@new.com": 2]], forKey: "guestPicks.v1")
        XCTAssertTrue(cloud.writes.isEmpty, "nothing reaches iCloud")
        XCTAssertEqual(cloud.values["guestPicks.v1"] as? [String: [String: Int]], ["sam": ["sam@old.com": 1]])
        XCTAssertEqual(kvs.dictionary(forKey: "guestPicks.v1") as? [String: [String: Int]], ["sam": ["sam@new.com": 2]],
                       "the store still reads its own last write")

        kvs.removeObject(forKey: "guestPicks.v1")
        XCTAssertTrue(cloud.writes.isEmpty)
        XCTAssertNil(kvs.object(forKey: "guestPicks.v1"), "removed here, though iCloud still has it")

        cloud.values["taskDurations.v1"] = Data([7])
        XCTAssertEqual(kvs.data(forKey: "taskDurations.v1"), Data([7]), "reads go on: late arrivals")

        modes.personal = .off
        kvs.set(Data([9]), forKey: "taskDurations.v1")
        XCTAssertTrue(cloud.writes.isEmpty)
        XCTAssertEqual(kvs.data(forKey: "taskDurations.v1"), Data([9]))
    }

    func testTheTwoKeptKeysAlwaysGoToICloud() {
        let cloud = FakeKeyValueStore()
        let kvs = LegacyKVS(store: cloud, local: defaults, mode: { _ in .off }, notifying: cloud)
        kvs.set("noor@plan.example", forKey: "googleCalendar.accountHint.v1")
        kvs.set("token", forKey: "podcastPeerGroupToken.v1")
        XCTAssertEqual(Set(cloud.writes), ["googleCalendar.accountHint.v1", "podcastPeerGroupToken.v1"])
        kvs.set(Data([1]), forKey: "hubStatus.v1")
        XCTAssertEqual(cloud.writes.count, 2)
    }

    func testEachKeyFollowsItsOwnTier() {
        let cloud = FakeKeyValueStore()
        let modes = Modes()
        modes.health = .readOnly
        let kvs = LegacyKVS(store: cloud, local: defaults, mode: { modes.mode($0) }, notifying: cloud)
        kvs.set(Data([1]), forKey: "appSettings")
        kvs.set(["oats": ["usda:1": 1]], forKey: "foodSearchPicks.v1")
        kvs.set(Data([2]), forKey: "healthRemovalRequests.v1")
        XCTAssertEqual(cloud.writes, ["appSettings"], "personal data still writes; health and food don't")
        XCTAssertEqual(kvs.mode(forKey: "mealEstimators.v1"), .readOnly)
        XCTAssertEqual(kvs.mode(forKey: "some.unknown.key"), .readWrite, "an unknown key is personal data")
        modes.personal = .readOnly
        XCTAssertEqual(kvs.mode(forKey: "some.unknown.key"), .readOnly, "and gated with it")
    }

    func testAZoneWithBothTiersKeepsEachChannelsOwnPart() {
        var drained = DrainResult()
        drained.note(\.dirty, type: "plan.routine", id: "r")
        drained.note(\.pendingDeletes, type: "health.workoutPlan", id: "p")
        drained.note(\.absent, type: "food.myFood", id: "f")
        drained.note(\.absent, type: "podcast.listen", id: "l")
        let health = drained.only(LegacyInventory.controlsHealth)
        XCTAssertEqual(health, DrainResult(dirty: [:], pendingDeletes: ["health.workoutPlan": ["p"]], absent: ["food.myFood": ["f"]]))
        let personal = drained.only(LegacyInventory.controls)
        XCTAssertEqual(personal, DrainResult(dirty: ["plan.routine": ["r"]], pendingDeletes: [:], absent: ["podcast.listen": ["l"]]))
    }

    private func externalChange(_ object: AnyObject, _ keys: [String]) {
        NotificationCenter.default.post(name: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: object,
                                        userInfo: [NSUbiquitousKeyValueStoreChangedKeysKey: keys])
    }

    func testReadOnlyTakesAnotherDevicesChangeOverItsOwnCopyAndOffDoesNot() async throws {
        let cloud = FakeKeyValueStore()
        let modes = Modes()
        modes.personal = .readOnly
        let kvs = LegacyKVS(store: cloud, local: defaults, mode: { modes.mode($0) }, notifying: cloud)
        var heard = 0
        let observer = kvs.observeExternalChanges(tier: .personal) {
            XCTAssertTrue(LegacyCloud.isApplyingFromCloud(type: "plan.taskDuration", id: "any"), "an arrival")
            heard += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        kvs.set(Data([1]), forKey: "taskDurations.v1")
        cloud.values["taskDurations.v1"] = Data([2])
        externalChange(cloud, ["taskDurations.v1"])
        try await until { heard == 1 }
        XCTAssertEqual(kvs.data(forKey: "taskDurations.v1"), Data([2]), "the arrival is taken over the copy")
        XCTAssertTrue(cloud.writes.isEmpty)

        modes.personal = .off
        cloud.values["taskDurations.v1"] = Data([3])
        externalChange(cloud, ["taskDurations.v1"])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(heard, 1, "off: nobody hears it")
        XCTAssertEqual(kvs.data(forKey: "taskDurations.v1"), Data([2]), "off: only the copy")

        cloud.values["missedRepeats.v1"] = ["k": 1]
        XCTAssertEqual(kvs.dictionary(forKey: "missedRepeats.v1") as? [String: Int], ["k": 1],
                       "a key first read when off starts from the last value seen in iCloud")
        cloud.values["missedRepeats.v1"] = ["k": 2]
        XCTAssertEqual(kvs.dictionary(forKey: "missedRepeats.v1") as? [String: Int], ["k": 1])
    }

    private func until(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(2)
        while !condition() {
            guard Date() < end else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testModesAreKeptPerAccountAndOnlyWithSpaceSync() {
        let a = LegacyCloudModeStore(defaults: defaults, account: "acc-a", enabled: true)
        XCTAssertEqual(a.all, LegacyCloudModes(personal: .readWrite, health: .readOnly), "legacy personal sync can write; health never can")
        a.set(.off, for: .personal)
        XCTAssertEqual(a.mode(.personal), .off)
        XCTAssertEqual(a.mode(.health), .readOnly)
        XCTAssertEqual(LegacyCloudModeStore(defaults: defaults, account: "acc-a", enabled: true).mode(.personal), .off,
                       "kept across launches")
        a.bind(account: "acc-b")
        XCTAssertEqual(a.mode(.personal), .readOnly, "another account's own modes, over the device's floor")
        a.bind(account: "acc-a")
        XCTAssertEqual(a.mode(.personal), .off)

        let fresh = UserDefaults(suiteName: "legacy-cloud-fresh-\(UUID().uuidString)")!
        let without = LegacyCloudModeStore(defaults: fresh, account: "acc-a", enabled: false)
        XCTAssertEqual(without.mode(.personal), .readWrite, "with the data platform off (--no-space-sync) nothing changes")
        XCTAssertFalse(without.set(.off, for: .personal))
    }

    func testWithNoAccountNothingWritesICloud() {
        let fresh = UserDefaults(suiteName: "legacy-cloud-unbound-\(UUID().uuidString)")!
        let unbound = LegacyCloudModeStore(defaults: fresh, account: nil, enabled: true)
        XCTAssertEqual(unbound.all, LegacyCloudModes(personal: .readOnly, health: .readOnly), "§2: no account, no iCloud")
        XCTAssertTrue(unbound.mode(.personal).reads && unbound.mode(.health).reads, "the read-only channels still read")
        XCTAssertFalse(unbound.set(.off, for: .personal), "no account: nothing to keep a mode for")
        XCTAssertEqual(LegacyCloudModeStore(defaults: fresh, account: "acc-a", enabled: true).all,
                       LegacyCloudModes(personal: .readOnly, health: .readOnly), "and never again on this device, for any account")
        let platformOff = UserDefaults(suiteName: "legacy-cloud-off-\(UUID().uuidString)")!
        XCTAssertEqual(LegacyCloudModeStore(defaults: platformOff, account: nil, enabled: false).all,
                       LegacyCloudModes(personal: .readWrite, health: .readOnly),
                       "health never writes iCloud, even with the data platform off")
    }

    func testHealthCannotWriteICloudWithAnyAccountOrSyncFlag() {
        for enabled in [false, true] {
            for account: String? in [nil, "already-bound"] {
                let name = "health-cloud-policy-\(UUID().uuidString)"
                let isolated = UserDefaults(suiteName: name)!
                defer { isolated.removePersistentDomain(forName: name) }
                let store = LegacyCloudModeStore(defaults: isolated, account: account, enabled: enabled)
                XCTAssertEqual(store.mode(.health), .readOnly)
                _ = store.set(.readWrite, for: .health)
                XCTAssertFalse(store.mode(.health).writes)
                XCTAssertTrue(store.mode(.health).reads, "old data remains available for migration")
                store.bind(account: "another-account")
                XCTAssertFalse(store.mode(.health).writes)
                let reopened = LegacyCloudModeStore(defaults: isolated, account: "another-account", enabled: enabled)
                XCTAssertFalse(reopened.mode(.health).writes)
                if enabled {
                    _ = reopened.set(.off, for: .health)
                    XCTAssertEqual(reopened.mode(.health), .off, "a completed purge remains off")
                }
            }
        }
    }

    func testADeviceThatHasMovedNeverWritesICloudAgain() {
        let store = LegacyCloudModeStore(defaults: defaults, account: "acc-a", enabled: true)
        store.set(.readOnly, for: .health)
        XCTAssertEqual(LegacyCloudModeStore(defaults: defaults, account: "acc-b", enabled: true).mode(.health), .readOnly,
                       "not for another account")
        XCTAssertEqual(LegacyCloudModeStore(defaults: defaults, account: "acc-b", enabled: true).mode(.personal), .readWrite,
                       "the floor is per tier")
        XCTAssertEqual(LegacyCloudModeStore(defaults: defaults, account: "acc-a", enabled: false).mode(.health), .readOnly,
                       "nor with the data platform off")
        store.bind(account: nil)
        XCTAssertEqual(store.mode(.health), .readOnly)
    }

    func testTheInventoryCoversTheCatalogWithTheRightTiers() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "DataCatalog", withExtension: "json"))
        let catalog = try DataCatalog.decode(Data(contentsOf: url))
        let personal = LegacyInventory.controls.union(LegacyInventory.progress).union(LegacyInventory.fitnessNotes)
            .union(LegacyInventory.settings).union(LegacyInventory.drive).union(LegacyInventory.kvs)
        let health = LegacyInventory.controlsHealth.union(LegacyInventory.meals).union(LegacyInventory.wellness)
            .union(LegacyInventory.fitness).union(LegacyInventory.kvsHealth)
        XCTAssertEqual(personal.union(health).union(LegacyInventory.withoutLegacy), Set(catalog.types.map(\.type)),
                       "every type leaves some legacy channel, or never lived in iCloud")
        XCTAssertTrue(LegacyInventory.withoutLegacy.isDisjoint(with: personal.union(health)))
        XCTAssertEqual(health, catalog.healthTypes, "health channels carry exactly the T2 types")
        XCTAssertTrue(personal.isDisjoint(with: catalog.healthTypes))
        for entry in catalog.types {
            XCTAssertEqual(LegacyInventory.isHealth(entry.type), entry.isHealth, entry.type)
        }
        let kinds = Set(ControlKind.allCases.map(\.rawValue))
        XCTAssertEqual(Set(LegacyInventory.controlKinds.keys), kinds, "every control kind has its type")
        let carried = LegacyInventory.controls.union(LegacyInventory.controlsHealth).union(LegacyInventory.meals)
        for kind in ControlKind.allCases {
            let type = try XCTUnwrap(LegacyInventory.controlKinds[kind.rawValue])
            XCTAssertTrue(carried.contains(type), "\(kind) → \(type)")
        }
        XCTAssertTrue(LegacyKVS.keptKeys.isDisjoint(with: LegacyInventory.keys.keys))
    }

    func testTheAccountSaysWhoHasSeededAndWhetherThereIsAnIPhone() throws {
        func decode(_ json: String) throws -> BananaService.Account {
            try JSONDecoder().decode(BananaService.Account.self, from: Data(json.utf8))
        }
        let base = #""id":"acc","google":[],"devices":2"#
        let seeded = try decode("{\(base),\"seeded\":[\"plan.extra\"],\"icloud\":\"keep\"}")
        XCTAssertEqual(seeded.seeded, ["plan.extra"])
        XCTAssertEqual(seeded.hasIPhone, true)
        XCTAssertEqual(MoveOver.Account(seeded).presence, .seeded(["plan.extra"]))
        XCTAssertFalse(MoveOver.Account(seeded).allFlipped)

        let noPhone = try decode("{\(base),\"seeded\":null,\"icloud\":\"purge\"}")
        XCTAssertEqual(noPhone.hasIPhone, false)
        XCTAssertEqual(MoveOver.Account(noPhone).presence, .none)
        XCTAssertTrue(MoveOver.Account(noPhone).allFlipped, "purge needs every device flipped")

        let older = try decode("{\(base)}")
        XCTAssertNil(older.hasIPhone)
        XCTAssertEqual(MoveOver.Account(older).presence, .unknown)

        let roundTrip = try JSONDecoder().decode(BananaService.Account.self, from: JSONEncoder().encode(noPhone))
        XCTAssertEqual(roundTrip, noPhone)
    }
}

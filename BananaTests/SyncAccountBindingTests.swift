import XCTest

final class SyncAccountBindingTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "sync-binding-tests"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func stable() -> SyncAccountBinding {
        SyncAccountBinding(defaults: defaults, sharesSettingsWithStable: false, hasSyncedHere: { _ in false })
    }

    private func testFlight(synced: Set<String> = []) -> SyncAccountBinding {
        SyncAccountBinding(defaults: defaults, sharesSettingsWithStable: true, hasSyncedHere: { synced.contains($0) })
    }

    func testAFreshDeviceAsksNothing() {
        XCTAssertNil(stable().change(signingInAs: "a"))
        XCTAssertNil(testFlight().change(signingInAs: "a"))
    }

    func testAnotherAccountInTheSameAppAsksToClear() {
        stable().bind("a")
        XCTAssertNil(stable().change(signingInAs: "a"))
        XCTAssertEqual(stable().change(signingInAs: "b"), SyncAccountChange(from: "a", to: "b", origin: .thisApp))
        testFlight().bind("c")
        XCTAssertEqual(testFlight().change(signingInAs: "d"), SyncAccountChange(from: "c", to: "d", origin: .thisApp))
    }

    func testMovingFromTheAppStoreAppAsksWhoseDataItIs() {
        stable().bind("stable")
        XCTAssertNil(testFlight().account)
        XCTAssertEqual(testFlight().change(signingInAs: "beta"),
                       SyncAccountChange(from: "stable", to: "beta", origin: .stableApp))
    }

    func testKeepingTheDataLetsBothAppsSwitchBackAndForthInSilence() {
        stable().bind("stable")
        testFlight().bind("beta")
        XCTAssertNil(stable().change(signingInAs: "stable"))
        XCTAssertNil(testFlight().change(signingInAs: "beta"))
        XCTAssertEqual(stable().account, "stable")
        XCTAssertEqual(testFlight().account, "beta")
    }

    func testClearingMakesTheAppStoreAppAskItsOldAccount() {
        stable().bind("stable")
        testFlight().forget("stable")
        testFlight().bindAfterClearing("beta")
        XCTAssertNil(testFlight().change(signingInAs: "beta"))
        XCTAssertEqual(stable().change(signingInAs: "stable"),
                       SyncAccountChange(from: "beta", to: "stable", origin: .thisApp))
    }

    func testATestFlightDeviceBoundBeforeThisRuleKeepsItsAccount() {
        defaults.set("beta", forKey: SyncAccountBinding.key)
        XCTAssertEqual(testFlight(synced: ["beta"]).account, "beta")
        XCTAssertNil(testFlight(synced: ["beta"]).change(signingInAs: "beta"))
        XCTAssertEqual(testFlight(synced: ["beta"]).change(signingInAs: "other")?.origin, .thisApp)
    }

    func testForgettingAnAccountLeavesTheOtherAppsAccount() {
        stable().bind("stable")
        testFlight().bind("beta")
        testFlight().forget("beta")
        XCTAssertNil(testFlight().account)
        XCTAssertEqual(stable().account, "stable")
        testFlight().bind("beta")
        stable().forget("stable")
        XCTAssertNil(stable().account)
        XCTAssertEqual(testFlight().account, "beta")
    }
}

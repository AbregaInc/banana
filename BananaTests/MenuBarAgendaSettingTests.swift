import XCTest

final class MenuBarAgendaSettingTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        super.setUp()
        suite = "MenuBarAgendaSettingTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testTheNewKeyHasNoDot() {
        XCTAssertFalse(MenuBarAgendaSetting.key.contains("."),
                       "a dotted key is read as a key path, and re-renders its screen without end")
        XCTAssertTrue(MenuBarAgendaSetting.legacyKey.contains("."))
    }

    func testAnOldOffIsCarriedOver() {
        defaults.set(false, forKey: MenuBarAgendaSetting.legacyKey)
        MenuBarAgendaSetting.migrateLegacyKey(in: defaults)
        XCTAssertEqual(defaults.object(forKey: MenuBarAgendaSetting.key) as? Bool, false,
                       "someone who turned the menu bar item off must not find it back on")
    }

    func testAnOldOnIsCarriedOver() {
        defaults.set(true, forKey: MenuBarAgendaSetting.legacyKey)
        MenuBarAgendaSetting.migrateLegacyKey(in: defaults)
        XCTAssertEqual(defaults.object(forKey: MenuBarAgendaSetting.key) as? Bool, true)
    }

    func testNothingStoredWritesNothing() {
        MenuBarAgendaSetting.migrateLegacyKey(in: defaults)
        XCTAssertNil(defaults.object(forKey: MenuBarAgendaSetting.key))
        XCTAssertNil(defaults.object(forKey: MenuBarAgendaSetting.legacyKey))
    }

    func testAnAlreadyMigratedValueIsLeftAlone() {
        defaults.set(true, forKey: MenuBarAgendaSetting.key)
        defaults.set(false, forKey: MenuBarAgendaSetting.legacyKey)
        MenuBarAgendaSetting.migrateLegacyKey(in: defaults)
        XCTAssertEqual(defaults.object(forKey: MenuBarAgendaSetting.key) as? Bool, true,
                       "the new key is the person's current choice; the old one is stale")
    }

    func testACarriedValueIsCarriedOnlyOnce() {
        defaults.set(false, forKey: MenuBarAgendaSetting.legacyKey)
        MenuBarAgendaSetting.migrateLegacyKey(in: defaults)
        defaults.set(true, forKey: MenuBarAgendaSetting.key)
        MenuBarAgendaSetting.migrateLegacyKey(in: defaults)
        XCTAssertEqual(defaults.object(forKey: MenuBarAgendaSetting.key) as? Bool, true)
    }

    func testTheOldKeyIsLeftForAnOlderBuild() {
        defaults.set(false, forKey: MenuBarAgendaSetting.legacyKey)
        MenuBarAgendaSetting.migrateLegacyKey(in: defaults)
        XCTAssertEqual(defaults.object(forKey: MenuBarAgendaSetting.legacyKey) as? Bool, false)
    }

    func testSomethingThatIsNotASwitchIsNotCarried() {
        defaults.set("off", forKey: MenuBarAgendaSetting.legacyKey)
        MenuBarAgendaSetting.migrateLegacyKey(in: defaults)
        XCTAssertNil(defaults.object(forKey: MenuBarAgendaSetting.key))
    }
}

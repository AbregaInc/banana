import XCTest

final class AccountJoinTests: XCTestCase {
    private let kinds = ["wake", "workout", "custom:Commute", "custom:Focus", "windDown", "sleep"]

    private func device(_ kinds: [String], untouched: Bool = true, answered: Bool = false) -> [RedundantDefaults.Candidate] {
        kinds.map { .init(id: UUID(), kind: $0, untouched: untouched, order: nil, answeredSignedOut: answered) }
    }

    private func account(deleted: Set<String> = [], edited: Set<String> = []) -> [RedundantDefaults.AccountCue] {
        kinds.map { .init(id: UUID(), kind: $0, untouched: !edited.contains($0), isDeleted: deleted.contains($0)) }
    }

    private func join(_ device: [RedundantDefaults.Candidate], _ account: [RedundantDefaults.AccountCue],
                      deletedHere: Set<UUID> = []) -> RedundantDefaults.JoinPlan {
        RedundantDefaults.join(device: device, account: account, defaultKinds: Set(kinds), deletedHere: deletedHere)
    }

    func testAnInstallsDefaultCuesYieldToTheAccountsIncludingDeletedOnes() {
        let here = device(kinds)
        let plan = join(here, account(deleted: ["custom:Focus"]))
        XCTAssertEqual(plan.dropHere, Set(here.map(\.id)))
        XCTAssertTrue(plan.deleteFromAccount.isEmpty)
    }

    func testAnAccountWithoutCuesKeepsTheDefaults() {
        XCTAssertEqual(join(device(kinds), []), .init())
        XCTAssertEqual(join(device(["wake"]), [], deletedHere: Set((0..<5).map { _ in UUID() })), .init())
    }

    func testAnEditedCueStaysUnlessItWasOnlyAnsweredBeforeSigningIn() {
        XCTAssertTrue(join(device(kinds, untouched: false), account()).dropHere.isEmpty)
        let answered = device(kinds, untouched: false, answered: true)
        XCTAssertEqual(join(answered, account()).dropHere, Set(answered.map(\.id)))
    }

    func testTheAccountsOwnCueIsNeverDroppedHere() {
        let held = account()
        let here = held.map { RedundantDefaults.Candidate(id: $0.id, kind: $0.kind, untouched: true, order: nil) }
        XCTAssertEqual(join(here, held), .init())
    }

    func testDefaultsDeletedBeforeTheAccountArrivedAreDeletedFromItToo() {
        let held = account()
        let gone: Set<String> = ["custom:Focus", "custom:Commute"]
        let plan = join(device(kinds.filter { !gone.contains($0) }), held, deletedHere: [UUID(), UUID()])
        XCTAssertEqual(plan.deleteFromAccount, Set(held.filter { gone.contains($0.kind) }.map(\.id)))
    }

    func testAMissingDefaultWithoutADeleteHereStaysInTheAccount() {
        XCTAssertTrue(join(device(["wake"]), account(), deletedHere: [UUID()]).deleteFromAccount.isEmpty)
    }

    func testAnEditedAccountCueIsNeverDeletedForADefault() {
        let plan = join(device(kinds.filter { $0 != "custom:Focus" }), account(edited: ["custom:Focus"]), deletedHere: [UUID()])
        XCTAssertTrue(plan.deleteFromAccount.isEmpty)
    }

    func testDeletingEveryCueSticksAndOnlyAMissingFileStartsWithDefaults() {
        XCTAssertFalse(RedundantDefaults.startsWithDefaults(loaded: true, version: 2, current: 2))
        XCTAssertTrue(RedundantDefaults.startsWithDefaults(loaded: false, version: 2, current: 2))
        XCTAssertTrue(RedundantDefaults.startsWithDefaults(loaded: false, version: 0, current: 2))
    }

    func testAFirstJoinKeepsTheAccountsSettingsAndOnlyWhatWasChangedHere() throws {
        var account = SmartScheduleSettings()
        account.writeBackEnabled = false
        account.writeBackExcludedCalendarIDs = ["a", "b"]
        account.weekStartWeekday = 1
        account.homeLabel = "Home"
        account.calendarColorChoices = ["a": "red", "b": "blue"]
        var device = SmartScheduleSettings()
        device.transitMode = .walk
        device.writeBackExcludedCalendarIDs = ["c"]
        device.calendarColorChoices = ["b": "green"]
        let merged = try XCTUnwrap(device.joining(account))
        XCTAssertEqual(merged.writeBackEnabled, false)
        XCTAssertEqual(merged.writeBackExcludedCalendarIDs, ["a", "b", "c"])
        XCTAssertEqual(merged.weekStartWeekday, 1)
        XCTAssertEqual(merged.homeLabel, "Home")
        XCTAssertEqual(merged.transitMode, .walk)
        XCTAssertEqual(merged.calendarColorChoices, ["a": "red", "b": "green"])
    }

    func testListItemsWithTheSameIDAreReplacedNotDoubled() {
        let place = { (id: String, name: String) in JSONValue.object(["id": .string(id), "name": .string(name)]) }
        let merged = FirstJoinMerge.settings(account: ["places": .array([place("1", "Old"), place("2", "Gym")])],
                                             device: ["places": .array([place("1", "New")])],
                                             untouched: ["places": .array([])])
        XCTAssertEqual(merged["places"], .array([place("2", "Gym"), place("1", "New")]))
    }
}

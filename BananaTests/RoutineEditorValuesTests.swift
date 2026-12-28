import XCTest

final class RoutineEditorValuesTests: XCTestCase {
    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }()

    private var day: Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: 11, hour: 15, minute: 42))!
    }

    func testClockTimeSurvivesTheTripThroughADate() {
        for (hour, minute) in [(0, 0), (6, 45), (12, 0), (23, 59)] {
            let date = RoutineEditorValues.date(hour: hour, minute: minute, on: day, calendar: calendar)
            let clock = RoutineEditorValues.clock(of: date, calendar: calendar)
            XCTAssertEqual(clock.hour, hour)
            XCTAssertEqual(clock.minute, minute)
        }
    }

    func testDateKeepsTheDayAndDropsSeconds() {
        let date = RoutineEditorValues.date(hour: 7, minute: 30, on: day, calendar: calendar)
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        XCTAssertEqual(parts.year, 2026)
        XCTAssertEqual(parts.month, 10)
        XCTAssertEqual(parts.day, 11)
        XCTAssertEqual(parts.hour, 7)
        XCTAssertEqual(parts.minute, 30)
        XCTAssertEqual(parts.second, 0)
    }

    func testStoredDaysBecomeTheRowsSelection() {
        XCTAssertEqual(RoutineEditorValues.days([2, 4, 6]), [.monday, .wednesday, .friday])
        XCTAssertEqual(RoutineEditorValues.days([1, 7]), [.sunday, .saturday])
    }

    func testNoDaysStaysNoDays() {
        XCTAssertEqual(RoutineEditorValues.days([]), [])
        XCTAssertEqual(RoutineEditorValues.weekdays([]), [])
    }

    func testDaysOutOfRangeAndRepeatsAreDropped() {
        XCTAssertEqual(RoutineEditorValues.days([0, 2, 2, 8]), [.monday])
    }

    func testSelectionIsStoredSundayFirstWhateverTheTapOrder() {
        XCTAssertEqual(RoutineEditorValues.weekdays([.friday, .sunday, .tuesday]), [1, 3, 6])
    }

    func testDaysSurviveTheTrip() {
        let stored = [2, 3, 4, 5, 6]
        XCTAssertEqual(RoutineEditorValues.weekdays(RoutineEditorValues.days(stored)), stored)
    }
}

final class RedundantDefaultsTests: XCTestCase {
    private func candidate(_ kind: String, untouched: Bool, order: Int64? = nil) -> RedundantDefaults.Candidate {
        RedundantDefaults.Candidate(id: UUID(), kind: kind, untouched: untouched, order: order)
    }

    func testAnEditedCueKeepsItsPlaceAndEveryUntouchedCopyGoes() {
        let edited = candidate("wake", untouched: false, order: 900)
        let first = candidate("wake", untouched: true, order: 10), second = candidate("wake", untouched: true, order: 20)
        XCTAssertEqual(RedundantDefaults.ids(among: [first, edited, second]), [first.id, second.id])
    }

    func testAmongUntouchedCopiesTheAccountsFirstStays() {
        let original = candidate("sleep", untouched: true, order: 6)
        let later = candidate("sleep", untouched: true, order: 13974), unsynced = candidate("sleep", untouched: true)
        XCTAssertEqual(RedundantDefaults.ids(among: [later, unsynced, original]), [later.id, unsynced.id])
    }

    func testALoneDefaultAndOtherKindsStay() {
        let all = [candidate("wake", untouched: true), candidate("sleep", untouched: true),
                   candidate("custom:Commute", untouched: true), candidate("custom:School run", untouched: false)]
        XCTAssertTrue(RedundantDefaults.ids(among: all).isEmpty)
    }

    func testTwoEditedCuesOfOneKindBothStay() {
        XCTAssertTrue(RedundantDefaults.ids(among: [candidate("wake", untouched: false, order: 1),
                                                    candidate("wake", untouched: false, order: 2)]).isEmpty)
    }

    func testACueAnsweredBeforeSignInYieldsToTheAccountsOwn() {
        let account = candidate("wake", untouched: true, order: 1)
        var answered = candidate("wake", untouched: false)
        XCTAssertEqual(RedundantDefaults.ids(among: [account, answered]), [account.id], "an edit made after signing in still wins over a default")
        answered.answeredSignedOut = true
        XCTAssertEqual(RedundantDefaults.ids(among: [account, answered]), [answered.id])
        XCTAssertTrue(RedundantDefaults.ids(among: [answered]).isEmpty, "a new person keeps the answer")
    }

    func testUnsyncedCopiesSettleOnOneByIdentifier() {
        let a = candidate("wake", untouched: true), b = candidate("wake", untouched: true)
        let kept = [a, b].min { $0.id.uuidString < $1.id.uuidString }!
        XCTAssertEqual(RedundantDefaults.ids(among: [a, b]), Set([a.id, b.id]).subtracting([kept.id]))
    }
}

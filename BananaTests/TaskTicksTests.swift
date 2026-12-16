import XCTest

final class TaskTicksTests: XCTestCase {
    private struct Item: Equatable {
        var id: String
        var reminder: String?
        var completed = false
        var completedAt: Date?
    }

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func applied(_ items: [Item], _ ticks: [String: TaskTicks.Tick]) -> [Item] {
        TaskTicks.applied(to: items, ticks: ticks, reminderID: \.reminder, id: \.id, completed: \.completed) { item, done, at in
            var item = item
            item.completed = done
            item.completedAt = at
            return item
        }
    }

    func testAWindowReadBeforeTheTickShowsItTicked() {
        let window = [Item(id: "task:plumber", reminder: "plumber"), Item(id: "event:standup")]
        let shown = applied(window, ["plumber": .init(completed: true, at: now)])
        XCTAssertEqual(shown[0], Item(id: "task:plumber", reminder: "plumber", completed: true, completedAt: now))
        XCTAssertEqual(shown[1], window[1], "nothing else changes")
    }

    func testOnlyTheTickedDayOfARepeatingReminder() {
        let days = [Item(id: "task:creatine:100", reminder: "creatine"), Item(id: "task:creatine:200", reminder: "creatine")]
        let shown = applied(days, ["creatine": .init(completed: true, onlyOccurrence: "task:creatine:100", at: now)])
        XCTAssertEqual(shown.map(\.completed), [true, false])
    }

    func testUntickingShowsToo() {
        let read = [Item(id: "task:plumber", reminder: "plumber", completed: true, completedAt: now)]
        let shown = applied(read, ["plumber": .init(completed: false)])
        XCTAssertEqual(shown, [Item(id: "task:plumber", reminder: "plumber")])
    }

    func testNoTicksIsTheReadItself() {
        let read = [Item(id: "task:plumber", reminder: "plumber")]
        XCTAssertEqual(applied(read, [:]), read)
    }

    func testConfirmingReadKeepsItsBufferAndAnOlderReadRemainsUnmodified() {
        let read = [Item(id: "task:one", reminder: "one", completed: true, completedAt: now),
                    Item(id: "task:two", reminder: "two")]
        let confirmed = applied(read, ["one": .init(completed: true, at: now)])
        read.withUnsafeBufferPointer { original in
            confirmed.withUnsafeBufferPointer { shown in
                XCTAssertEqual(original.baseAddress, shown.baseAddress)
            }
        }
        let changed = applied(read, ["two": .init(completed: true, at: now)])
        XCTAssertEqual(changed[0], read[0])
        XCTAssertTrue(changed[1].completed)
        XCTAssertEqual(changed[1].completedAt, now)
        XCTAssertFalse(read[1].completed)
    }

    func testSeparateAndAdjacentChangesPreserveOrderAndUnaffectedValues() {
        let read = (0..<7).map { Item(id: String($0), reminder: $0.isMultiple(of: 3) ? "one" : "two") }
        let ticks: [String: TaskTicks.Tick] = [
            "one": .init(completed: true, at: now),
            "two": .init(completed: true, onlyOccurrence: "4", at: now)
        ]
        let result = applied(read, ticks)
        XCTAssertEqual(result.map(\.id), read.map(\.id))
        XCTAssertEqual(result.map(\.completed), [true, false, false, true, true, false, true])
        XCTAssertEqual(result[2], read[2])
        XCTAssertTrue(read.allSatisfy { !$0.completed })
    }

    func testWhatAReadStillDisagreesAboutIsWhatToGoBackTo() {
        let read = [Item(id: "task:plumber", reminder: "plumber"),
                    Item(id: "task:passport", reminder: "passport", completed: true, completedAt: now)]
        let ticks: [String: TaskTicks.Tick] = ["plumber": .init(completed: true, at: now), "passport": .init(completed: true, at: now)]
        let back = TaskTicks.disagreements(in: read, ticks: ticks, reminderID: \.reminder, id: \.id, completed: \.completed)
        XCTAssertEqual(back, ["task:plumber": read[0]], "the one the read agrees about needs nothing")
    }

    func testATickWhoseWriteIsStillWaitingIsNotRetiredByARead() {
        let ticks: [String: TaskTicks.Tick] = ["plumber": .init(completed: true, at: now), "passport": .init(completed: true, at: now)]
        let result = TaskTicks.retiring(ticks, waiting: ["plumber"])
        XCTAssertEqual(Array(result.keep.keys), ["plumber"])
        XCTAssertEqual(Array(result.retire.keys), ["passport"])
        XCTAssertEqual(TaskTicks.retiring(ticks, waiting: []).keep, [:])
    }

    func testTheToastNamesTheReminderAndWhatHappened() {
        XCTAssertEqual(TaskTicks.message(title: "Call the plumber", completed: true), "Completed \u{201C}Call the plumber\u{201D}")
        XCTAssertEqual(TaskTicks.message(title: "Call the plumber", completed: false), "\u{201C}Call the plumber\u{201D} is not done")
        let long = TaskTicks.message(title: "Ask the building manager about the boiler inspection and the roof", completed: true)
        XCTAssertTrue(long.hasSuffix("\u{2026}\u{201D}"), long)
        XCTAssertLessThan(long.count, 60)
    }

    func testFailureMessageNamesTheReminderAndReason() {
        XCTAssertEqual(
            TaskTicks.failureMessage(title: "Call the plumber", reason: "This reminder list is read-only."),
            "Couldn\u{2019}t update \u{201C}Call the plumber\u{201D}: This reminder list is read-only."
        )
        let long = TaskTicks.failureMessage(
            title: "Ask the building manager about the boiler inspection and the roof",
            reason: "Permission denied."
        )
        XCTAssertTrue(long.contains("\u{2026}\u{201D}: Permission denied."), long)
        XCTAssertLessThan(long.count, 80)
    }

    func testCompletingFromShortcutsSaysDoneOnlyWhenRemindersTookIt() {
        XCTAssertEqual(
            TaskTicks.completedDialog(title: "Call the plumber", failure: nil),
            "Done \u{2014} \u{201C}Call the plumber\u{201D}."
        )
        XCTAssertEqual(
            TaskTicks.completedDialog(title: "Call the plumber", failure: "This reminder list is read-only."),
            "Couldn\u{2019}t update \u{201C}Call the plumber\u{201D}: This reminder list is read-only."
        )
    }

    func testARefusedMoveSaysRemindersKeptTheOldDate() {
        XCTAssertEqual(
            TaskTicks.failureMessage(title: "Water the plants", reason: TaskTicks.notSaved),
            "Couldn\u{2019}t update \u{201C}Water the plants\u{201D}: Apple Reminders didn\u{2019}t take the change."
        )
    }

    func testANarrowBlockOpensAsAWhole() {
        XCTAssertFalse(TaskTicks.blockHasTickTarget(width: 50))
        XCTAssertTrue(TaskTicks.blockHasTickTarget(width: 360))
        XCTAssertTrue(TaskTicks.blockHasTickTarget(width: 140))
        XCTAssertTrue(TaskTicks.blockHasTickTarget(width: 179))
    }
}

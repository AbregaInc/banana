import XCTest

final class WorkoutEntryTests: XCTestCase {

    private func healthWorkout(_ start: Date, activity: String = "Running",
                               id: UUID = UUID()) -> HealthWorkout {
        HealthWorkout(id: id, activity: activity, start: start,
                     end: start.addingTimeInterval(1_800), duration: 1_800, source: "Apple Watch")
    }

    private func summary(_ start: Date, activity: String = "Running") -> FitnessSessionSummary {
        let session = FitnessSession(id: UUID(), start: start, end: start.addingTimeInterval(1_800),
                                     activity: activity, avgHeartRate: nil, totalEnergy: nil,
                                     totalDistance: nil, samples: [])
        return FitnessSessionSummary(session: session)
    }

    private func date(_ offsetMinutes: Int, from base: Date = Date(timeIntervalSinceReferenceDate: 0)) -> Date {
        base.addingTimeInterval(TimeInterval(offsetMinutes * 60))
    }

    func testMergeDropsHiddenHealthOnlyWorkout() {
        let shown = healthWorkout(date(0))
        let hidden = healthWorkout(date(200))

        let entries = WorkoutEntry.merge(summaries: [], health: [shown, hidden],
                                         hiddenHealthIDs: [hidden.id])

        XCTAssertEqual(entries.map(\.id), [WorkoutEntry(health: shown, summary: nil).id])
    }

    func testMergeDropsHiddenHealthWorkoutEvenWhenPairedWithASummary() {
        let start = date(0)
        let pairedHealth = healthWorkout(start)
        let s = summary(start)

        let entries = WorkoutEntry.merge(summaries: [s], health: [pairedHealth],
                                         hiddenHealthIDs: [pairedHealth.id])

        XCTAssertEqual(entries.count, 1)
        XCTAssertNil(entries[0].health)
        XCTAssertEqual(entries[0].summary?.id, s.id)
    }

    func testMergeWithEmptyHiddenSetBehavesLikeNoFilter() {
        let a = healthWorkout(date(0))
        let b = healthWorkout(date(200))

        let entries = WorkoutEntry.merge(summaries: [], health: [a, b], hiddenHealthIDs: [])

        XCTAssertEqual(Set(entries.map(\.id)),
                       Set([WorkoutEntry(health: a, summary: nil).id, WorkoutEntry(health: b, summary: nil).id]))
    }

    func testMergeDefaultParameterHidesNothing() {
        let a = healthWorkout(date(0))
        let entries = WorkoutEntry.merge(summaries: [], health: [a])
        XCTAssertEqual(entries.count, 1)
    }

    func testAWorkoutDeletedAMomentAgoIsHidden() {
        let run = WorkoutEntry(health: nil, summary: summary(date(0)))
        let swim = WorkoutEntry(health: nil, summary: summary(date(600), activity: "Swimming"))
        XCTAssertEqual(WorkoutEntry.visible([run, swim], hiding: [run.removalID]), [swim])
        XCTAssertEqual(WorkoutEntry.visible([run, swim], hiding: []), [run, swim], "Undo: it's back")
    }

    func testItStaysHiddenWhenItsHealthHalfArrives() {
        let recorded = summary(date(0))
        let alone = WorkoutEntry(health: nil, summary: recorded)
        let paired = WorkoutEntry(health: healthWorkout(date(0)), summary: recorded)
        XCTAssertNotEqual(alone.id, paired.id)
        XCTAssertEqual(alone.removalID, paired.removalID)
        XCTAssertEqual(WorkoutEntry.visible([paired], hiding: [alone.removalID]), [])
    }

    func testDeletingAHealthOnlyWorkoutRemovesItFromHealthLikeARecordedOne() {
        let health = healthWorkout(date(0))
        let recorded = summary(date(0))
        XCTAssertEqual(WorkoutEntry(health: health, summary: nil).removal, .healthOnly(health.id))
        XCTAssertEqual(WorkoutEntry(health: health, summary: recorded).removal, .recorded(recorded.id, start: health.start))
        XCTAssertEqual(WorkoutEntry(health: nil, summary: recorded).removal, .recorded(recorded.id, start: recorded.start))
        XCTAssertNil(WorkoutEntry(health: nil, summary: nil).removal)
    }

    func testAHealthDeleteThatFailedIsReportedAndNotCounted() {
        XCTAssertEqual(HealthWorkoutRemoval.failed("Not authorized").failure, "Not authorized")
        XCTAssertNil(HealthWorkoutRemoval.deletedFromHealth.failure)
        XCTAssertNil(HealthWorkoutRemoval.hiddenInBanana.failure)
        XCTAssertEqual(HealthWorkoutRemoval.cleanupResult([.deletedFromHealth, .deletedFromHealth]),
                       "Removed 2 extra copies from Apple Health.")
        XCTAssertEqual(HealthWorkoutRemoval.cleanupResult([.deletedFromHealth, .failed("Not authorized"), .notFound]),
                       "Removed 1 extra copy from Apple Health. Couldn\u{2019}t remove 1.")
    }

    func testCleanupDistinguishesFailedAndSkippedHealthRemovals() {
        let partial = WorkoutCleanupResult.duplicates([.deletedFromHealth, .failed("Unavailable"), .notFound], requested: 4)
        XCTAssertFalse(partial.complete)
        XCTAssertEqual(partial.message, "Removed 1 extra copy from Apple Health. Couldn’t remove 1. Skipped 2.")
        XCTAssertFalse(WorkoutCleanupResult.duplicates([.hiddenInBanana], requested: 1).complete)
        XCTAssertTrue(WorkoutCleanupResult.duplicates([.deletedFromHealth], requested: 1).complete)
    }

    func testCleanupReportsHealthUpdatesSeparatelyFromLocalSwimCorrections() {
        let partial = WorkoutCleanupResult.swims(requested: 3, corrected: 2, updatedInHealth: 1)
        XCTAssertFalse(partial.complete)
        XCTAssertEqual(partial.message, "Corrected 2 of 3 in Banana. Updated 1 of 3 in Apple Health.")
        XCTAssertFalse(WorkoutCleanupResult.swims(requested: 1, corrected: 1, updatedInHealth: 0).complete)
        let complete = WorkoutCleanupResult.swims(requested: 1, corrected: 1, updatedInHealth: 1)
        XCTAssertTrue(complete.complete)
        XCTAssertEqual(complete.message, "Corrected 1 swim to 25 yd.")
    }

    func testWorkoutTrimHandlesRespectRecordingAndMinimumInterval() {
        XCTAssertEqual(WorkoutTrimHandle.start.offset(-5, opposite: 120, duration: 120), 0)
        XCTAssertEqual(WorkoutTrimHandle.start.offset(95, opposite: 120, duration: 120), 90)
        XCTAssertEqual(WorkoutTrimHandle.end.offset(80, opposite: 60, duration: 120), 90)
        XCTAssertEqual(WorkoutTrimHandle.end.offset(125, opposite: 60, duration: 120), 120)
        XCTAssertEqual(WorkoutTrimHandle.start.offset(5, opposite: 12, duration: 12), 0)
        XCTAssertEqual(WorkoutTrimHandle.end.offset(5, opposite: 0, duration: 12), 12)
        XCTAssertEqual(WorkoutTrimHandle.start.offset(25, opposite: 120, duration: 120), 25)
    }

    func testPendingRemovalMatchesWithinWindow() {
        let start = date(0)
        let tombstone = PendingRemoval(start: start, now: start)
        let nearby = start.addingTimeInterval(PendingRemoval.matchWindow - 1)
        XCTAssertTrue(tombstone.matches(nearby, start, now: start))
    }

    func testPendingRemovalDoesNotMatchOutsideWindow() {
        let start = date(0)
        let tombstone = PendingRemoval(start: start, now: start)
        let farAway = start.addingTimeInterval(PendingRemoval.matchWindow + 1)
        XCTAssertFalse(tombstone.matches(farAway, start, now: start))
    }

    func testPendingRemovalMatchesSymmetrically() {
        let start = date(10)
        let tombstone = PendingRemoval(start: start, now: start)
        let earlier = start.addingTimeInterval(-(PendingRemoval.matchWindow - 1))
        XCTAssertTrue(tombstone.matches(earlier, earlier, now: start))
    }

    func testPendingRemovalDoesNotMatchWorkoutThatStartedAfterTombstone() {
        let deletedAt = date(0)
        let tombstone = PendingRemoval(start: deletedAt, now: deletedAt)
        let newWorkoutStart = deletedAt.addingTimeInterval(PendingRemoval.matchWindow / 2)
        let newWorkoutEnd = deletedAt.addingTimeInterval(45 * 60)
        XCTAssertFalse(tombstone.matches(newWorkoutStart, newWorkoutEnd, now: deletedAt))
    }

    func testPendingRemovalExpiresAfterTTL() {
        let recorded = date(0)
        let tombstone = PendingRemoval(start: recorded, now: recorded)
        let sameStart = recorded
        let justBeforeExpiry = recorded.addingTimeInterval(PendingRemoval.ttl - 1)
        let justAfterExpiry = recorded.addingTimeInterval(PendingRemoval.ttl + 1)

        XCTAssertTrue(tombstone.matches(sameStart, sameStart, now: justBeforeExpiry))
        XCTAssertFalse(tombstone.matches(sameStart, sameStart, now: justAfterExpiry))
    }

    func testRouteIDFromBeforeTheHealthImportStillMatches() {
        let ours = summary(date(0))
        let before = WorkoutEntry(health: nil, summary: ours)
        let after = WorkoutEntry(health: healthWorkout(date(0)), summary: ours)
        XCTAssertNotEqual(before.id, after.id)
        XCTAssertTrue(after.matches(routeID: before.id))
        XCTAssertFalse(WorkoutEntry(health: healthWorkout(date(60)), summary: nil).matches(routeID: before.id))
    }

    func testAWorkoutBananaRecordedOpensInTheLayoutsOwnDetail() {
        let entry = WorkoutEntry(health: nil, summary: summary(date(0)))
        XCTAssertEqual(entry.detail(wide: true), .wide)
        XCTAssertEqual(entry.detail(wide: false), .compact)
    }

    func testOneThatIsOnlyInHealthOpensToo() {
        let entry = WorkoutEntry(health: healthWorkout(date(0)), summary: nil)
        XCTAssertEqual(entry.detail(wide: true), .healthOnly)
        XCTAssertEqual(entry.detail(wide: false), .healthOnly)
    }

    func testOneWithBothHalvesIsBananas() {
        let entry = WorkoutEntry(health: healthWorkout(date(0)), summary: summary(date(0)))
        XCTAssertEqual(entry.detail(wide: true), .wide)
    }
}

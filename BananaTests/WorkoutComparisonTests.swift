import XCTest
import SwiftUI

final class WorkoutComparisonTests: XCTestCase {

    private func subject(durationSeconds: TimeInterval, distanceMeters: Double? = nil,
                          avgHeartRate: Double? = nil, activity: String = "Running") -> WorkoutReviewSubject {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let session = FitnessSession(id: UUID(), start: start, end: start.addingTimeInterval(durationSeconds),
                                      activity: activity, avgHeartRate: avgHeartRate, totalEnergy: nil,
                                      totalDistance: distanceMeters, samples: [])
        return WorkoutReviewSubject(summary: FitnessSessionSummary(session: session), health: nil)
    }

    func testReviewLinksToAvailableDetailsOnlyWhenOpenedIndependently() {
        let recorded = subject(durationSeconds: 900)
        let imported = WorkoutReviewSubject(summary: nil, health: HealthWorkout())
        XCTAssertEqual(recorded.detailLinkTitle(fromDetail: false), "Full analysis")
        XCTAssertEqual(imported.detailLinkTitle(fromDetail: false), "Workout details")
        XCTAssertNil(recorded.detailLinkTitle(fromDetail: true))
        XCTAssertNil(imported.detailLinkTitle(fromDetail: true))
        XCTAssertNil(WorkoutReviewSubject(summary: nil, health: nil).detailLinkTitle(fromDetail: false))
    }

    func testNoPeersProducesNoComparisons() {
        let now = subject(durationSeconds: 1_500, distanceMeters: 5_000, avgHeartRate: 140)
        let result = WorkoutComparisons.compute(subject: now, peers: [], distanceUnit: .kilometers, usesPace: true)
        XCTAssertTrue(result.isEmpty)
    }

    func testRunningComparisonProducesDurationDistancePaceAndHeartRateInOrder() {
        let now = subject(durationSeconds: 1_500, distanceMeters: 5_000, avgHeartRate: 140)
        let peer = subject(durationSeconds: 1_800, distanceMeters: 5_000, avgHeartRate: 150)

        let result = WorkoutComparisons.compute(subject: now, peers: [peer], distanceUnit: .kilometers, usesPace: true)

        XCTAssertEqual(result.map(\.title), ["Duration", "Distance", "Pace", "Avg heart rate"])

        let duration = result[0]
        XCTAssertEqual(duration.now, "25:00")
        XCTAssertEqual(duration.usual, "30:00")
        XCTAssertEqual(duration.deltaPercent, -17)
        XCTAssertEqual(duration.tone, WorkoutPalette.neutral)

        let distance = result[1]
        XCTAssertEqual(distance.now, "5.00 km")
        XCTAssertEqual(distance.usual, "5.00 km")
        XCTAssertEqual(distance.deltaPercent, 0)
        XCTAssertEqual(distance.tone, WorkoutPalette.neutral)

        let pace = result[2]
        XCTAssertEqual(pace.now, "5:00 /km")
        XCTAssertEqual(pace.usual, "6:00 /km")
        XCTAssertEqual(pace.deltaPercent, -17)
        XCTAssertEqual(pace.tone, WorkoutPalette.good)

        let heartRate = result[3]
        XCTAssertEqual(heartRate.now, "140 bpm")
        XCTAssertEqual(heartRate.usual, "150 bpm")
        XCTAssertEqual(heartRate.deltaPercent, -7)
        XCTAssertEqual(heartRate.tone, WorkoutPalette.neutral)
    }

    func testSlowerPaceIsToneBad() {
        let now = subject(durationSeconds: 1_800, distanceMeters: 5_000)
        let peer = subject(durationSeconds: 1_500, distanceMeters: 5_000)
        let result = WorkoutComparisons.compute(subject: now, peers: [peer], distanceUnit: .kilometers, usesPace: true)
        let pace = result.first { $0.title == "Pace" }
        XCTAssertEqual(pace?.deltaPercent, 20)
        XCTAssertEqual(pace?.tone, WorkoutPalette.bad)
    }

    func testCyclingComparisonUsesSpeedTitleWithFlippedDeltaSign() {
        let now = subject(durationSeconds: 3_600, distanceMeters: 36_000, activity: "Cycling")
        let peer = subject(durationSeconds: 3_600, distanceMeters: 18_000, activity: "Cycling")

        let result = WorkoutComparisons.compute(subject: now, peers: [peer], distanceUnit: .kilometers, usesPace: false)
        let speed = result.first { $0.title == "Speed" }
        XCTAssertNotNil(speed)
        XCTAssertNil(result.first { $0.title == "Pace" })
        XCTAssertEqual(speed?.now, "36.0 km/h")
        XCTAssertEqual(speed?.usual, "18.0 km/h")
        XCTAssertEqual(speed?.deltaPercent, 50)
        XCTAssertEqual(speed?.tone, WorkoutPalette.good)
    }

    func testMissingDistanceOnSubjectSkipsDistanceAndPaceComparisons() {
        let now = subject(durationSeconds: 1_200, avgHeartRate: 130)
        let peer = subject(durationSeconds: 1_200, distanceMeters: 4_000, avgHeartRate: 130)
        let result = WorkoutComparisons.compute(subject: now, peers: [peer], distanceUnit: .kilometers, usesPace: true)
        XCTAssertEqual(result.map(\.title), ["Duration", "Avg heart rate"])
    }

    func testMilesUnitFormatsDistanceAndPaceInMiles() {
        let now = subject(durationSeconds: 1_609, distanceMeters: 1_609.344)
        let peer = subject(durationSeconds: 1_609, distanceMeters: 1_609.344)
        let result = WorkoutComparisons.compute(subject: now, peers: [peer], distanceUnit: .miles, usesPace: true)
        let distance = result.first { $0.title == "Distance" }
        XCTAssertEqual(distance?.now, "1.00 mi")
        let pace = result.first { $0.title == "Pace" }
        XCTAssertEqual(pace?.now.hasSuffix("/mi"), true)
    }
}

final class WorkoutSplitsTests: XCTestCase {

    func testSwolfRowsComputesPerLapStrokesFromCumulativeDeltas() {
        let laps = [
            FitnessLap(number: 1, duration: 60),
            FitnessLap(number: 2, duration: 65),
            FitnessLap(number: 3, duration: 70),
        ]
        let strokes = [
            WorkoutMetricPoint(t: 30, value: 10),
            WorkoutMetricPoint(t: 59, value: 20),
            WorkoutMetricPoint(t: 90, value: 35),
            WorkoutMetricPoint(t: 124, value: 50),
            WorkoutMetricPoint(t: 150, value: 70),
            WorkoutMetricPoint(t: 194, value: 90),
        ]

        let rows = WorkoutSplits.swolfRows(laps: laps, strokeSeries: strokes)

        XCTAssertEqual(rows.map(\.lapNumber), [1, 2, 3])
        XCTAssertEqual(rows[0].strokes, 20)
        XCTAssertEqual(rows[0].swolf, 80)
        XCTAssertEqual(rows[1].strokes, 30)
        XCTAssertEqual(rows[1].swolf, 95)
        XCTAssertEqual(rows[2].strokes, 40)
        XCTAssertEqual(rows[2].swolf, 110)
    }

    func testSwolfRowsWithNoStrokeDataYieldsNilStrokesAndSwolf() {
        let laps = [FitnessLap(number: 1, duration: 60), FitnessLap(number: 2, duration: 60)]
        let rows = WorkoutSplits.swolfRows(laps: laps, strokeSeries: [])
        XCTAssertEqual(rows.count, 2)
        for row in rows {
            XCTAssertNil(row.strokes)
            XCTAssertNil(row.swolf)
        }
    }

    func testSwolfRowsWithNoLapsIsEmpty() {
        let rows = WorkoutSplits.swolfRows(laps: [], strokeSeries: [WorkoutMetricPoint(t: 10, value: 5)])
        XCTAssertTrue(rows.isEmpty)
    }

    func testSwolfRowsExactPathPairsSamplesByIndexDespiteBoundaryDrift() {
        let laps = [
            FitnessLap(number: 1, duration: 71.1),
            FitnessLap(number: 2, duration: 29.9),
            FitnessLap(number: 3, duration: 30.0),
            FitnessLap(number: 4, duration: 30.0),
            FitnessLap(number: 5, duration: 30.0),
            FitnessLap(number: 6, duration: 30.0),
            FitnessLap(number: 7, duration: 30.0),
            FitnessLap(number: 8, duration: 30.0),
        ]
        let strokes = [
            WorkoutMetricPoint(t: 71.4, value: 11),
            WorkoutMetricPoint(t: 101.4, value: 24),
            WorkoutMetricPoint(t: 131.3, value: 36),
            WorkoutMetricPoint(t: 161.3, value: 50),
            WorkoutMetricPoint(t: 191.3, value: 63),
            WorkoutMetricPoint(t: 221.3, value: 79),
            WorkoutMetricPoint(t: 251.3, value: 91),
            WorkoutMetricPoint(t: 281.3, value: 106),
        ]

        let rows = WorkoutSplits.swolfRows(laps: laps, strokeSeries: strokes)

        XCTAssertEqual(rows.map(\.strokes), [11, 13, 12, 14, 13, 16, 12, 15])
        XCTAssertEqual(rows[0].strokes, 11)
        XCTAssertEqual(rows[1].strokes, 13)
    }

    func testSwolfRowsLapWithoutOwnMarkReportsNilNotZero() {
        let laps = [FitnessLap(number: 1, duration: 30), FitnessLap(number: 2, duration: 30)]
        let strokes = [WorkoutMetricPoint(t: 100, value: 20)]

        let rows = WorkoutSplits.swolfRows(laps: laps, strokeSeries: strokes)

        XCTAssertEqual(rows.count, 2)
        XCTAssertNil(rows[0].strokes)
        XCTAssertNil(rows[0].swolf)
        XCTAssertNil(rows[1].strokes)
        XCTAssertNil(rows[1].swolf)
    }

    func testSwolfRowsFallbackHandlesFewerSamplesThanLaps() {
        let laps = [
            FitnessLap(number: 1, duration: 30),
            FitnessLap(number: 2, duration: 30),
            FitnessLap(number: 3, duration: 30),
        ]
        let strokes = [
            WorkoutMetricPoint(t: 31, value: 5),
            WorkoutMetricPoint(t: 61, value: 13),
        ]

        let rows = WorkoutSplits.swolfRows(laps: laps, strokeSeries: strokes)

        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0].strokes, 5)
        XCTAssertEqual(rows[1].strokes, 8)
        XCTAssertNil(rows[2].strokes)
        XCTAssertNil(rows[2].swolf)
    }

    func testFastestIndexReturnsIndexOfMinimumDuration() {
        struct Item { let duration: TimeInterval }
        let items = [Item(duration: 80), Item(duration: 65), Item(duration: 95)]
        XCTAssertEqual(WorkoutSplits.fastestIndex(items, duration: { $0.duration }), 1)
    }

    func testFastestIndexOnEmptyCollectionIsNil() {
        struct Item { let duration: TimeInterval }
        let items: [Item] = []
        XCTAssertNil(WorkoutSplits.fastestIndex(items, duration: { $0.duration }))
    }

    func testFastestIndexPicksFirstOnTie() {
        struct Item { let duration: TimeInterval }
        let items = [Item(duration: 60), Item(duration: 60)]
        XCTAssertEqual(WorkoutSplits.fastestIndex(items, duration: { $0.duration }), 0)
    }
}

final class DistanceSplitDisplayTests: XCTestCase {
    private func fiveMileRun(meters: Double = 9_549, seconds: TimeInterval = 3_722, points: Int = 254) -> FitnessSessionSummary {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let session = FitnessSession(id: UUID(), start: start, end: start.addingTimeInterval(seconds),
                                     activity: "Running", avgHeartRate: nil, totalEnergy: nil,
                                     totalDistance: meters, samples: [])
        var summary = FitnessSessionSummary(session: session)
        summary.distanceSeries = (0..<points).map { i in
            let f = Double(i) / Double(points - 1)
            return DistancePoint(t: f * seconds, meters: f * meters)
        }
        summary.distanceSplits = FitnessSessionSummary.distanceSplits(from: summary.distanceSeries, interval: 1_000)
        return summary
    }

    func testAMilesReaderGetsMileSplits() {
        let splits = WorkoutSplits.distanceSplits(for: fiveMileRun(), unit: .miles)
        XCTAssertEqual(splits.count, 5, "5.93 mi has five whole miles")
        XCTAssertEqual(splits.map { WorkoutSplits.label($0, unit: .miles) },
                       ["Mile 1", "Mile 2", "Mile 3", "Mile 4", "Mile 5"])
        let perMile = 3_722 * 1_609.344 / 9_549
        for split in splits { XCTAssertEqual(split.duration, perMile, accuracy: 20) }
    }

    func testAKilometreReaderGetsKilometreSplits() {
        let splits = WorkoutSplits.distanceSplits(for: fiveMileRun(), unit: .kilometers)
        XCTAssertEqual(splits.count, 9)
        XCTAssertEqual(WorkoutSplits.label(splits[8], unit: .kilometers), "Kilometer 9")
    }

    func testTheRestOfTheRunIsItsOwnRow() throws {
        let partial = try XCTUnwrap(WorkoutSplits.finalPartial(for: fiveMileRun(), unit: .miles))
        XCTAssertEqual(partial.meters, 9_549 - 5 * 1_609.344, accuracy: 1)
        XCTAssertEqual(partial.duration, 3_722 * partial.meters / 9_549, accuracy: 20)
        XCTAssertNil(WorkoutSplits.finalPartial(for: fiveMileRun(meters: 8_060), unit: .miles),
                     "a few metres past a whole split isn't a row")
    }

    func testTheLabelIsACountNotADistance() {
        let ninth = DistanceSplit(number: 9, distanceMeters: 9_000, duration: 447)
        XCTAssertEqual(WorkoutSplits.label(ninth, unit: .miles), "Mile 9")
    }

    func testWithoutATrackOnlyStoredKilometresAreUsed() {
        var summary = fiveMileRun()
        summary.distanceSeries = []
        XCTAssertEqual(WorkoutSplits.distanceSplits(for: summary, unit: .kilometers).count, 9)
        XCTAssertTrue(WorkoutSplits.distanceSplits(for: summary, unit: .miles).isEmpty,
                      "kilometre splits must not be shown as miles")
    }
}

final class WorkoutReviewCoordinatorTests: XCTestCase {

    private struct BenchmarkReport: Encodable {
        var summaries: Int
        var healthWorkouts: Int
        var iterations: Int
        var baselineNewestMS: Double
        var optimizedNewestMS: Double
        var baselinePeersMS: Double
        var optimizedPeersMS: Double
    }

    private func summary(start: Date, end: Date?, activity: String = "Running",
                         id: UUID = UUID()) -> FitnessSessionSummary {
        let session = FitnessSession(id: id, start: start, end: end, activity: activity,
                                     avgHeartRate: 145, totalEnergy: 400, totalDistance: 5_000, samples: [])
        return FitnessSessionSummary(session: session)
    }

    private func healthWorkout(start: Date, end: Date, activity: String = "Running",
                               id: UUID = UUID()) -> HealthWorkout {
        HealthWorkout(id: id, activity: activity, start: start, end: end,
                      duration: end.timeIntervalSince(start), energyKcal: 400,
                      distanceMeters: 5_000, avgHeartRate: 145, source: "Apple Watch")
    }

    private func baselineNewestWorkout(summaries: [FitnessSessionSummary],
                                       healthWorkouts: [HealthWorkout],
                                       after: Date, now: Date) -> WorkoutReviewSubject? {
        let oldest = now.addingTimeInterval(-WorkoutReviewCoordinator.freshness)
        let tolerance = WorkoutReviewCoordinator.matchTolerance
        func isNews(_ end: Date) -> Bool {
            end.timeIntervalSince(after) > 0.001 && end <= now && end >= oldest
        }

        var subjects: [WorkoutReviewSubject] = []
        for summary in summaries {
            guard let end = summary.end, isNews(end) else { continue }
            subjects.append(WorkoutReviewSubject(summary: summary, health: nil))
        }
        for workout in healthWorkouts {
            if let i = subjects.firstIndex(where: { abs($0.start.timeIntervalSince(workout.start)) < tolerance }) {
                if subjects[i].health == nil { subjects[i].health = workout }
                continue
            }
            if summaries.contains(where: { abs($0.start.timeIntervalSince(workout.start)) < tolerance }) { continue }
            guard isNews(workout.end) else { continue }
            subjects.append(WorkoutReviewSubject(summary: nil, health: workout))
        }
        return subjects.max { $0.end < $1.end }
    }

    private func baselineRecentPeers(of subject: WorkoutReviewSubject,
                                     summaries: [FitnessSessionSummary],
                                     healthWorkouts: [HealthWorkout],
                                     window: TimeInterval = 90 * 24 * 60 * 60) -> [WorkoutReviewSubject] {
        let from = subject.start.addingTimeInterval(-window)
        let tolerance = WorkoutReviewCoordinator.matchTolerance
        let activity = subject.activity.lowercased()
        func matches(_ a: String) -> Bool { a.lowercased() == activity }

        var peers: [WorkoutReviewSubject] = []
        for summary in summaries where matches(summary.activity) {
            guard summary.start >= from, summary.start < subject.start,
                  abs(summary.start.timeIntervalSince(subject.start)) >= tolerance else { continue }
            peers.append(WorkoutReviewSubject(summary: summary, health: nil))
        }
        for workout in healthWorkouts where matches(workout.activity) {
            guard workout.start >= from, workout.start < subject.start,
                  abs(workout.start.timeIntervalSince(subject.start)) >= tolerance else { continue }
            if let i = peers.firstIndex(where: { abs($0.start.timeIntervalSince(workout.start)) < tolerance }) {
                if peers[i].health == nil { peers[i].health = workout }
            } else if !summaries.contains(where: { abs($0.start.timeIntervalSince(workout.start)) < tolerance }) {
                peers.append(WorkoutReviewSubject(summary: nil, health: workout))
            }
        }
        return peers.sorted { $0.start > $1.start }
    }

    private func elapsedMilliseconds(_ work: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        work()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    func testNewestWorkoutMatchesBaselineAtToleranceBoundaries() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let after = now.addingTimeInterval(-7_200)
        let freshStart = now.addingTimeInterval(-3_600)
        let freshEnd = now.addingTimeInterval(-1_800)
        let oldStart = now.addingTimeInterval(-200_000)
        let oldEnd = oldStart.addingTimeInterval(1_800)

        for offset: TimeInterval in [-91, -90, -89, 0, 89, 90, 91] {
            let freshSummary = summary(start: freshStart, end: freshEnd)
            let nearbyHealth = healthWorkout(start: freshStart.addingTimeInterval(offset),
                                             end: freshEnd.addingTimeInterval(offset + 60))
            let actualWithFresh = WorkoutReviewCoordinator.newestWorkout(
                summaries: [freshSummary], healthWorkouts: [nearbyHealth], after: after, now: now)
            let expectedWithFresh = baselineNewestWorkout(
                summaries: [freshSummary], healthWorkouts: [nearbyHealth], after: after, now: now)
            XCTAssertEqual(actualWithFresh, expectedWithFresh, "mismatch at offset \(offset) with fresh summary")
            if abs(offset) < 90 {
                XCTAssertEqual(actualWithFresh?.summary?.id, freshSummary.id)
                XCTAssertEqual(actualWithFresh?.health?.id, nearbyHealth.id)
            } else if offset > 0 {
                XCTAssertNil(actualWithFresh?.summary)
                XCTAssertEqual(actualWithFresh?.health?.id, nearbyHealth.id)
            } else {
                XCTAssertEqual(actualWithFresh?.summary?.id, freshSummary.id, "the recorded workout ends later")
                XCTAssertNil(actualWithFresh?.health)
            }

            let oldSummary = summary(start: oldStart, end: oldEnd)
            let dedupCandidate = healthWorkout(start: oldStart.addingTimeInterval(offset),
                                               end: now.addingTimeInterval(-600))
            let actualWithOld = WorkoutReviewCoordinator.newestWorkout(
                summaries: [oldSummary], healthWorkouts: [dedupCandidate], after: after, now: now)
            let expectedWithOld = baselineNewestWorkout(
                summaries: [oldSummary], healthWorkouts: [dedupCandidate], after: after, now: now)
            XCTAssertEqual(actualWithOld, expectedWithOld, "mismatch at offset \(offset) with old summary")
            if abs(offset) < 90 {
                XCTAssertNil(actualWithOld)
            } else {
                XCTAssertEqual(actualWithOld?.health?.id, dedupCandidate.id)
            }
        }
    }

    func testNewestWorkoutMatchesBaselineWhenFreshnessWindowIsEmpty() {
        let now = Date(timeIntervalSinceReferenceDate: 20_000_000)
        let after = now.addingTimeInterval(-3_600)
        let summaries = (0..<500).map { i -> FitnessSessionSummary in
            let start = now.addingTimeInterval(-TimeInterval((i + 10) * 86_400))
            return summary(start: start, end: start.addingTimeInterval(1_800))
        }
        let healthWorkouts = (0..<1_000).map { i -> HealthWorkout in
            let start = now.addingTimeInterval(-TimeInterval((i + 10) * 43_200))
            return healthWorkout(start: start, end: start.addingTimeInterval(1_800))
        }

        let actual = WorkoutReviewCoordinator.newestWorkout(
            summaries: summaries, healthWorkouts: healthWorkouts, after: after, now: now)
        let expected = baselineNewestWorkout(
            summaries: summaries, healthWorkouts: healthWorkouts, after: after, now: now)

        XCTAssertNil(actual)
        XCTAssertEqual(actual, expected)
    }

    func testNewestWorkoutPreservesFirstMatchAttachmentAndDuplicateDeduplication() {
        let now = Date(timeIntervalSinceReferenceDate: 5_000_000)
        let after = now.addingTimeInterval(-7_200)
        let firstStart = now.addingTimeInterval(-3_600)
        let secondStart = firstStart.addingTimeInterval(40)
        let firstSummary = summary(start: firstStart, end: now.addingTimeInterval(-1_200))
        let secondSummary = summary(start: secondStart, end: now.addingTimeInterval(-1_800))
        let firstHealth = healthWorkout(start: firstStart.addingTimeInterval(20), end: now.addingTimeInterval(-1_100))
        let secondHealth = healthWorkout(start: firstStart.addingTimeInterval(30), end: now.addingTimeInterval(-1_000))
        let standaloneStart = now.addingTimeInterval(-2_400)
        let standaloneFirst = healthWorkout(start: standaloneStart, end: now.addingTimeInterval(-900))
        let standaloneDuplicate = healthWorkout(start: standaloneStart.addingTimeInterval(45), end: now.addingTimeInterval(-300))
        let staleEndForFreshSummary = healthWorkout(start: firstStart.addingTimeInterval(-10), end: after.addingTimeInterval(-60))

        let summaries = [firstSummary, secondSummary]
        let healthWorkouts = [staleEndForFreshSummary, firstHealth, secondHealth, standaloneFirst, standaloneDuplicate]

        let actual = WorkoutReviewCoordinator.newestWorkout(
            summaries: summaries, healthWorkouts: healthWorkouts, after: after, now: now)
        let expected = baselineNewestWorkout(
            summaries: summaries, healthWorkouts: healthWorkouts, after: after, now: now)

        XCTAssertEqual(actual, expected)
        XCTAssertEqual(actual?.health?.id, standaloneFirst.id)

        let actualSummaryMatch = WorkoutReviewCoordinator.newestWorkout(
            summaries: summaries, healthWorkouts: [staleEndForFreshSummary, firstHealth, secondHealth],
            after: after, now: now)
        let expectedSummaryMatch = baselineNewestWorkout(
            summaries: summaries, healthWorkouts: [staleEndForFreshSummary, firstHealth, secondHealth],
            after: after, now: now)
        XCTAssertEqual(actualSummaryMatch, expectedSummaryMatch)
        XCTAssertEqual(actualSummaryMatch?.summary?.id, firstSummary.id)
        XCTAssertEqual(actualSummaryMatch?.health?.id, staleEndForFreshSummary.id)
    }

    func testRecentPeersMatchesBaselineAcrossBoundariesMixedCaseAndDuplicates() {
        let base = Date(timeIntervalSinceReferenceDate: 15_000_000)
        let window: TimeInterval = 90 * 24 * 60 * 60
        let subjectSummary = summary(start: base, end: base.addingTimeInterval(1_800), activity: "Running")
        let subject = WorkoutReviewSubject(summary: subjectSummary, health: nil)
        let from = base.addingTimeInterval(-window)

        let summaries = [
            summary(start: base.addingTimeInterval(-89), end: base.addingTimeInterval(1_711), activity: "Running"),
            summary(start: base.addingTimeInterval(-90), end: base.addingTimeInterval(1_710), activity: "RUNNING"),
            summary(start: base.addingTimeInterval(-91), end: base.addingTimeInterval(1_709), activity: "running"),
            summary(start: base.addingTimeInterval(-86_400), end: base.addingTimeInterval(-84_600), activity: "Running"),
            summary(start: base.addingTimeInterval(-86_360), end: base.addingTimeInterval(-84_560), activity: "running"),
            summary(start: base.addingTimeInterval(-172_800), end: base.addingTimeInterval(-171_000), activity: "Cycling"),
            summary(start: from.addingTimeInterval(-30), end: from.addingTimeInterval(1_770), activity: "Running"),
            summary(start: base.addingTimeInterval(-30), end: base.addingTimeInterval(1_770), activity: "Cycling"),
        ]
        let healthWorkouts = [
            healthWorkout(start: base.addingTimeInterval(-89), end: base.addingTimeInterval(1_711), activity: "Running"),
            healthWorkout(start: base.addingTimeInterval(-90), end: base.addingTimeInterval(1_710), activity: "Running"),
            healthWorkout(start: base.addingTimeInterval(-91), end: base.addingTimeInterval(1_709), activity: "RUNNING"),
            healthWorkout(start: base.addingTimeInterval(-86_380), end: base.addingTimeInterval(-84_580), activity: "rUnNiNg"),
            healthWorkout(start: base.addingTimeInterval(-86_370), end: base.addingTimeInterval(-84_570), activity: "Running"),
            healthWorkout(start: base.addingTimeInterval(-172_780), end: base.addingTimeInterval(-170_980), activity: "Running"),
            healthWorkout(start: from, end: from.addingTimeInterval(1_800), activity: "Running"),
            healthWorkout(start: base.addingTimeInterval(-259_200), end: base.addingTimeInterval(-257_400), activity: "RUNNING"),
            healthWorkout(start: base.addingTimeInterval(-259_150), end: base.addingTimeInterval(-257_350), activity: "running"),
            healthWorkout(start: from.addingTimeInterval(-86_400), end: from.addingTimeInterval(-84_600), activity: "Running"),
        ]

        let actual = WorkoutReviewCoordinator.recentPeers(
            of: subject, summaries: summaries, healthWorkouts: healthWorkouts, window: window)
        let expected = baselineRecentPeers(
            of: subject, summaries: summaries, healthWorkouts: healthWorkouts, window: window)

        XCTAssertEqual(actual, expected)
        XCTAssertEqual(actual.map(\.start), actual.map(\.start).sorted(by: >))
    }

    func testComparisonViewsEvaluateRecentPeersOncePerRender() throws {
        let files = [
            "Banana/Views/PostWorkoutReviewView.swift",
            "Banana/Views/Workouts/WorkoutComparisonCard.swift",
        ]
        for relativePath in files {
            let url = SourceTree.root.appending(path: relativePath)
            let source = try String(contentsOf: url, encoding: .utf8)
            XCTAssertFalse(source.contains("private var comparisons: [WorkoutComparison]"),
                           "\(relativePath) must not recompute peers through a computed comparisons property")
            let recentPeersCalls = source.components(separatedBy: "WorkoutReviewCoordinator.recentPeers(").count - 1
            XCTAssertEqual(recentPeersCalls, 1, "\(relativePath) should invoke recentPeers once")
            XCTAssertTrue(source.contains("comparisons(against: peers)"),
                          "\(relativePath) should pass its computed peers into comparisons")
        }
    }

    func testSyntheticHistoryBenchmarkRecordsBaselineAndOptimizedScaling() throws {
        let now = Date(timeIntervalSinceReferenceDate: 50_000_000)
        let after = now.addingTimeInterval(-30_000)
        let activities = ["Running", "RUNNING", "Cycling", "Swimming", "Walking"]

        let summaries = (0..<500).map { i -> FitnessSessionSummary in
            let start = now.addingTimeInterval(-TimeInterval((i + 1) * 28_800))
            return summary(start: start, end: start.addingTimeInterval(2_400),
                           activity: activities[i % activities.count])
        }
        let healthWorkouts = (0..<1_000).map { i -> HealthWorkout in
            let offset: TimeInterval = i % 3 == 0 ? 35 : 4_200
            let start = now.addingTimeInterval(-TimeInterval((i / 2 + 1) * 28_800) + offset)
            return healthWorkout(start: start, end: start.addingTimeInterval(2_400),
                                 activity: activities[i % activities.count])
        }
        let subject = WorkoutReviewSubject(
            summary: summary(start: now.addingTimeInterval(-3_600), end: now.addingTimeInterval(-1_200), activity: "Running"),
            health: nil)

        let expectedNewest = baselineNewestWorkout(
            summaries: summaries, healthWorkouts: healthWorkouts, after: after, now: now)
        let actualNewest = WorkoutReviewCoordinator.newestWorkout(
            summaries: summaries, healthWorkouts: healthWorkouts, after: after, now: now)
        XCTAssertEqual(actualNewest, expectedNewest)

        let expectedPeers = baselineRecentPeers(
            of: subject, summaries: summaries, healthWorkouts: healthWorkouts)
        let actualPeers = WorkoutReviewCoordinator.recentPeers(
            of: subject, summaries: summaries, healthWorkouts: healthWorkouts)
        XCTAssertEqual(actualPeers, expectedPeers)

        let iterations = 5
        let baselineNewestMS = elapsedMilliseconds {
            for _ in 0..<iterations {
                _ = baselineNewestWorkout(summaries: summaries, healthWorkouts: healthWorkouts, after: after, now: now)
            }
        }
        let optimizedNewestMS = elapsedMilliseconds {
            for _ in 0..<iterations {
                _ = WorkoutReviewCoordinator.newestWorkout(summaries: summaries, healthWorkouts: healthWorkouts, after: after, now: now)
            }
        }
        let baselinePeersMS = elapsedMilliseconds {
            for _ in 0..<iterations {
                _ = baselineRecentPeers(of: subject, summaries: summaries, healthWorkouts: healthWorkouts)
            }
        }
        let optimizedPeersMS = elapsedMilliseconds {
            for _ in 0..<iterations {
                _ = WorkoutReviewCoordinator.recentPeers(of: subject, summaries: summaries, healthWorkouts: healthWorkouts)
            }
        }

        let report = BenchmarkReport(
            summaries: summaries.count,
            healthWorkouts: healthWorkouts.count,
            iterations: iterations,
            baselineNewestMS: baselineNewestMS,
            optimizedNewestMS: optimizedNewestMS,
            baselinePeersMS: baselinePeersMS,
            optimizedPeersMS: optimizedPeersMS)
        let data = try JSONEncoder().encode(report)
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "workout-review-coordinator-benchmark"
        attachment.lifetime = .keepAlways
        add(attachment)
        print("WORKOUT REVIEW BENCH: \(String(data: data, encoding: .utf8) ?? "")")

        XCTAssertEqual(WorkoutReviewCoordinator.newestWorkout(summaries: summaries, healthWorkouts: healthWorkouts, after: after, now: now),
                       baselineNewestWorkout(summaries: summaries, healthWorkouts: healthWorkouts, after: after, now: now))
        XCTAssertEqual(WorkoutReviewCoordinator.recentPeers(of: subject, summaries: summaries, healthWorkouts: healthWorkouts),
                       baselineRecentPeers(of: subject, summaries: summaries, healthWorkouts: healthWorkouts))
    }
}

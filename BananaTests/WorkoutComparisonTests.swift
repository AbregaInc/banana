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

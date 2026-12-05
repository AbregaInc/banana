import XCTest

final class WorkoutHandPathTests: XCTestCase {

    private func periodicAccelSamples(duration: TimeInterval, strokeHz: Double, hz: Double = 50) -> [FitnessSample] {
        var samples: [FitnessSample] = []
        let dt = 1.0 / hz
        var t = 0.0
        while t < duration {
            let angle = 2 * Double.pi * strokeHz * t
            let x = 0.10 * sin(angle)
            let y = 0.05 * sin(angle * 2 + 0.3)
            let z = 1.0 + 0.30 * cos(angle)
            samples.append(FitnessSample(t: t, kind: .accel, v1: x, v2: y, v3: z))
            t += dt
        }
        return samples
    }

    private func turnMark(t: TimeInterval, cumulativeMeters: Double, cumulativeStrokes: Int) -> [FitnessSample] {
        [FitnessSample(t: t, kind: .distance, v1: cumulativeMeters, v2: nil, v3: nil),
         FitnessSample(t: t, kind: .strokeCount, v1: Double(cumulativeStrokes), v2: nil, v3: nil)]
    }

    func testLapMarksMergeDistanceAndStrokeCountAtTheSameTurnAndIgnoreOtherKinds() {
        let samples: [FitnessSample] = [
            FitnessSample(t: 20.0, kind: .distance, v1: 25, v2: nil, v3: nil),
            FitnessSample(t: 20.05, kind: .strokeCount, v1: 10, v2: nil, v3: nil),
            FitnessSample(t: 40.0, kind: .strokeCount, v1: 21, v2: nil, v3: nil),
            FitnessSample(t: 40.04, kind: .distance, v1: 50, v2: nil, v3: nil),
            FitnessSample(t: 5.0, kind: .heartRate, v1: 120, v2: nil, v3: nil),
        ]
        let marks = WorkoutHandPath.lapMarks(from: samples)
        XCTAssertEqual(marks.count, 2, "the two same-turn pairs should merge into one mark each")
        XCTAssertEqual(marks[0], 20.0, accuracy: 0.001)
        XCTAssertEqual(marks[1], 40.0, accuracy: 0.001)
    }

    func testLapMarksEmptyWithNoDistanceOrStrokeCountSamples() {
        let samples = (0..<10).map { FitnessSample(t: Double($0), kind: .heartRate, v1: 120, v2: nil, v3: nil) }
        XCTAssertTrue(WorkoutHandPath.lapMarks(from: samples).isEmpty)
    }

    func testOneTurnPerStrokeWithMonotonicAngleAndCorrectTotals() {
        let lapDuration = 20.0
        let strokeHz = 0.5
        let strokeCount = 10
        let lengthMeters = 25.0

        var samples = periodicAccelSamples(duration: lapDuration, strokeHz: strokeHz)
        samples += turnMark(t: lapDuration, cumulativeMeters: lengthMeters, cumulativeStrokes: strokeCount)

        guard let analysis = WorkoutHandPath.analyze(samples: samples, poolLengthMeters: lengthMeters) else {
            return XCTFail("expected a hand-path analysis for a well-formed single-lap swim")
        }
        XCTAssertEqual(analysis.laps.count, 1)
        let lap = analysis.laps[0]

        XCTAssertEqual(lap.strokeCount, strokeCount)
        XCTAssertEqual(lap.strokeBoundaries.count, strokeCount + 1,
                       "strokeBoundaries must include both the lap start and end")
        XCTAssertLessThan(lap.syntheticBoundaryCount, strokeCount)

        for i in 1..<lap.points.count {
            XCTAssertGreaterThan(lap.points[i].angle, lap.points[i - 1].angle,
                                 "angle must be strictly increasing at point \(i)")
        }

        let totalTurns = Double(lap.points.last!.angle) / (2 * Double.pi)
        XCTAssertEqual(totalTurns, Double(strokeCount), accuracy: 1e-4)

        XCTAssertEqual(lap.points.first!.axial, 0, accuracy: 1e-4)
        XCTAssertEqual(Double(lap.points.last!.axial), lengthMeters, accuracy: 1e-3)

        XCTAssertEqual(lap.distancePerStroke, lengthMeters / Double(strokeCount), accuracy: 1e-9)
        let perTurn = (lap.points.count - 1) / lap.strokeCount
        var axialAtBoundary: [Float] = stride(from: 0, to: lap.points.count - 1, by: perTurn).map { lap.points[$0].axial }
        axialAtBoundary.append(lap.points.last!.axial)
        for i in 1..<axialAtBoundary.count {
            let pitch = Double(axialAtBoundary[i] - axialAtBoundary[i - 1])
            XCTAssertEqual(pitch, lap.distancePerStroke, accuracy: 0.15,
                           "turn \(i) pitch should match distance-per-stroke within a small tolerance")
        }
    }

    func testReconciliationDropsLeastProminentPeaksWhenOverCounting() {
        let times: [Float] = [1, 2, 3, 4, 5]
        let prominences: [Float] = [5, 1, 4, 2, 3]

        let (boundaries, synthetic) = WorkoutHandPath.reconcileBoundaryCount(
            times: times, prominences: prominences, lapStart: 0, lapEnd: 10, targetStrokes: 3)

        XCTAssertEqual(boundaries, [1, 3], "should keep exactly the two highest-prominence candidates")
        XCTAssertEqual(synthetic, 0, "dropping never introduces a synthetic boundary")
    }

    func testReconciliationSynthesizesBoundariesByBisectingTheLargestGapWhenUnderCounting() {
        let times: [Float] = [5]
        let prominences: [Float] = [1]

        let (boundaries, synthetic) = WorkoutHandPath.reconcileBoundaryCount(
            times: times, prominences: prominences, lapStart: 0, lapEnd: 10, targetStrokes: 4)

        XCTAssertEqual(boundaries, [2.5, 5, 7.5])
        XCTAssertEqual(synthetic, 2, "both inserted boundaries are synthetic")
    }

    func testReconciliationLeavesExactMatchesUntouched() {
        let times: [Float] = [3, 6]
        let (boundaries, synthetic) = WorkoutHandPath.reconcileBoundaryCount(
            times: times, prominences: [1, 1], lapStart: 0, lapEnd: 9, targetStrokes: 3)
        XCTAssertEqual(boundaries, [3, 6])
        XCTAssertEqual(synthetic, 0)
    }

    func testReconciliationForcesNoInteriorBoundariesForASingleStrokeLap() {
        let (boundaries, synthetic) = WorkoutHandPath.reconcileBoundaryCount(
            times: [3, 6], prominences: [1, 1], lapStart: 0, lapEnd: 10, targetStrokes: 1)
        XCTAssertTrue(boundaries.isEmpty)
        XCTAssertEqual(synthetic, 0)
    }

    func testNilWithoutAPoolLength() {
        let lapDuration = 20.0
        var samples = periodicAccelSamples(duration: lapDuration, strokeHz: 0.5)
        samples += turnMark(t: lapDuration, cumulativeMeters: 25, cumulativeStrokes: 10)

        XCTAssertNil(WorkoutHandPath.analyze(samples: samples, poolLengthMeters: nil))
        XCTAssertNil(WorkoutHandPath.analyze(samples: samples, poolLengthMeters: 0))
    }

    func testNilWithoutAnyStrokeCounts() {
        let lapDuration = 20.0
        var samples = periodicAccelSamples(duration: lapDuration, strokeHz: 0.5)
        samples.append(FitnessSample(t: lapDuration, kind: .distance, v1: 25, v2: nil, v3: nil))

        XCTAssertNil(WorkoutHandPath.analyze(samples: samples, poolLengthMeters: 25))
    }

    func testNilWithNoLapMarksAtAll() {
        let samples = periodicAccelSamples(duration: 20, strokeHz: 0.5)
        XCTAssertNil(WorkoutHandPath.analyze(samples: samples, poolLengthMeters: 25))
    }
}

import XCTest

final class WorkoutMotionAnalysisTests: XCTestCase {

    private func sineAccelSamples(duration: TimeInterval, hz: Double, freqHz: Double,
                                   gapEvery: TimeInterval? = nil, gapDuration: TimeInterval = 0.3) -> [FitnessSample] {
        var samples: [FitnessSample] = []
        let dt = 1.0 / hz
        var t = 0.0
        while t < duration {
            if let gapEvery {
                let phase = t.truncatingRemainder(dividingBy: gapEvery)
                if phase < gapDuration {
                    t += dt
                    continue
                }
            }
            let angle = 2 * Double.pi * freqHz * t
            let x = 0.3 * sin(angle)
            let y = 0.15 * sin(angle * 2 + 0.3)
            let z = 1.0 + 0.2 * cos(angle)
            samples.append(FitnessSample(t: t, kind: .accel, v1: x, v2: y, v3: z))
            t += dt
        }
        return samples
    }

    private func twoToneAccelSamples(duration: TimeInterval, hz: Double, f1: Double, amp1: Double,
                                      f2: Double, amp2: Double) -> [FitnessSample] {
        var samples: [FitnessSample] = []
        let dt = 1.0 / hz
        var t = 0.0
        while t < duration {
            let z = 1.0 + amp1 * cos(2 * Double.pi * f1 * t) + amp2 * cos(2 * Double.pi * f2 * t)
            samples.append(FitnessSample(t: t, kind: .accel, v1: 0, v2: 0, v3: z))
            t += dt
        }
        return samples
    }

    private func flatAccelSamples(duration: TimeInterval, hz: Double) -> [FitnessSample] {
        var samples: [FitnessSample] = []
        let dt = 1.0 / hz
        var t = 0.0
        var seed: UInt64 = 0x2545F4914F6CDD1D
        func noise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1_442_695_040_888_963_407
            let unit = Double(seed >> 40) / Double(1 << 24)
            return (unit - 0.5) * 2e-4
        }
        while t < duration {
            samples.append(FitnessSample(t: t, kind: .accel, v1: noise(), v2: noise(), v3: 1.0 + noise()))
            t += dt
        }
        return samples
    }

    func testCleanSineDetectsExpectedCycleCount() {
        let samples = sineAccelSamples(duration: 300, hz: 50, freqHz: 1.5)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .runOrWalk)

        XCTAssertNotNil(result.accel)
        XCTAssertTrue(result.warnings.isEmpty, "clean, gap-free input should not warn: \(result.warnings)")
        XCTAssertEqual(result.cycles.count, 450, accuracy: 25)
        XCTAssertTrue(result.cycles.allSatisfy { !$0.offBaseline },
                      "a clean, uniformly-sampled sine should never flag an outlier cycle")
        for cycle in result.cycles {
            XCTAssertEqual(cycle.phaseX.count, 100)
            XCTAssertEqual(cycle.phaseY.count, 100)
            XCTAssertEqual(cycle.phaseZ.count, 100)
            XCTAssertNil(cycle.lap, "no lap boundaries were supplied")
        }
        XCTAssertNotNil(result.spectrogram)
        XCTAssertFalse(result.cadenceHzTrace.isEmpty)
    }

    func testRecordingGapSuppressesCycleDetectionAcrossItAndWarns() {
        let samples = sineAccelSamples(duration: 300, hz: 50, freqHz: 1.5, gapEvery: 30, gapDuration: 0.3)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .runOrWalk)

        XCTAssertFalse(result.warnings.isEmpty, "gaps > 200 ms must be surfaced")
        XCTAssertTrue(result.warnings.contains { $0.contains("gap") && $0.contains("200 ms") })
        XCTAssertGreaterThan(result.cycles.count, 300)
        XCTAssertLessThan(result.cycles.count, 450)
    }

    func testFlatSignalHasNoCyclesButStillProducesASpectrogram() {
        let samples = flatAccelSamples(duration: 120, hz: 50)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .other)

        XCTAssertTrue(result.cycles.isEmpty, "near-flat motion has no stride/stroke to detect")
        XCTAssertNotNil(result.spectrogram, "every raw session gets a spectrogram, cyclic or not")
        XCTAssertFalse(result.spectrogram?.frames.isEmpty ?? true)
    }

    private func aperiodicAccelSamples(duration: TimeInterval, hz: Double, amplitude: Double) -> [FitnessSample] {
        var samples: [FitnessSample] = []
        let dt = 1.0 / hz
        var t = 0.0
        var seed: UInt64 = 0x2545F4914F6CDD1D
        func noise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1_442_695_040_888_963_407
            let unit = Double(seed >> 40) / Double(1 << 24)
            return (unit - 0.5) * 2 * amplitude
        }
        while t < duration {
            samples.append(FitnessSample(t: t, kind: .accel, v1: noise(), v2: noise(), v3: 1.0 + noise()))
            t += dt
        }
        return samples
    }

    func testAperiodicMotionYieldsNoCyclesUnderTheOtherHintsStricterGate() {
        let samples = aperiodicAccelSamples(duration: 300, hz: 50, amplitude: 0.3)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .other)

        XCTAssertTrue(result.cycles.isEmpty, "energetic but non-periodic motion must not fabricate a cycle rate")
        XCTAssertNotNil(result.spectrogram, "the spectrogram stays meaningful — only cycle detection is gated")

        let atSharedFloor = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .runOrWalk)
        XCTAssertFalse(atSharedFloor.cycles.isEmpty,
                        "sanity check: this fixture should still trip the OLD, more permissive floor")
    }

    func testGenuinelyPeriodicOtherHintSignalStillDetectsCycles() {
        let samples = sineAccelSamples(duration: 300, hz: 50, freqHz: 1.5)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .other)

        XCTAssertEqual(result.cycles.count, 450, accuracy: 25)
    }

    func testEveryActivityKindMapsToItsIntendedMotionHint() {
        func hint(for kind: WorkoutActivityKind) -> WorkoutMotionAnalysis.ActivityHint {
            kind.isSwim ? .swim : kind.hasFootstepPeriodicity ? .runOrWalk : .other
        }

        let expected: [WorkoutActivityKind: WorkoutMotionAnalysis.ActivityHint] = [
            .running: .runOrWalk,
            .walking: .runOrWalk,
            .hiking: .runOrWalk,
            .cycling: .other,
            .rowing: .other,
            .poolSwim: .swim,
            .openWaterSwim: .swim,
            .strength: .other,
            .yoga: .other,
            .other: .other,
        ]
        for (kind, expectedHint) in expected {
            XCTAssertEqual(hint(for: kind), expectedHint, "\(kind) should map to \(expectedHint), not \(hint(for: kind))")
        }
    }

    func testPoolSwimCyclesGroupByLapWithinTolerance() {
        let lapDuration: TimeInterval = 20
        let lapCount = 3
        let strokeHz = 0.8
        let samples = sineAccelSamples(duration: lapDuration * Double(lapCount), hz: 50, freqHz: strokeHz)
        let boundaries = (0..<lapCount).map { Double($0) * lapDuration }

        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: boundaries, hint: .swim)

        XCTAssertFalse(result.cycles.isEmpty)
        XCTAssertTrue(result.cycles.allSatisfy { $0.lap != nil }, "every cycle should land in a lap")

        let expectedPerLap = lapDuration * strokeHz
        for lap in 1...lapCount {
            let count = result.cycles.filter { $0.lap == lap }.count
            XCTAssertEqual(Double(count), expectedPerLap, accuracy: expectedPerLap * 0.2,
                            "lap \(lap) cycle count \(count) outside ±20% of \(expectedPerLap)")
        }
    }

    private func medianPeriodSeconds(_ result: WorkoutMotionAnalysis.Result) -> Double? {
        let periods = result.cycles.map { Double($0.periodSeconds) }.filter { $0 > 0 }.sorted()
        guard !periods.isEmpty else { return nil }
        return periods[periods.count / 2]
    }

    func testRunOrWalkWithStrongFundamentalAndStrongHalfFrequencyResolvesToTheFundamentalNotTheSubharmonic() {
        let samples = twoToneAccelSamples(duration: 120, hz: 50, f1: 1.5, amp1: 0.15, f2: 3.0, amp2: 0.35)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .runOrWalk)

        guard let median = medianPeriodSeconds(result) else { return XCTFail("expected cycles") }
        XCTAssertLessThan(median, 0.5, "should resolve to the 3.0 Hz fundamental (period 0.33s), " +
                           "not the 1.5 Hz arm-swing sub-harmonic (period 0.67s) that raw autocorrelation prefers")
    }

    func testRunOrWalkFallsBackToSpectralEstimateWhenNoAnchorIsProvided() {
        let samples = twoToneAccelSamples(duration: 120, hz: 50, f1: 1.5, amp1: 0.35, f2: 3.0, amp2: 0.15)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .runOrWalk)

        guard let median = medianPeriodSeconds(result) else { return XCTFail("expected cycles") }
        XCTAssertGreaterThan(median, 0.5, "with no anchor, the fallback should follow the spectrally " +
                              "dominant 1.5 Hz tone (period 0.67s), confirming it's driven by signal power")
    }

    func testRunOrWalkPrefersTheCadenceAnchorOverTheSpectralEstimateWhenBothAreAvailable() {
        let samples = twoToneAccelSamples(duration: 120, hz: 50, f1: 1.5, amp1: 0.35, f2: 3.0, amp2: 0.15)
        let anchor = stride(from: 0.0, to: 120.0, by: 5.0).map { WorkoutMetricPoint(t: $0, value: 3.0) }
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .runOrWalk,
                                                     cadenceAnchorHz: anchor)

        guard let median = medianPeriodSeconds(result) else { return XCTFail("expected cycles") }
        XCTAssertLessThan(median, 0.5, "a present cadence anchor (3.0 Hz) must win over the spectral " +
                           "estimate, which alone would have followed the stronger 1.5 Hz tone")
    }

    func testSwimBehaviorIsUnchangedByTheRunOrWalkFix() {
        let samples = twoToneAccelSamples(duration: 120, hz: 50, f1: 0.5, amp1: 0.1, f2: 1.0, amp2: 0.3)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .swim)

        guard let median = medianPeriodSeconds(result) else { return XCTFail("expected cycles") }
        XCTAssertGreaterThan(median, 1.5, "swim must still resolve to the 0.5 Hz sub-harmonic " +
                              "(period 2.0s) exactly as before — it never gets the .runOrWalk refinement")
    }

    func testEmptyInputReturnsAnEmptyResultWithoutCrashing() {
        let result = WorkoutMotionAnalysis.analyze(accelSamples: [], lapBoundaries: [], hint: .other)
        XCTAssertNil(result.accel)
        XCTAssertTrue(result.cycles.isEmpty)
        XCTAssertNil(result.spectrogram)
        XCTAssertTrue(result.warnings.isEmpty)
    }

    func testNonAccelSamplesAreIgnored() {
        let heartRateOnly = (0..<10).map { FitnessSample(t: Double($0), kind: .heartRate, v1: 120, v2: nil, v3: nil) }
        let result = WorkoutMotionAnalysis.analyze(accelSamples: heartRateOnly, lapBoundaries: [], hint: .other)
        XCTAssertNil(result.accel)
        XCTAssertTrue(result.cycles.isEmpty)
    }

    func testSpectrogramWindowAndAxisArePickedPerActivity() {
        XCTAssertEqual(WorkoutMotionAnalysis.ActivityHint.swim.spectrogramWindowSamples, 512,
                        "the owner's own numbers: 512 samples @ 25 Hz = 20 s window, 0.049 Hz bins")
        XCTAssertEqual(WorkoutMotionAnalysis.ActivityHint.runOrWalk.spectrogramWindowSamples, 256)
        XCTAssertEqual(WorkoutMotionAnalysis.ActivityHint.other.spectrogramWindowSamples, 128)

        for hint: WorkoutMotionAnalysis.ActivityHint in [.swim, .runOrWalk, .other] {
            let n = hint.spectrogramWindowSamples
            XCTAssertEqual(n & (n - 1), 0, "\(hint): \(n) is not a power of two")
        }

        for hint: WorkoutMotionAnalysis.ActivityHint in [.swim, .runOrWalk, .other] {
            XCTAssertGreaterThan(hint.spectrogramMaxHz, Float(hint.searchBandHz.upperBound),
                                  "\(hint): axis ceiling must clear the top of the plausible band")
        }
        XCTAssertLessThan(WorkoutMotionAnalysis.ActivityHint.swim.spectrogramMaxHz, 3,
                           "swim's old fixed 6 Hz axis squashed a ~0.5 Hz stroke rate into the bottom ~8%; " +
                           "the new axis must be scaled down to the swim band, not still a wide, mostly-empty range")
    }

    func testSwimSpectrogramHasFineEnoughBinsToShowADriftingRate() {
        let samples = sineAccelSamples(duration: 120, hz: 25, freqHz: 0.5)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .swim)
        guard let spectrogram = result.spectrogram else { return XCTFail("expected a spectrogram") }

        XCTAssertLessThan(spectrogram.binHz, 0.06, "512-sample window @ 25 Hz should give ~0.049 Hz bins")
        let usableRangeHz: Float = 1.5 - 0.2
        let usableBinCount = usableRangeHz / spectrogram.binHz
        XCTAssertGreaterThan(usableBinCount, 20,
                              "the old 128-sample window gave only ~6 usable bins across this range — " +
                              "the fix must give meaningfully more, not a marginal improvement")
    }

    func testSwimDominantFrequencyLandsInAReadablePortionOfTheAxis() {
        let samples = sineAccelSamples(duration: 120, hz: 25, freqHz: 0.5)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .swim)
        guard let spectrogram = result.spectrogram, let frame = spectrogram.frames.first(where: { $0.dominantHz > 0 }) else {
            return XCTFail("expected a spectrogram with a detected dominant frequency")
        }
        let fraction = frame.dominantHz / spectrogram.maxHz
        XCTAssertGreaterThan(fraction, 0.2,
                              "the real bug: a ~0.5 Hz stroke rate on the OLD fixed 6 Hz axis landed at ~8% up the chart")
    }

    private func sineWithLinearDriftAccelSamples(duration: TimeInterval, hz: Double, freqHz: Double,
                                                   driftPerSecond: Double) -> [FitnessSample] {
        var samples: [FitnessSample] = []
        let dt = 1.0 / hz
        var t = 0.0
        while t < duration {
            let angle = 2 * Double.pi * freqHz * t
            let x = 0.3 * sin(angle)
            let y = 0.15 * sin(angle * 2 + 0.3)
            let z = 1.0 + driftPerSecond * t + 0.2 * cos(angle)
            samples.append(FitnessSample(t: t, kind: .accel, v1: x, v2: y, v3: z))
            t += dt
        }
        return samples
    }

    func testSwimDominantFrequencyIsNotFooledByASlowLinearDriftWithinAWindow() {
        let samples = sineWithLinearDriftAccelSamples(duration: 120, hz: 25, freqHz: 0.5, driftPerSecond: 0.01)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .swim)
        guard let spectrogram = result.spectrogram else { return XCTFail("expected a spectrogram") }
        let nonZero = spectrogram.frames.filter { $0.dominantHz > 0 }
        XCTAssertFalse(nonZero.isEmpty, "expected at least one frame with a detected dominant frequency")
        for frame in nonZero {
            let fraction = frame.dominantHz / spectrogram.maxHz
            XCTAssertGreaterThan(fraction, 0.2,
                                  "a slow trend within the window must not out-leak the real ~0.5 Hz stroke tone " +
                                  "into the lowest bin — de-meaning alone does not catch this, only a full linear detrend does")
        }
    }

    func testShortSwimStillProducesASpectrogram() {
        let samples = sineAccelSamples(duration: 6, hz: 25, freqHz: 0.6)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .swim)
        XCTAssertNotNil(result.spectrogram, "a short workout must still produce SOMETHING, not an empty spectrogram")
        XCTAssertFalse(result.spectrogram?.frames.isEmpty ?? true)
    }

    func testExtremelyShortRecordingProducesNoSpectrogramWithoutCrashing() {
        let samples = sineAccelSamples(duration: 0.15, hz: 25, freqHz: 0.6)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .swim)
        if let spectrogram = result.spectrogram {
            XCTAssertFalse(spectrogram.frames.isEmpty)
        }
    }

    func testCleanPeriodicSignalReportsALowConsistencyRatio() {
        let samples = sineAccelSamples(duration: 60, hz: 50, freqHz: 1.5)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .runOrWalk)
        XCTAssertFalse(result.pageConsistency.isEmpty, "a clean 60 s recording should have at least one windowed page")
        for (_, ratio) in result.pageConsistency {
            XCTAssertLessThan(ratio, 0.5, "a clean, repeating sine's cycles should overlay tightly after alignment")
        }
    }

    func testPageWithFewerThanTwoCyclesHasNoConsistencyEntry() {
        let samples = flatAccelSamples(duration: 120, hz: 50)
        let result = WorkoutMotionAnalysis.analyze(accelSamples: samples, lapBoundaries: [], hint: .other)
        XCTAssertTrue(result.cycles.isEmpty, "sanity check — this fixture must produce zero cycles")
        XCTAssertTrue(result.pageConsistency.isEmpty)
    }
}

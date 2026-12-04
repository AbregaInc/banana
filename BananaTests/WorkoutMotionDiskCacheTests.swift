import XCTest

final class WorkoutMotionDiskCacheTests: XCTestCase {

    private func tempURL(_ name: String = UUID().uuidString) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("motion-cache-tests-\(name).json")
    }

    func testFloatArrayPackedDataRoundTrips() {
        let cases: [[Float]] = [
            [],
            [0],
            [1, 2, 3, 4, 5],
            [-1.5, 0.0, 3.14159, Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude],
            [Float.leastNonzeroMagnitude, -0.0],
            (0..<1000).map { Float($0) * 0.001 - 0.5 },
        ]
        for original in cases {
            let packed = original.packedData
            let restored = [Float](packedData: packed)
            XCTAssertEqual(restored, original)
        }
    }

    func testFloatArrayPackedDataPreservesNaN() {
        let original: [Float] = [1.0, .nan, -2.5]
        let restored = [Float](packedData: original.packedData)
        XCTAssertEqual(restored?.count, 3)
        XCTAssertEqual(restored?[0], 1.0)
        XCTAssertTrue(restored?[1].isNaN ?? false)
        XCTAssertEqual(restored?[2], -2.5)
    }

    func testFloatArrayPackedDataRejectsMisalignedByteCount() {
        let malformed = Data([0x00, 0x01, 0x02])
        XCTAssertNil([Float](packedData: malformed))
    }

    private func cycle(id: Int, lap: Int?) -> WorkoutMotionAnalysis.Cycle {
        WorkoutMotionAnalysis.Cycle(id: id, lap: lap, startT: Float(id) * 1.5, periodSeconds: 0.9,
                                     phaseX: (0..<100).map { Float($0) }, phaseY: (0..<100).map { Float($0) * 2 },
                                     phaseZ: (0..<100).map { Float($0) * -1 }, offBaseline: id % 2 == 0)
    }

    func testCycleCodableRoundTrips() throws {
        let original = cycle(id: 7, lap: 3)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WorkoutMotionAnalysis.Cycle.self, from: data)
        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.lap, original.lap)
        XCTAssertEqual(decoded.startT, original.startT)
        XCTAssertEqual(decoded.periodSeconds, original.periodSeconds)
        XCTAssertEqual(decoded.phaseX, original.phaseX)
        XCTAssertEqual(decoded.phaseY, original.phaseY)
        XCTAssertEqual(decoded.phaseZ, original.phaseZ)
        XCTAssertEqual(decoded.offBaseline, original.offBaseline)
    }

    func testCycleCodableRoundTripsNilLap() throws {
        let original = cycle(id: 1, lap: nil)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WorkoutMotionAnalysis.Cycle.self, from: data)
        XCTAssertNil(decoded.lap)
    }

    func testSpectrogramFrameCodableRoundTrips() throws {
        let original = WorkoutMotionAnalysis.SpectrogramFrame(t: 12.5, dominantHz: 1.8, bins: (0..<31).map { Float($0) * 0.1 })
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WorkoutMotionAnalysis.SpectrogramFrame.self, from: data)
        XCTAssertEqual(decoded.t, original.t)
        XCTAssertEqual(decoded.dominantHz, original.dominantHz)
        XCTAssertEqual(decoded.bins, original.bins)
    }

    private func lap(id: Int, pointCount: Int) -> WorkoutHandPath.Lap {
        let points = (0..<pointCount).map {
            WorkoutHandPath.Point(t: Float($0) * 0.04, angle: Float($0) * 0.3, axial: Float($0) * 0.6, effort: Float($0 % 10) / 10)
        }
        return WorkoutHandPath.Lap(id: id, lengthMeters: 22.86, startT: Double(id) * 40, duration: 38.4,
                                    strokeCount: pointCount / 24, distancePerStroke: 1.9, points: points,
                                    strokeBoundaries: [0, 10, 20, 30], syntheticBoundaryCount: 1,
                                    planarity: 2.4, warnings: ["1 of 3 stroke boundaries are synthetic"])
    }

    func testLapCodableRoundTrips() throws {
        let original = lap(id: 5, pointCount: 337)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WorkoutHandPath.Lap.self, from: data)
        XCTAssertEqual(decoded.id, original.id)
        XCTAssertEqual(decoded.lengthMeters, original.lengthMeters)
        XCTAssertEqual(decoded.startT, original.startT)
        XCTAssertEqual(decoded.duration, original.duration)
        XCTAssertEqual(decoded.strokeCount, original.strokeCount)
        XCTAssertEqual(decoded.distancePerStroke, original.distancePerStroke)
        XCTAssertEqual(decoded.points, original.points)
        XCTAssertEqual(decoded.strokeBoundaries, original.strokeBoundaries)
        XCTAssertEqual(decoded.syntheticBoundaryCount, original.syntheticBoundaryCount)
        XCTAssertEqual(decoded.planarity, original.planarity)
        XCTAssertEqual(decoded.warnings, original.warnings)
    }

    func testLapCodableRoundTripsWithNoPoints() throws {
        let original = lap(id: 0, pointCount: 0)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WorkoutHandPath.Lap.self, from: data)
        XCTAssertTrue(decoded.points.isEmpty)
    }

    func testIsFreshRequiresMatchingVersionAndSampleFileSize() {
        let entry = WorkoutMotionCacheEntry(version: 3, sampleFileSize: 4_359_663, result: nil, handPath: nil)
        XCTAssertTrue(entry.isFresh(version: 3, sampleFileSize: 4_359_663))
        XCTAssertFalse(entry.isFresh(version: 4, sampleFileSize: 4_359_663), "a code-version bump must invalidate the cache")
        XCTAssertFalse(entry.isFresh(version: 3, sampleFileSize: 4_359_664),
                        "a different sample file size — e.g. a re-trimmed recording — must invalidate the cache")
        XCTAssertFalse(entry.isFresh(version: 4, sampleFileSize: 999),
                        "both stale is still stale, not accidentally fresh")
    }

    func testSaveThenLoadRoundTripsAFullEntry() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let result = WorkoutMotionAnalysis.Result(accel: nil, cycles: [cycle(id: 0, lap: 1), cycle(id: 1, lap: 1)],
                                                   spectrogram: nil, cadenceHzTrace: [], warnings: ["1 gap > 200 ms skipped"],
                                                   pageConsistency: [0: 0.42])
        let handPath = WorkoutHandPath.Analysis(laps: [lap(id: 0, pointCount: 40)], radiusMeters: 0.6, warnings: [])
        let entry = WorkoutMotionCacheEntry(version: WorkoutMotionDiskCache.version, sampleFileSize: 1_234, result: result, handPath: handPath)

        WorkoutMotionDiskCache.save(entry, to: url)
        let loaded = WorkoutMotionDiskCache.load(from: url, sampleFileSize: 1_234)

        XCTAssertEqual(loaded?.result?.cycles.count, 2)
        XCTAssertEqual(loaded?.result?.cycles.first?.phaseX, cycle(id: 0, lap: 1).phaseX)
        XCTAssertEqual(loaded?.handPath?.laps.first?.points.count, 40)
        XCTAssertEqual(loaded?.result?.warnings, ["1 gap > 200 ms skipped"])
        XCTAssertEqual(loaded?.result?.pageConsistency, [0: 0.42], "pageConsistency must round-trip with the rest of the per-lap analysis")
    }

    func testSaveThenLoadRoundTripsNilFields() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let entry = WorkoutMotionCacheEntry(version: WorkoutMotionDiskCache.version, sampleFileSize: 500, result: nil, handPath: nil)
        WorkoutMotionDiskCache.save(entry, to: url)
        let loaded = WorkoutMotionDiskCache.load(from: url, sampleFileSize: 500)
        XCTAssertNotNil(loaded, "a cached negative result must still be a cache hit")
        XCTAssertNil(loaded?.result)
        XCTAssertNil(loaded?.handPath)
    }

    func testLoadMissesOnSampleFileSizeMismatch() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let entry = WorkoutMotionCacheEntry(version: WorkoutMotionDiskCache.version, sampleFileSize: 1_000, result: nil, handPath: nil)
        WorkoutMotionDiskCache.save(entry, to: url)
        XCTAssertNil(WorkoutMotionDiskCache.load(from: url, sampleFileSize: 1_001))
    }

    func testLoadMissesOnVersionMismatch() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let futureEntry = WorkoutMotionCacheEntry(version: WorkoutMotionDiskCache.version + 1, sampleFileSize: 1_000, result: nil, handPath: nil)
        WorkoutMotionDiskCache.save(futureEntry, to: url)
        XCTAssertNil(WorkoutMotionDiskCache.load(from: url, sampleFileSize: 1_000))
    }

    func testLoadMissesWhenFileAbsent() {
        let url = tempURL("absent")
        XCTAssertNil(WorkoutMotionDiskCache.load(from: url, sampleFileSize: 1_000))
    }

    func testLoadMissesOnCorruptFile() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not json".utf8).write(to: url)
        XCTAssertNil(WorkoutMotionDiskCache.load(from: url, sampleFileSize: 1_000))
    }
}

import XCTest

final class FitnessIndexPersistenceTests: XCTestCase {
    private func makeTempDirectory(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSession(id: UUID = UUID(), start: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> FitnessSession {
        var samples: [FitnessSample] = []
        for i in 0..<5 {
            let t = Double(i) * 10
            samples.append(FitnessSample(t: t, kind: .heartRate, v1: 140 + Double(i), v2: nil, v3: nil))
            samples.append(FitnessSample(t: t, kind: .location, v1: 37.0 + Double(i) * 0.01,
                                         v2: -122.0 - Double(i) * 0.01, v3: 3.0))
            samples.append(FitnessSample(t: t, kind: .distance, v1: Double(i) * 50, v2: nil, v3: nil))
        }
        return FitnessSession(id: id, start: start, end: start.addingTimeInterval(300), activity: "Running",
                              avgHeartRate: 142, totalEnergy: 300, totalDistance: 2_000, samples: samples)
    }

    private func makeSummary(id: UUID = UUID(), start: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> FitnessSessionSummary {
        FitnessSessionSummary(session: makeSession(id: id, start: start))
    }

    private func jsonObject(from summary: FitnessSessionSummary) throws -> [String: Any] {
        let data = try JSONEncoder().encode(summary)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func data(from object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    func testIndex_oneCorruptSummaryAmongSeveralLoadsTheGoodOnesAndReportsDroppedCount() throws {
        let dir = try makeTempDirectory("FitnessIndex")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("summaries.json")

        let good1 = makeSummary()
        let good2 = makeSummary()
        var corrupt = try jsonObject(from: makeSummary())
        corrupt["id"] = "not-a-uuid"

        let array: [Any] = [try jsonObject(from: good1), corrupt, try jsonObject(from: good2)]
        try data(from: array).write(to: url)

        guard case let .loaded(snapshot) = FitnessIndexLoader.load(from: url) else {
            return XCTFail("expected .loaded")
        }
        XCTAssertEqual(Set(snapshot.summaries.map(\.id)), Set([good1.id, good2.id]))
        XCTAssertEqual(snapshot.droppedCount, 1)
    }

    func testIndex_whollyUnparseableFileIsQuarantinedWithOriginalBytesIntact() throws {
        let dir = try makeTempDirectory("FitnessIndex")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("summaries.json")
        let garbage = Data("definitely not valid json [{".utf8)
        try garbage.write(to: url)

        let result = FitnessIndexLoader.load(from: url)
        guard case let .corrupt(_, quarantinedTo) = result else {
            return XCTFail("expected .corrupt, got \(result)")
        }
        let quarantineURL = try XCTUnwrap(quarantinedTo, "a writable temp dir must produce a quarantine copy")
        XCTAssertNotEqual(quarantineURL, url)
        XCTAssertEqual(try Data(contentsOf: url), garbage, "the original summaries.json must be left untouched")
        XCTAssertEqual(try Data(contentsOf: quarantineURL), garbage, "the quarantine copy must match byte-for-byte")
    }

    func testIndex_missingFileIsEmptyNotAnError() throws {
        let dir = try makeTempDirectory("FitnessIndex")
        defer { try? FileManager.default.removeItem(at: dir) }

        let result = FitnessIndexLoader.load(from: dir.appendingPathComponent("summaries.json"))
        guard case .empty = result else {
            return XCTFail("expected .empty for a brand-new install, got \(result)")
        }
    }

    func testSummary_missingNewlyAddedKeysStillLoads() throws {
        let id = UUID()
        let json = #"{"id":"\#(id.uuidString)","start":0}"#
        let decoded = try JSONDecoder().decode(FitnessSessionSummary.self, from: Data(json.utf8))

        XCTAssertEqual(decoded.id, id)
        XCTAssertEqual(decoded.start, Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertEqual(decoded.activity, "Workout")
        XCTAssertEqual(decoded.sampleCount, 0)
        XCTAssertEqual(decoded.signalCounts, [:])
        XCTAssertEqual(decoded.route, [])
        XCTAssertEqual(decoded.speedSeries, [])
        XCTAssertEqual(decoded.derivedCadenceSeries, [])
        XCTAssertEqual(decoded.laps, [])
        XCTAssertNil(decoded.insights)
        XCTAssertNil(decoded.outdoorConditions)
        XCTAssertNil(decoded.end)
    }

    func testSummary_missingRequiredIDFailsToDecode() {
        let json = #"{"start":0}"#
        XCTAssertThrowsError(try JSONDecoder().decode(FitnessSessionSummary.self, from: Data(json.utf8)))
    }

    func testSummary_missingRequiredStartFailsToDecode() {
        let json = #"{"id":"\#(UUID().uuidString)"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(FitnessSessionSummary.self, from: Data(json.utf8)))
    }

    func testSummary_roundTripOfARealisticSummaryIsUnchanged() throws {
        let original = makeSummary()
        XCTAssertFalse(original.route.isEmpty)
        XCTAssertFalse(original.heartRateSeries.isEmpty)
        XCTAssertNotNil(original.insights)

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(FitnessSessionSummary.self, from: data)

        XCTAssertEqual(decoded, original)
    }

    func testSummary_corruptPointWithinNestedSeriesIsDroppedNotFatal() throws {
        let id = UUID()
        let json = """
        {
            "id": "\(id.uuidString)",
            "start": 0,
            "route": [
                {"lat": 37.0, "lon": -122.0},
                {"lat": 37.1},
                {"lat": 37.2, "lon": -122.2}
            ]
        }
        """
        let decoded = try JSONDecoder().decode(FitnessSessionSummary.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.route.map(\.lat), [37.0, 37.2])
    }

    func testSummary_malformedInsightsValueIsDroppedNotFatal() throws {
        let id = UUID()
        let json = #"{"id":"\#(id.uuidString)","start":0,"insights":"not an object"}"#
        let decoded = try JSONDecoder().decode(FitnessSessionSummary.self, from: Data(json.utf8))
        XCTAssertNil(decoded.insights)
    }

    func testPlausibility_distantPastStartIsNotPlausible() {
        var summary = makeSummary()
        summary.start = .distantPast
        XCTAssertFalse(summary.hasPlausibleStart)
    }

    func testPlausibility_legitimatelyOldStartIsPlausible() {
        var summary = makeSummary()
        summary.start = Date(timeIntervalSince1970: 1_420_070_400)
        XCTAssertTrue(summary.hasPlausibleStart)
    }

    func testPlausibility_emptyButPlausibleRecordIsNotRejected() throws {
        let id = UUID()
        let json = #"{"id":"\#(id.uuidString)","start":1700000000}"#
        let summary = try JSONDecoder().decode(FitnessSessionSummary.self, from: Data(json.utf8))
        XCTAssertEqual(summary.sampleCount, 0)
        XCTAssertTrue(summary.route.isEmpty)
        XCTAssertTrue(summary.heartRateSeries.isEmpty)
        XCTAssertTrue(summary.hasPlausibleStart)
    }

    func testPlausibility_exactlyAtTheFloorIsPlausible() {
        var summary = makeSummary()
        summary.start = FitnessSessionSummary.earliestPlausibleStart
        XCTAssertTrue(summary.hasPlausibleStart)
    }

    func testIndex_distantPastSummaryIsRejectedAndReportedSeparatelyFromDecodeFailures() throws {
        let dir = try makeTempDirectory("FitnessIndex")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("summaries.json")

        let good = makeSummary()
        var phantom = makeSummary()
        phantom.start = .distantPast

        let array: [Any] = [try jsonObject(from: good), try jsonObject(from: phantom)]
        try data(from: array).write(to: url)

        guard case let .loaded(snapshot) = FitnessIndexLoader.load(from: url) else {
            return XCTFail("expected .loaded")
        }
        XCTAssertEqual(snapshot.summaries.map(\.id), [good.id])
        XCTAssertEqual(snapshot.droppedCount, 0, "the phantom decoded fine — it must not be counted as a decode failure")
        XCTAssertEqual(snapshot.rejectedImplausibleIDs, [phantom.id])
    }

    func testIndex_legitimatelyOldSummaryOnDiskLoadsNormally() throws {
        let dir = try makeTempDirectory("FitnessIndex")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("summaries.json")

        var old = makeSummary()
        old.start = Date(timeIntervalSince1970: 1_420_070_400)
        let array: [Any] = [try jsonObject(from: old)]
        try data(from: array).write(to: url)

        guard case let .loaded(snapshot) = FitnessIndexLoader.load(from: url) else {
            return XCTFail("expected .loaded")
        }
        XCTAssertEqual(snapshot.summaries.map(\.id), [old.id])
        XCTAssertEqual(snapshot.rejectedImplausibleIDs, [])
    }
}

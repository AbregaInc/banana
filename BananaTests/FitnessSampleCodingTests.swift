import XCTest

final class FitnessSampleCodingTests: XCTestCase {

    func testExistingKindCodesAreUnchanged() {
        let expected: [FitnessSample.Kind: UInt8] = [
            .heartRate: 0, .energy: 1, .distance: 2, .accel: 3, .gyro: 4, .location: 5,
            .altitude: 6, .cadence: 7, .power: 8, .strideLength: 9, .verticalOscillation: 10,
            .groundContactTime: 11, .strokeCount: 12, .speed: 13, .orientation: 14,
        ]
        for (kind, code) in expected {
            XCTAssertEqual(kind.code, code, "\(kind) changed on-disk code")
        }
    }

    func testNewKindCodesAreAppendedAfterOrientation() {
        let expected: [FitnessSample.Kind: UInt8] = [
            .stepCount: 15, .physicalEffort: 16, .effortScore: 17, .perfusionIndex: 18,
            .underwaterDepth: 19, .waterTemperature: 20, .barometricAltitude: 21,
            .strokeStyle: 22,
        ]
        for (kind, code) in expected {
            XCTAssertEqual(kind.code, code, "\(kind) has an unexpected on-disk code")
        }
    }

    func testEveryKindRoundTripsThroughItsCode() {
        let allKinds: [FitnessSample.Kind] = [
            .heartRate, .energy, .distance, .accel, .gyro, .location, .altitude, .cadence,
            .power, .strideLength, .verticalOscillation, .groundContactTime, .strokeCount,
            .speed, .orientation, .stepCount, .physicalEffort, .effortScore, .perfusionIndex,
            .underwaterDepth, .waterTemperature, .barometricAltitude, .strokeStyle,
        ]
        for kind in allKinds {
            XCTAssertEqual(FitnessSample.Kind(code: kind.code), kind)
        }
    }

    func testNewKindSampleRoundTripsThroughBinaryEncoding() {
        let samples: [FitnessSample] = [
            FitnessSample(t: 12.5, kind: .stepCount, v1: 1_204, v2: nil, v3: nil),
            FitnessSample(t: 40.0, kind: .barometricAltitude, v1: 88.3, v2: nil, v3: nil),
            FitnessSample(t: 41.0, kind: .strokeStyle, v1: 2, v2: nil, v3: nil),
        ]
        let data = FitnessSample.encodeBinary(samples)
        let decoded = FitnessSample.decodeBinary(data)
        XCTAssertEqual(decoded.count, samples.count)
        for (original, roundTripped) in zip(samples, decoded) {
            XCTAssertEqual(roundTripped.kind, original.kind)
            XCTAssertEqual(roundTripped.t, original.t)
            XCTAssertEqual(roundTripped.v1, original.v1)
            XCTAssertNil(roundTripped.v2)
            XCTAssertNil(roundTripped.v3)
        }
    }

    func testOlderStyleRecordStillDecodes() {
        var data = Data()
        data.append(0)
        func appendBits(_ value: Double) {
            var bits = value.bitPattern
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        appendBits(3.5)
        appendBits(142.0)
        appendBits(.nan)
        appendBits(.nan)

        let decoded = FitnessSample.decodeBinary(data)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded.first?.kind, .heartRate)
        XCTAssertEqual(decoded.first?.t, 3.5)
        XCTAssertEqual(decoded.first?.v1, 142.0)
        XCTAssertNil(decoded.first?.v2)
    }

    func testUnknownKindByteIsSkippedNotCrashed() {
        var data = Data()
        let known = FitnessSample(t: 1, kind: .heartRate, v1: 100, v2: nil, v3: nil)
        FitnessSample.appendBinary(known, to: &data)
        data.append(200)
        for _ in 0..<4 { var bits = Double(0).bitPattern; withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) } }
        let known2 = FitnessSample(t: 2, kind: .distance, v1: 50, v2: nil, v3: nil)
        FitnessSample.appendBinary(known2, to: &data)

        let decoded = FitnessSample.decodeBinary(data)
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0].kind, .heartRate)
        XCTAssertEqual(decoded[1].kind, .distance)
    }

    private func speedSample(_ t: TimeInterval, _ mps: Double) -> FitnessSample {
        FitnessSample(t: t, kind: .speed, v1: mps, v2: nil, v3: nil)
    }
    private func strideSample(_ t: TimeInterval, _ meters: Double) -> FitnessSample {
        FitnessSample(t: t, kind: .strideLength, v1: meters, v2: nil, v3: nil)
    }

    func testDerivedCadenceUsesMostRecentSpeedAtOrBeforeStrideSample() {
        let samples = [
            speedSample(0, 2.0),
            strideSample(5, 1.0),
            speedSample(10, 3.0),
            strideSample(12, 1.0),
        ]
        let cadence = FitnessSessionSummary.derivedCadenceSeries(from: samples)
        XCTAssertEqual(cadence.count, 2)
        XCTAssertEqual(cadence[0].t, 5)
        XCTAssertEqual(cadence[0].value, 2.0 * 60 / 1.0, accuracy: 1e-9)
        XCTAssertEqual(cadence[1].t, 12)
        XCTAssertEqual(cadence[1].value, 3.0 * 60 / 1.0, accuracy: 1e-9)
    }

    func testDerivedCadenceSkipsStrideBeforeAnySpeedIsKnown() {
        let samples = [
            strideSample(0, 1.2),
            speedSample(5, 3.0),
            strideSample(6, 1.2),
        ]
        let cadence = FitnessSessionSummary.derivedCadenceSeries(from: samples)
        XCTAssertEqual(cadence.count, 1)
        XCTAssertEqual(cadence[0].t, 6)
    }

    func testDerivedCadenceProducesNothingForZeroStrideLength() {
        let samples = [
            speedSample(0, 3.0),
            strideSample(1, 0.0),
            strideSample(2, 1.0),
        ]
        let cadence = FitnessSessionSummary.derivedCadenceSeries(from: samples)
        XCTAssertEqual(cadence.count, 1)
        XCTAssertEqual(cadence[0].t, 2)
        XCTAssertTrue(cadence.allSatisfy { $0.value.isFinite })
    }

    func testDerivedCadenceIsEmptyWithoutStrideLengthSamples() {
        let samples = [speedSample(0, 3.0), speedSample(5, 4.0)]
        XCTAssertTrue(FitnessSessionSummary.derivedCadenceSeries(from: samples).isEmpty)
    }
}

final class RoutePlaceTests: XCTestCase {
    private func track(_ offsets: [(Double, Double)], at lat: Double = 37.3861, lon: Double = -122.0839) -> [RoutePoint] {
        offsets.map { RoutePoint(lat: lat + $0.0, lon: lon + $0.1) }
    }

    func testGPSJitterInsideABuildingIsOnePlace() {
        let jitter = track([(0.00025, 0), (-0.00025, 0.0003), (0, -0.0003), (0.0001, 0.0001)])
        XCTAssertTrue(jitter.isOnePlace)
        XCTAssertEqual(jitter.center!.lat, 37.3861 + 0.000025, accuracy: 1e-9)
    }

    func testARunAroundTheBlockIsARoute() {
        let run = track([(0, 0), (0.0027, 0), (0.0027, 0.002), (0, 0)])
        XCTAssertFalse(run.isOnePlace)
    }

    func testTheEdgeIsAHundredMetres() {
        XCTAssertTrue(track([(0, 0), (0.00162, 0)]).isOnePlace)
        XCTAssertFalse(track([(0, 0), (0.00198, 0)]).isOnePlace)
    }

    func testOnePointOrNoneIsNoPlace() {
        XCTAssertFalse(track([]).isOnePlace)
        XCTAssertFalse(track([(0, 0)]).isOnePlace)
    }
}

import XCTest

final class HandPathSceneTests: XCTestCase {

    private func point(t: Float, angle: Float, axial: Float, effort: Float = 0.5) -> WorkoutHandPath.Point {
        WorkoutHandPath.Point(t: t, angle: angle, axial: axial, effort: effort)
    }

    private func lap(points: [WorkoutHandPath.Point], lengthMeters: Double = 25,
                      strokeCount: Int = 10, planarity: Float = 3.0, syntheticBoundaryCount: Int = 0) -> WorkoutHandPath.Lap {
        WorkoutHandPath.Lap(id: 0, lengthMeters: lengthMeters, startT: 0, duration: 20,
                            strokeCount: strokeCount, distancePerStroke: lengthMeters / Double(max(strokeCount, 1)),
                            points: points, strokeBoundaries: [], syntheticBoundaryCount: syntheticBoundaryCount,
                            planarity: planarity, warnings: [])
    }

    func testKnownPointProjectsSideOn() {
        let p = point(t: 0, angle: 0, axial: 5)
        let projected = HandPathScene.project(p, radiusMeters: 1, camera: HandPathScene.Camera(azimuth: 0, elevation: 0, zoom: 1, radiusExaggeration: 1))
        XCTAssertEqual(projected.x, 5, accuracy: 1e-9)
        XCTAssertEqual(projected.y, 1, accuracy: 1e-9)
        XCTAssertEqual(projected.depth, 0, accuracy: 1e-9)
    }

    func testKnownPointProjectsDownTheLane() {
        let camera = HandPathScene.Camera(azimuth: .pi / 2, elevation: 0, zoom: 1, radiusExaggeration: 1)
        let p = point(t: 0, angle: 0, axial: 5)
        let projected = HandPathScene.project(p, radiusMeters: 1, camera: camera)
        XCTAssertEqual(projected.x, 0, accuracy: 1e-9)
        XCTAssertEqual(projected.y, 1, accuracy: 1e-9)
        XCTAssertEqual(projected.depth, 5, accuracy: 1e-9)
    }

    func testDefaultCameraIsTiltedOffDeadSideOn() {
        XCTAssertNotEqual(HandPathScene.Camera.default.azimuth, 0)
        XCTAssertNotEqual(HandPathScene.Camera.default.elevation, 0)
        XCTAssertNotEqual(HandPathScene.Camera.default, HandPathScene.Camera.side)
    }

    func testDefaultCameraSeparatesNearAndFarHalvesOfARing() {
        let near = HandPathScene.project(point(t: 0, angle: .pi / 2, axial: 5), radiusMeters: 0.6, camera: .default)
        let far = HandPathScene.project(point(t: 0, angle: 3 * .pi / 2, axial: 5), radiusMeters: 0.6, camera: .default)
        XCTAssertGreaterThan(abs(near.x - far.x), 0.05, "near/far halves of a coil should visibly separate on screen under the default camera")
        XCTAssertGreaterThan(abs(near.depth - far.depth), 0.5)

        let sideNear = HandPathScene.project(point(t: 0, angle: .pi / 2, axial: 5), radiusMeters: 0.6, camera: .side)
        let sideFar = HandPathScene.project(point(t: 0, angle: 3 * .pi / 2, axial: 5), radiusMeters: 0.6, camera: .side)
        XCTAssertEqual(sideNear.x, sideFar.x, accuracy: 1e-9)
    }

    func testNearSegmentsAreWiderAndMoreOpaqueThanFarSegments() {
        let points = stride(from: 0, to: 4 * Double.pi, by: 0.2).map {
            point(t: Float($0), angle: Float($0), axial: Float($0))
        }
        let drawing = HandPathScene.build(lap: lap(points: points), radiusMeters: 0.6, camera: .default)
        guard let nearest = drawing.segments.min(by: { $0.depth < $1.depth }),
              let farthest = drawing.segments.max(by: { $0.depth < $1.depth }) else {
            return XCTFail("expected segments")
        }
        XCTAssertGreaterThan(nearest.width, farthest.width)
        XCTAssertGreaterThan(nearest.opacity, farthest.opacity)
        for segment in drawing.segments {
            XCTAssertGreaterThanOrEqual(segment.opacity, 0)
            XCTAssertLessThanOrEqual(segment.opacity, 1)
        }
    }

    func testRadiusExaggerationScalesTheRadialComponentsOnly() {
        let p = point(t: 0, angle: .pi / 2, axial: 3)
        let projected = HandPathScene.project(p, radiusMeters: 0.6,
                                               camera: HandPathScene.Camera(azimuth: 0, elevation: 0, zoom: 1, radiusExaggeration: 4))
        XCTAssertEqual(projected.x, 3, accuracy: 1e-9)
        XCTAssertEqual(projected.y, 0, accuracy: 1e-6)
        XCTAssertEqual(projected.depth, 2.4, accuracy: 1e-6)
    }

    func testSegmentsAreDepthSortedFarthestFirst() {
        let points = stride(from: 0, to: 4 * Double.pi, by: 0.3).map {
            point(t: Float($0), angle: Float($0), axial: Float($0))
        }
        let drawing = HandPathScene.build(lap: lap(points: points), radiusMeters: 0.6, camera: .side)
        XCTAssertFalse(drawing.segments.isEmpty)
        for i in 0..<max(drawing.segments.count - 1, 0) {
            XCTAssertGreaterThanOrEqual(drawing.segments[i].depth, drawing.segments[i + 1].depth,
                                        "segment \(i) should not be nearer than segment \(i + 1) in a back-to-front list")
        }
    }

    func testSegmentCountIsOneLessThanPointCount() {
        for n in [0, 1, 2, 5, 24] {
            let points = (0..<n).map { point(t: Float($0), angle: Float($0) * 0.5, axial: Float($0)) }
            let drawing = HandPathScene.build(lap: lap(points: points), radiusMeters: 0.6, camera: .side)
            let expected = max(n - 1, 0)
            XCTAssertEqual(drawing.segments.count, expected, "n=\(n) points should yield \(expected) segments")
        }
    }

    func testZeroPointLapYieldsNoSegments() {
        let drawing = HandPathScene.build(lap: lap(points: []), radiusMeters: 0.6, camera: .side)
        XCTAssertTrue(drawing.segments.isEmpty)
        XCTAssertFalse(drawing.laneBehind.isEmpty && drawing.laneFront.isEmpty)
    }

    func testSinglePointLapYieldsNoSegments() {
        let drawing = HandPathScene.build(lap: lap(points: [point(t: 0, angle: 0, axial: 0)]), radiusMeters: 0.6, camera: .side)
        XCTAssertTrue(drawing.segments.isEmpty)
    }

    func testZeroLengthLapYieldsAnEntirelyEmptyDrawing() {
        let points = [point(t: 0, angle: 0, axial: 0), point(t: 1, angle: 1, axial: 1)]
        let drawing = HandPathScene.build(lap: lap(points: points, lengthMeters: 0), radiusMeters: 0.6, camera: .side)
        XCTAssertTrue(drawing.segments.isEmpty)
        XCTAssertTrue(drawing.laneBehind.isEmpty)
        XCTAssertTrue(drawing.laneFront.isEmpty)
        XCTAssertTrue(drawing.markers.isEmpty)
    }

    func testNegativeOrNonFiniteRadiusYieldsAnEmptyDrawingWithoutCrashing() {
        let points = [point(t: 0, angle: 0, axial: 0), point(t: 1, angle: 1, axial: 1)]
        let negative = HandPathScene.build(lap: lap(points: points), radiusMeters: -1, camera: .side)
        XCTAssertTrue(negative.segments.isEmpty)
        let nan = HandPathScene.build(lap: lap(points: points), radiusMeters: .nan, camera: .side)
        XCTAssertTrue(nan.segments.isEmpty)
    }

    func testEveryLaneMarkIsClassifiedBehindOrFront() {
        let points = stride(from: 0, to: 2 * Double.pi, by: 0.4).map {
            point(t: Float($0), angle: Float($0), axial: Float($0) * 2)
        }
        let drawing = HandPathScene.build(lap: lap(points: points, lengthMeters: 12), radiusMeters: 0.6, camera: .above)
        XCTAssertFalse(drawing.laneBehind.isEmpty)
        XCTAssertFalse(drawing.laneFront.isEmpty)
        for marks in [drawing.laneBehind, drawing.laneFront] {
            for i in 0..<max(marks.count - 1, 0) {
                XCTAssertGreaterThanOrEqual(marks[i].depth, marks[i + 1].depth)
            }
        }
    }

    private func manyStrokeLap(strokeCount: Int = 12, lengthMeters: Double = 25) -> WorkoutHandPath.Lap {
        var points: [WorkoutHandPath.Point] = []
        for k in 0...(strokeCount * 4) {
            let frac = Float(k) / Float(strokeCount * 4)
            points.append(point(t: frac * 20, angle: frac * Float(strokeCount) * 2 * .pi, axial: frac * Float(lengthMeters)))
        }
        return lap(points: points, lengthMeters: lengthMeters, strokeCount: strokeCount)
    }

    func testBuildProducesExactlyOneStartAndOneEndMarker() {
        let drawing = HandPathScene.build(lap: manyStrokeLap(), radiusMeters: 0.6, camera: .default)
        XCTAssertEqual(drawing.markers.count, 2)
        XCTAssertEqual(drawing.markers.filter { $0.kind == .start }.count, 1)
        XCTAssertEqual(drawing.markers.filter { $0.kind == .end }.count, 1)
    }

    func testStartAndEndMarkersRemainScreenSeparatedLookingStraightDownTheLane() {
        let drawing = HandPathScene.build(lap: manyStrokeLap(strokeCount: 11), radiusMeters: 0.6, camera: .downLane)
        guard let start = drawing.markers.first(where: { $0.kind == .start }),
              let end = drawing.markers.first(where: { $0.kind == .end }) else {
            return XCTFail("expected both markers")
        }
        let dx = start.point.x - end.point.x
        let dy = start.point.y - end.point.y
        let screenDistance = (dx * dx + dy * dy).squareRoot()
        XCTAssertGreaterThan(screenDistance, 0.1, "start and end must not collapse to the same screen point")
    }

    func testStartAndEndMarkersRemainScreenSeparatedAcrossEveryCameraPreset() {
        for camera in [HandPathScene.Camera.side, .above, .downLane, .default] {
            let drawing = HandPathScene.build(lap: manyStrokeLap(strokeCount: 9), radiusMeters: 0.6, camera: camera)
            guard let start = drawing.markers.first(where: { $0.kind == .start }),
                  let end = drawing.markers.first(where: { $0.kind == .end }) else {
                return XCTFail("expected both markers for camera \(camera)")
            }
            let dx = start.point.x - end.point.x
            let dy = start.point.y - end.point.y
            let screenDistance = (dx * dx + dy * dy).squareRoot()
            XCTAssertGreaterThan(screenDistance, 0.1, "camera \(camera) collapsed start/end to the same screen point")
        }
    }

    private func segment(ax: Double, ay: Double, bx: Double, by: Double) -> HandPathScene.Segment {
        HandPathScene.Segment(a: HandPathScene.ProjectedPoint(x: ax, y: ay, depth: 0),
                               b: HandPathScene.ProjectedPoint(x: bx, y: by, depth: 0),
                               depth: 0, effort: 0.5, width: 1, opacity: 1)
    }

    func testAspectRatioOfAnEntirelyEmptyDrawingIsTheFallback() {
        let empty = HandPathScene.Drawing(segments: [], laneBehind: [], laneFront: [], markers: [])
        XCTAssertEqual(HandPathScene.aspectRatio(for: empty), HandPathScene.fallbackContentAspectRatio)
        XCTAssertNil(HandPathScene.boundingBox(drawing: empty))
    }

    func testAspectRatioClampsAVanishinglyNarrowDrawingToTheMinimum() {
        let drawing = HandPathScene.Drawing(segments: [segment(ax: 0, ay: -50, bx: 0.0001, by: 50)],
                                             laneBehind: [], laneFront: [], markers: [])
        let ratio = HandPathScene.aspectRatio(for: drawing)
        XCTAssertEqual(ratio, HandPathScene.minContentAspectRatio, accuracy: 0.0001)
    }

    func testAspectRatioClampsAVanishinglyFlatDrawingToTheMaximum() {
        let drawing = HandPathScene.Drawing(segments: [segment(ax: -50, ay: 0, bx: 50, by: 0.0001)],
                                             laneBehind: [], laneFront: [], markers: [])
        let ratio = HandPathScene.aspectRatio(for: drawing)
        XCTAssertEqual(ratio, HandPathScene.maxContentAspectRatio, accuracy: 0.0001)
    }

    func testAspectRatioOfAZeroSpanDrawingIsFiniteAndInRange() {
        let drawing = HandPathScene.Drawing(segments: [segment(ax: 3, ay: 3, bx: 3, by: 3)],
                                             laneBehind: [], laneFront: [], markers: [])
        let ratio = HandPathScene.aspectRatio(for: drawing)
        XCTAssertTrue(ratio.isFinite)
        XCTAssertGreaterThanOrEqual(ratio, HandPathScene.minContentAspectRatio)
        XCTAssertLessThanOrEqual(ratio, HandPathScene.maxContentAspectRatio)
    }

    func testAspectRatioStaysBoundedAcrossEveryCameraPreset() {
        let points = stride(from: Double(0), to: 4 * Double.pi, by: 0.3).map {
            point(t: Float($0), angle: Float($0), axial: Float($0))
        }
        let oneLap = lap(points: points, lengthMeters: 25)
        for camera in [HandPathScene.Camera.side, .above, .downLane, .default] {
            let drawing = HandPathScene.build(lap: oneLap, radiusMeters: 0.6, camera: camera)
            let ratio = HandPathScene.aspectRatio(for: drawing)
            XCTAssertTrue(ratio.isFinite)
            XCTAssertGreaterThanOrEqual(ratio, HandPathScene.minContentAspectRatio)
            XCTAssertLessThanOrEqual(ratio, HandPathScene.maxContentAspectRatio)
        }
    }
}

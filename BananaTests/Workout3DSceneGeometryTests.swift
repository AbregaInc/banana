import XCTest

final class Workout3DSceneGeometryTests: XCTestCase {

    func testZeroEulerRotationPreservesCoordinatesAndZeroAxisDepth() {
        let rotation = Workout3DSceneGeometry.EulerRotation(azimuth: 0, elevation: 0)
        let projected = rotation.project(x: 3.5, y: -2.25, z: 4.0)
        XCTAssertEqual(projected.x, 3.5, accuracy: 1e-9)
        XCTAssertEqual(projected.y, -2.25, accuracy: 1e-9)
        XCTAssertEqual(projected.depth, 4.0, accuracy: 1e-9)
        XCTAssertEqual(rotation.axisDepth(axial: 10), 0, accuracy: 1e-9)
    }

    func testNinetyDegreeAzimuthRotatesXIntoDepth() {
        let rotation = Workout3DSceneGeometry.EulerRotation(azimuth: .pi / 2, elevation: 0)
        let projected = rotation.project(x: 5, y: 1, z: 0)
        XCTAssertEqual(projected.x, 0, accuracy: 1e-9)
        XCTAssertEqual(projected.y, 1, accuracy: 1e-9)
        XCTAssertEqual(projected.depth, 5, accuracy: 1e-9)
        XCTAssertEqual(rotation.axisDepth(axial: 5), 5, accuracy: 1e-9)
    }

    func testNinetyDegreeElevationRotatesYIntoDepth() {
        let rotation = Workout3DSceneGeometry.EulerRotation(azimuth: 0, elevation: .pi / 2)
        let projected = rotation.project(x: 2, y: 3, z: 0)
        XCTAssertEqual(projected.x, 2, accuracy: 1e-9)
        XCTAssertEqual(projected.y, 0, accuracy: 1e-9)
        XCTAssertEqual(projected.depth, 3, accuracy: 1e-9)
        XCTAssertEqual(rotation.axisDepth(axial: 2), 0, accuracy: 1e-9)
    }

    func testAxisDepthMatchesProjectedAxisPointAcrossAngles() {
        for (azimuth, elevation) in [(0.35, 0.30), (0.55, 0.32), (-1.1, 0.75), (2.2, -0.9)] {
            let rotation = Workout3DSceneGeometry.EulerRotation(azimuth: azimuth, elevation: elevation)
            for axial in [-12.5, 0.0, 7.25, 25.0] {
                let axisPoint = rotation.project(x: axial, y: 0, z: 0)
                XCTAssertEqual(rotation.axisDepth(axial: axial), axisPoint.depth, accuracy: 1e-12)
            }
        }
    }

    func testClampedAspectRatioReturnsFallbackForNilBox() {
        let ratio = Workout3DSceneGeometry.clampedAspectRatio(box: nil, min: 0.6, max: 2.2, fallback: 1.2)
        XCTAssertEqual(ratio, 1.2, accuracy: 1e-12)
    }

    func testClampedAspectRatioReturnsExactRatioWhenInRange() {
        let box: Workout3DSceneGeometry.BoundingBox = (minX: -2, maxX: 4, minY: -1, maxY: 3)
        let ratio = Workout3DSceneGeometry.clampedAspectRatio(box: box, min: 0.6, max: 2.2, fallback: 1.2)
        XCTAssertEqual(ratio, 1.5, accuracy: 1e-12)
    }

    func testClampedAspectRatioClampsNarrowAndWideBoxes() {
        let narrow: Workout3DSceneGeometry.BoundingBox = (minX: 0, maxX: 0.0001, minY: -50, maxY: 50)
        XCTAssertEqual(
            Workout3DSceneGeometry.clampedAspectRatio(box: narrow, min: 0.8, max: 5.5, fallback: 2.2),
            0.8,
            accuracy: 1e-12
        )

        let wide: Workout3DSceneGeometry.BoundingBox = (minX: -50, maxX: 50, minY: 0, maxY: 0.0001)
        XCTAssertEqual(
            Workout3DSceneGeometry.clampedAspectRatio(box: wide, min: 0.8, max: 5.5, fallback: 2.2),
            5.5,
            accuracy: 1e-12
        )
    }

    func testClampedAspectRatioHandlesZeroSpanBoxWithFloor() {
        let pointBox: Workout3DSceneGeometry.BoundingBox = (minX: 4, maxX: 4, minY: -3, maxY: -3)
        let inRange = Workout3DSceneGeometry.clampedAspectRatio(box: pointBox, min: 0.6, max: 2.2, fallback: 1.2)
        XCTAssertTrue(inRange.isFinite)
        XCTAssertEqual(inRange, 1.0, accuracy: 1e-12)

        let clampedMin = Workout3DSceneGeometry.clampedAspectRatio(box: pointBox, min: 1.5, max: 3.0, fallback: 2.0)
        XCTAssertEqual(clampedMin, 1.5, accuracy: 1e-12)
    }
}

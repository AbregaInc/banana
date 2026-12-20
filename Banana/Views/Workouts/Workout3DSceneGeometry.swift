#if BANANA_MODULE_WORKOUTS
import Foundation

enum Workout3DSceneGeometry {
    typealias BoundingBox = (minX: Double, maxX: Double, minY: Double, maxY: Double)

    struct EulerRotation: Sendable {
        let cosAz: Double, sinAz: Double, cosEl: Double, sinEl: Double

        init(azimuth: Double, elevation: Double) {
            cosAz = cos(azimuth); sinAz = sin(azimuth)
            cosEl = cos(elevation); sinEl = sin(elevation)
        }

        func project(x: Double, y: Double, z: Double) -> (x: Double, y: Double, depth: Double) {
            let x1 = x * cosAz - z * sinAz
            let z1 = x * sinAz + z * cosAz
            return (x1, y * cosEl - z1 * sinEl, y * sinEl + z1 * cosEl)
        }

        func axisDepth(axial: Double) -> Double { axial * sinAz * cosEl }
    }

    static let minSpan = 0.001

    static func clampedAspectRatio(box: BoundingBox?, min minRatio: Double, max maxRatio: Double, fallback: Double) -> Double {
        guard let box else { return fallback }
        let spanX = max(box.maxX - box.minX, minSpan)
        let spanY = max(box.maxY - box.minY, minSpan)
        return min(max(spanX / spanY, minRatio), maxRatio)
    }
}
#endif

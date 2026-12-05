#if BANANA_MODULE_WORKOUTS
import Foundation

enum RotationVector {
    static func encode(x: Double, y: Double, z: Double, w: Double) -> (x: Double, y: Double, z: Double) {
        let clampedW = max(-1, min(1, w))
        let angle = 2 * acos(clampedW)
        let sinHalfAngle = (1 - clampedW * clampedW).squareRoot()
        guard sinHalfAngle > 1e-9 else { return (0, 0, 0) }
        let scale = angle / sinHalfAngle
        return (x * scale, y * scale, z * scale)
    }

    static func decode(x: Double, y: Double, z: Double) -> (x: Double, y: Double, z: Double, w: Double) {
        let angle = (x * x + y * y + z * z).squareRoot()
        guard angle > 1e-9 else { return (0, 0, 0, 1) }
        let halfAngle = angle / 2
        let scale = sin(halfAngle) / angle
        return (x * scale, y * scale, z * scale, cos(halfAngle))
    }
}
#endif

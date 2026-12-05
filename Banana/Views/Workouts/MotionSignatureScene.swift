#if BANANA_MODULE_WORKOUTS
import Foundation

enum MotionSignatureScene {

    struct Camera: Sendable, Equatable {
        var azimuth: Double
        var elevation: Double

        static let `default` = Camera(azimuth: 0.55, elevation: 0.32)
    }

    struct Point: Sendable, Equatable {
        var x: Float
        var y: Float
        var z: Float
        var phase: Int
        var dim: Bool
    }

    struct ProjectedPoint: Sendable, Equatable {
        var x: Double
        var y: Double
        var depth: Double
        var phase: Int
        var dim: Bool
        var falloff: Double
    }

    struct Drawing: Sendable {
        var points: [ProjectedPoint]
    }

    private static let nearFalloff = 1.0
    private static let farFalloff = 0.5

    static func build(points: [Point], camera: Camera) -> Drawing {
        guard !points.isEmpty else { return Drawing(points: []) }
        let rotation = Rotation(camera: camera)

        var projected: [(point: ProjectedPoint, depth: Double)] = points.map { p in
            let r = rotation.project(x: Double(p.x), y: Double(p.y), z: Double(p.z))
            return (ProjectedPoint(x: r.x, y: r.y, depth: r.depth, phase: p.phase, dim: p.dim, falloff: 0), r.depth)
        }

        let depths = projected.map(\.depth)
        let minDepth = depths.min() ?? 0
        let maxDepth = depths.max() ?? 0
        let span = maxDepth - minDepth
        for i in projected.indices {
            let normalized = span > 1e-9 ? (projected[i].depth - minDepth) / span : 0.5
            projected[i].point.falloff = nearFalloff + (farFalloff - nearFalloff) * normalized
        }

        let sorted = projected.map(\.point).sorted { $0.depth > $1.depth }
        return Drawing(points: sorted)
    }

    static func boundingBox(drawing: Drawing) -> (minX: Double, maxX: Double, minY: Double, maxY: Double)? {
        guard !drawing.points.isEmpty else { return nil }
        var minX = Double.infinity, maxX = -Double.infinity
        var minY = Double.infinity, maxY = -Double.infinity
        for p in drawing.points {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return (minX, maxX, minY, maxY)
    }

    static let minContentAspectRatio = 0.6
    static let maxContentAspectRatio = 2.2
    static let fallbackContentAspectRatio = 1.2

    static func aspectRatio(for drawing: Drawing) -> Double {
        guard let box = boundingBox(drawing: drawing) else { return fallbackContentAspectRatio }
        let spanX = max(box.maxX - box.minX, 0.001)
        let spanY = max(box.maxY - box.minY, 0.001)
        return min(max(spanX / spanY, minContentAspectRatio), maxContentAspectRatio)
    }

    private struct Rotation {
        let cosAz: Double, sinAz: Double, cosEl: Double, sinEl: Double

        init(camera: Camera) {
            cosAz = cos(camera.azimuth); sinAz = sin(camera.azimuth)
            cosEl = cos(camera.elevation); sinEl = sin(camera.elevation)
        }

        func project(x: Double, y: Double, z: Double) -> (x: Double, y: Double, depth: Double) {
            let x1 = x * cosAz - z * sinAz
            let z1 = x * sinAz + z * cosAz
            let y1 = y
            let y2 = y1 * cosEl - z1 * sinEl
            let z2 = y1 * sinEl + z1 * cosEl
            return (x1, y2, z2)
        }
    }
}
#endif

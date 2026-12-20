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
        let rotation = Workout3DSceneGeometry.EulerRotation(azimuth: camera.azimuth, elevation: camera.elevation)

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
        Workout3DSceneGeometry.clampedAspectRatio(box: boundingBox(drawing: drawing), min: minContentAspectRatio,
                                                  max: maxContentAspectRatio, fallback: fallbackContentAspectRatio)
    }
}
#endif

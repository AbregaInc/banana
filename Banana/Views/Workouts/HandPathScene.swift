#if BANANA_MODULE_WORKOUTS
import Foundation

enum HandPathScene {

    struct Camera: Sendable, Equatable {
        var azimuth: Double
        var elevation: Double
        var zoom: Double
        var radiusExaggeration: Double

        static let side = Camera(azimuth: 0, elevation: 0, zoom: 1, radiusExaggeration: 4)
        static let above = Camera(azimuth: 0, elevation: .pi / 2, zoom: 1, radiusExaggeration: 4)
        static let downLane = Camera(azimuth: .pi / 2, elevation: 0, zoom: 1, radiusExaggeration: 4)

        static let `default` = Camera(azimuth: 0.35, elevation: 0.30, zoom: 1, radiusExaggeration: 4)
    }

    struct ProjectedPoint: Sendable, Equatable {
        var x: Double
        var y: Double
        var depth: Double
    }

    struct Segment: Sendable, Equatable {
        var a: ProjectedPoint
        var b: ProjectedPoint
        var depth: Double
        var effort: Float
        var width: Double
        var opacity: Double
    }

    struct LaneMark: Sendable, Equatable {
        enum Kind: Sendable, Equatable { case ring, wallMarker, silhouette }
        var a: ProjectedPoint
        var b: ProjectedPoint
        var depth: Double
        var kind: Kind
        var isBehindAxis: Bool
    }

    struct CapMarker: Sendable, Equatable {
        enum Kind: Sendable, Equatable { case start, end }
        var point: ProjectedPoint
        var kind: Kind
    }

    struct Drawing: Sendable {
        var segments: [Segment]
        var laneBehind: [LaneMark]
        var laneFront: [LaneMark]
        var markers: [CapMarker]
    }

    private static let ringPointsPerTurn = 24
    private static let intervalRingCount = 6
    private static let tubeWidthFraction = 0.32
    private static let nearWidthScale = 1.15
    private static let farWidthScale = 0.55
    private static let nearOpacityScale = 1.0
    private static let farOpacityScale = 0.45

    static func project(_ point: WorkoutHandPath.Point, radiusMeters: Double, camera: Camera) -> ProjectedPoint {
        let displayRadius = radiusMeters * max(camera.radiusExaggeration, 0)
        return Rotation(camera: camera).project(axial: Double(point.axial), angle: Double(point.angle), radius: displayRadius)
    }

    private static let startMarkerAngle: Double = 0
    private static let endMarkerAngle: Double = .pi

    static func build(lap: WorkoutHandPath.Lap, radiusMeters: Double, camera: Camera) -> Drawing {
        guard lap.lengthMeters > 0, radiusMeters.isFinite, radiusMeters >= 0 else {
            return Drawing(segments: [], laneBehind: [], laneFront: [], markers: [])
        }
        let displayRadius = radiusMeters * max(camera.radiusExaggeration, 0)
        let rotation = Rotation(camera: camera)

        let segments = tubeSegments(points: lap.points, radius: displayRadius, rotation: rotation)

        var behind: [LaneMark] = []
        var front: [LaneMark] = []
        func file(_ marks: [LaneMark]) {
            for mark in marks {
                if mark.isBehindAxis { behind.append(mark) } else { front.append(mark) }
            }
        }
        file(ring(axial: 0, radius: displayRadius, rotation: rotation, kind: .wallMarker))
        file(ring(axial: lap.lengthMeters, radius: displayRadius, rotation: rotation, kind: .wallMarker))
        if intervalRingCount > 0 {
            let step = lap.lengthMeters / Double(intervalRingCount + 1)
            for i in 1...intervalRingCount {
                file(ring(axial: step * Double(i), radius: displayRadius, rotation: rotation, kind: .ring))
            }
        }
        file(silhouetteLines(length: lap.lengthMeters, radius: displayRadius, rotation: rotation, camera: camera))

        behind.sort { $0.depth > $1.depth }
        front.sort { $0.depth > $1.depth }

        let markers = [
            CapMarker(point: rotation.project(axial: 0, angle: startMarkerAngle, radius: displayRadius), kind: .start),
            CapMarker(point: rotation.project(axial: lap.lengthMeters, angle: endMarkerAngle, radius: displayRadius), kind: .end),
        ]

        return Drawing(segments: segments, laneBehind: behind, laneFront: front, markers: markers)
    }

    static func boundingBox(drawing: Drawing) -> (minX: Double, maxX: Double, minY: Double, maxY: Double)? {
        var minX = Double.infinity, maxX = -Double.infinity
        var minY = Double.infinity, maxY = -Double.infinity
        func consider(_ p: ProjectedPoint) {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        for segment in drawing.segments { consider(segment.a); consider(segment.b) }
        for mark in drawing.laneBehind { consider(mark.a); consider(mark.b) }
        for mark in drawing.laneFront { consider(mark.a); consider(mark.b) }
        for marker in drawing.markers { consider(marker.point) }
        guard minX.isFinite, minY.isFinite else { return nil }
        return (minX, maxX, minY, maxY)
    }

    static let minContentAspectRatio = 0.8
    static let maxContentAspectRatio = 5.5
    static let fallbackContentAspectRatio = 2.2

    static func aspectRatio(for drawing: Drawing) -> Double {
        guard let box = boundingBox(drawing: drawing) else { return fallbackContentAspectRatio }
        let spanX = max(box.maxX - box.minX, 0.001)
        let spanY = max(box.maxY - box.minY, 0.001)
        return min(max(spanX / spanY, minContentAspectRatio), maxContentAspectRatio)
    }

    private static func tubeSegments(points: [WorkoutHandPath.Point], radius: Double, rotation: Rotation) -> [Segment] {
        guard points.count > 1 else { return [] }
        let projected = points.map { (point: rotation.project(axial: Double($0.axial), angle: Double($0.angle), radius: radius), effort: $0.effort) }
        let depths = projected.map { $0.point.depth }
        let minDepth = depths.min() ?? 0
        let maxDepth = depths.max() ?? 0
        let depthSpan = maxDepth - minDepth

        var segments: [Segment] = []
        segments.reserveCapacity(projected.count - 1)
        for i in 0..<(projected.count - 1) {
            let a = projected[i]
            let b = projected[i + 1]
            let midDepth = (a.point.depth + b.point.depth) / 2
            let normalized = depthSpan > 1e-9 ? (midDepth - minDepth) / depthSpan : 0.5
            let widthScale = nearWidthScale + (farWidthScale - nearWidthScale) * normalized
            let width = max(radius * tubeWidthFraction * widthScale, 0)
            let opacity = min(max(nearOpacityScale + (farOpacityScale - nearOpacityScale) * normalized, 0), 1)
            let effort = (a.effort + b.effort) / 2
            segments.append(Segment(a: a.point, b: b.point, depth: midDepth, effort: effort, width: width, opacity: opacity))
        }
        segments.sort { $0.depth > $1.depth }
        return segments
    }

    private static func ringMark(axial: Double, angleA: Double, angleB: Double, radius: Double,
                                  rotation: Rotation, kind: LaneMark.Kind) -> LaneMark {
        let a = rotation.project(axial: axial, angle: angleA, radius: radius)
        let b = rotation.project(axial: axial, angle: angleB, radius: radius)
        let depth = (a.depth + b.depth) / 2
        let axisDepth = rotation.axisDepth(axial: axial)
        return LaneMark(a: a, b: b, depth: depth, kind: kind, isBehindAxis: depth > axisDepth)
    }

    private static func ring(axial: Double, radius: Double, rotation: Rotation, kind: LaneMark.Kind) -> [LaneMark] {
        guard radius > 0 else { return [] }
        let n = ringPointsPerTurn
        var marks: [LaneMark] = []
        marks.reserveCapacity(n)
        for k in 0..<n {
            let angleA = 2 * Double.pi * Double(k) / Double(n)
            let angleB = 2 * Double.pi * Double(k + 1) / Double(n)
            marks.append(ringMark(axial: axial, angleA: angleA, angleB: angleB, radius: radius, rotation: rotation, kind: kind))
        }
        return marks
    }

    private static func silhouetteLines(length: Double, radius: Double, rotation: Rotation, camera: Camera) -> [LaneMark] {
        guard radius > 0, length > 0 else { return [] }
        let c = sin(camera.elevation)
        let d = cos(camera.azimuth) * cos(camera.elevation)
        guard c != 0 || d != 0 else { return [] }
        let angle1 = atan2(d, c)
        let angle2 = angle1 + .pi
        return [angle1, angle2].map { angle in
            let a = rotation.project(axial: 0, angle: angle, radius: radius)
            let b = rotation.project(axial: length, angle: angle, radius: radius)
            let depth = (a.depth + b.depth) / 2
            return LaneMark(a: a, b: b, depth: depth, kind: .silhouette, isBehindAxis: a.depth > 0)
        }
    }

    private struct Rotation {
        let cosAz: Double
        let sinAz: Double
        let cosEl: Double
        let sinEl: Double

        init(camera: Camera) {
            cosAz = cos(camera.azimuth)
            sinAz = sin(camera.azimuth)
            cosEl = cos(camera.elevation)
            sinEl = sin(camera.elevation)
        }

        func project(axial: Double, angle: Double, radius: Double) -> ProjectedPoint {
            let y = radius * cos(angle)
            let z = radius * sin(angle)
            let x1 = axial * cosAz - z * sinAz
            let z1 = axial * sinAz + z * cosAz
            let y1 = y
            let y2 = y1 * cosEl - z1 * sinEl
            let z2 = y1 * sinEl + z1 * cosEl
            return ProjectedPoint(x: x1, y: y2, depth: z2)
        }

        func axisDepth(axial: Double) -> Double {
            axial * sinAz * cosEl
        }
    }
}
#endif

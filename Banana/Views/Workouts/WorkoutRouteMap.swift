#if BANANA_MODULE_WORKOUTS
import SwiftUI
import MapKit

struct FullRateRoutePayload: Sendable {
    struct Point: Sendable {
        var t: TimeInterval
        var coordinate: (lat: Double, lon: Double)
    }

    var points: [Point]
    var speedByT: [WorkoutMetricPoint]
    var heartRateByT: [HRPoint]
}

extension FullRateRoutePayload {
    static func build(from samples: [FitnessSample]) -> FullRateRoutePayload {
        var points: [FullRateRoutePayload.Point] = []
        var speedByT: [WorkoutMetricPoint] = []
        var heartRateByT: [HRPoint] = []
        points.reserveCapacity(samples.count)

        for sample in samples {
            switch sample.kind {
            case .location:
                guard let lon = sample.v2 else { continue }
                points.append(.init(t: sample.t, coordinate: (lat: sample.v1, lon: lon)))
            case .speed:
                speedByT.append(.init(t: sample.t, value: sample.v1))
            case .heartRate:
                heartRateByT.append(.init(t: sample.t, bpm: sample.v1))
            default:
                break
            }
        }

        points.sort { $0.t < $1.t }
        speedByT.sort { $0.t < $1.t }
        heartRateByT.sort { $0.t < $1.t }
        return FullRateRoutePayload(points: points, speedByT: speedByT, heartRateByT: heartRateByT)
    }
}

enum RouteColorMode {
    case speed
    case heartRate
}

struct WorkoutRouteMap: View {
    let workout: FitnessSessionSummary
    let fullRate: FullRateRoutePayload?
    @Binding var cursorT: TimeInterval?
    var colorBy: RouteColorMode = .speed

    static func hasContent(for workout: FitnessSessionSummary, fullRate: FullRateRoutePayload?) -> Bool {
        if let fullRate, fullRate.points.count > 1 { return true }
        if workout.route.count > 1 { return true }
        return WorkoutActivityKind(activity: workout.activity).routeIsExpected
    }

    private var activityKind: WorkoutActivityKind { WorkoutActivityKind(activity: workout.activity) }

    static func place(for workout: FitnessSessionSummary, fullRate: FullRateRoutePayload?) -> RoutePoint? {
        let track = workout.route.count > 1 ? workout.route
            : (fullRate?.points ?? []).map { RoutePoint(lat: $0.coordinate.lat, lon: $0.coordinate.lon) }
        return track.isOnePlace ? track.center : nil
    }

    @ViewBuilder
    var body: some View {
        if let place = Self.place(for: workout, fullRate: fullRate) {
            WorkoutPlaceMap(center: place, activity: workout.activity)
        } else if let fullRate, fullRate.points.count > 1 {
            fullRateSection(fullRate)
        } else if workout.route.count > 1 {
            coarseSection
        } else if activityKind.routeIsExpected {
            WorkoutSectionNote(text: "Indoor workout — no GPS recorded.")
        }
    }

    private func fullRateSection(_ payload: FullRateRoutePayload) -> some View {
        fullRateMap(payload)
            .frame(height: 340)
            .clipShape(RoundedRectangle(cornerRadius: WorkoutMetrics.cardRadius, style: .continuous))
    }

    private func fullRateMap(_ payload: FullRateRoutePayload) -> some View {
        let segments = colorSegments(payload)
        return Map(initialPosition: .automatic) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                MapPolyline(coordinates: segment.coordinates)
                    .stroke(WorkoutPalette.routeGradient[segment.bucket],
                            style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            if let start = payload.points.first {
                Marker("Start", systemImage: "flag.fill", coordinate: coordinate(start)).tint(DS.Palette.success)
            }
            if let finish = payload.points.last {
                Marker("Finish", systemImage: "flag.checkered", coordinate: coordinate(finish)).tint(DS.Palette.danger)
            }
            if let cursorT, let nearest = Self.nearestPoint(to: cursorT, in: payload.points) {
                Marker("Now", systemImage: "circle.fill", coordinate: coordinate(nearest)).tint(WorkoutPalette.accent)
            }
        }
        .mapStyle(.hybrid(elevation: .realistic))
        #if os(macOS)
        .mapControls {
            MapPitchSlider()
            MapZoomStepper()
        }
        #endif
    }

    private static let maxPolylineVertices = 400

    private func bucketedCoordinates(_ payload: FullRateRoutePayload) -> [(coordinate: CLLocationCoordinate2D, bucket: Int)] {
        let step = max(1, payload.points.count / Self.maxPolylineVertices)
        let sampled = payload.points.enumerated().compactMap { i, point in i % step == 0 ? point : nil }
        guard !sampled.isEmpty else { return [] }

        let values: [Double] = sampled.map { point in
            switch colorBy {
            case .speed: return Self.nearestSpeed(at: point.t, in: payload.speedByT) ?? 0
            case .heartRate: return Self.nearestHeartRate(at: point.t, in: payload.heartRateByT) ?? 0
            }
        }
        let lo = values.min() ?? 0
        let hi = max(values.max() ?? 0, lo + 0.0001)
        let range = lo...hi

        return zip(sampled, values).map { point, value in
            (coordinate(point), Self.colorBucket(value, range: range))
        }
    }

    private func colorSegments(_ payload: FullRateRoutePayload) -> [(bucket: Int, coordinates: [CLLocationCoordinate2D])] {
        var segments: [(bucket: Int, coordinates: [CLLocationCoordinate2D])] = []
        for (coord, bucket) in bucketedCoordinates(payload) {
            if let last = segments.indices.last, segments[last].bucket == bucket {
                segments[last].coordinates.append(coord)
            } else {
                var coords: [CLLocationCoordinate2D] = []
                if let prev = segments.last?.coordinates.last { coords.append(prev) }
                coords.append(coord)
                segments.append((bucket, coords))
            }
        }
        return segments
    }

    private static func colorBucket(_ value: Double, range: ClosedRange<Double>) -> Int {
        let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
        return min(4, max(0, Int((fraction * 5).rounded(.down))))
    }

    private func coordinate(_ point: FullRateRoutePayload.Point) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: point.coordinate.lat, longitude: point.coordinate.lon)
    }

    private static func nearestPoint(to t: TimeInterval, in points: [FullRateRoutePayload.Point]) -> FullRateRoutePayload.Point? {
        guard !points.isEmpty else { return nil }
        var lo = 0, hi = points.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].t < t { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(points[lo - 1].t - t) < abs(points[lo].t - t) { return points[lo - 1] }
        return points[lo]
    }

    private static func nearestSpeed(at t: TimeInterval, in series: [WorkoutMetricPoint]) -> Double? {
        guard !series.isEmpty else { return nil }
        var lo = 0, hi = series.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if series[mid].t < t { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(series[lo - 1].t - t) < abs(series[lo].t - t) { return series[lo - 1].value }
        return series[lo].value
    }

    private static func nearestHeartRate(at t: TimeInterval, in series: [HRPoint]) -> Double? {
        guard !series.isEmpty else { return nil }
        var lo = 0, hi = series.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if series[mid].t < t { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(series[lo - 1].t - t) < abs(series[lo].t - t) { return series[lo - 1].bpm }
        return series[lo].bpm
    }

    private var coarseSection: some View {
        coarseMap
            .frame(height: 340)
            .clipShape(RoundedRectangle(cornerRadius: WorkoutMetrics.cardRadius, style: .continuous))
    }

    private var coarseMap: some View {
        Map(initialPosition: .automatic) {
            MapPolyline(coordinates: coarseCoordinates)
                .stroke(WorkoutPalette.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            if let start = coarseCoordinates.first {
                Marker("Start", systemImage: "flag.fill", coordinate: start).tint(DS.Palette.success)
            }
            if let finish = coarseCoordinates.last {
                Marker("Finish", systemImage: "flag.checkered", coordinate: finish).tint(DS.Palette.danger)
            }
        }
        .mapStyle(.standard(elevation: .realistic))
    }

    private var coarseCoordinates: [CLLocationCoordinate2D] {
        workout.route.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
    }
}

struct WorkoutPlaceMap: View {
    let center: RoutePoint
    let activity: String
    var height: CGFloat = 180

    var body: some View {
        let coordinate = CLLocationCoordinate2D(latitude: center.lat, longitude: center.lon)
        Map(initialPosition: .camera(MapCamera(centerCoordinate: coordinate, distance: 1_200)), interactionModes: []) {
            Annotation("", coordinate: coordinate) {
                Circle()
                    .fill(WorkoutPalette.accent)
                    .frame(width: 14, height: 14)
                    .overlay { Circle().stroke(.white, lineWidth: 3) }
                    .shadow(radius: 2)
            }
        }
        .mapControlVisibility(.hidden)
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: WorkoutMetrics.cardRadius, style: .continuous))
        .accessibilityLabel("Where this \(activity.lowercased()) was")
    }
}

private extension FitnessSessionSummary {
    static func previewSummary(activity: String, withRoute: Bool) -> FitnessSessionSummary {
        var samples: [FitnessSample] = []
        if withRoute {
            for i in 0..<40 {
                let t = Double(i) / 40 * 2 * .pi
                samples.append(FitnessSample(t: Double(i) * 5, kind: .location,
                                              v1: 37.8199 + 0.01 * cos(t), v2: -122.4783 + 0.01 * sin(t), v3: 3.0))
            }
        }
        let session = FitnessSession(id: UUID(), start: Date().addingTimeInterval(-1_800), end: Date(),
                                      activity: activity, avgHeartRate: nil, totalEnergy: nil,
                                      totalDistance: nil, samples: samples)
        return FitnessSessionSummary(session: session)
    }
}

private extension FullRateRoutePayload {
    static func previewFullRatePayload() -> FullRateRoutePayload {
        let points: [FullRateRoutePayload.Point] = (0..<160).map { i in
            let t = Double(i) / 160 * 2 * .pi
            return .init(t: Double(i) * 2, coordinate: (lat: 37.8199 + 0.01 * cos(t), lon: -122.4783 + 0.01 * sin(t)))
        }
        let speed = points.map { WorkoutMetricPoint(t: $0.t, value: 2.5 + 1.5 * sin($0.t / 20)) }
        let hr = points.map { HRPoint(t: $0.t, bpm: 130 + 25 * sin($0.t / 15)) }
        return FullRateRoutePayload(points: points, speedByT: speed, heartRateByT: hr)
    }
}

#Preview("Coarse route") {
    WorkoutRouteMap(workout: .previewSummary(activity: "Cycling", withRoute: true),
                     fullRate: nil, cursorT: .constant(nil))
        .frame(width: 520, height: 380)
}

#Preview("Full-rate replay (stubbed)") {
    WorkoutRouteMap(workout: .previewSummary(activity: "Running", withRoute: true),
                     fullRate: .previewFullRatePayload(), cursorT: .constant(160))
        .frame(width: 520, height: 380)
}

#Preview("Indoor — GPS expected but missing") {
    WorkoutRouteMap(workout: .previewSummary(activity: "Running", withRoute: false),
                     fullRate: nil, cursorT: .constant(nil))
        .frame(width: 520, height: 120)
        .background(previewWindowBackground)
}

#Preview("Strength — no route section at all") {
    WorkoutRouteMap(workout: .previewSummary(activity: "Strength Training", withRoute: false),
                     fullRate: nil, cursorT: .constant(nil))
        .frame(width: 520, height: 120)
        .background(previewWindowBackground)
}

private var previewWindowBackground: Color {
    #if os(macOS)
    Color(nsColor: .windowBackgroundColor)
    #else
    Color(uiColor: .systemBackground)
    #endif
}
#endif

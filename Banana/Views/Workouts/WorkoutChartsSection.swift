#if BANANA_MODULE_WORKOUTS
import SwiftUI
import Charts

struct WorkoutChartsSection: View {
    let workout: FitnessSessionSummary
    @Binding var cursorT: TimeInterval?

    @EnvironmentObject private var settings: AppSettings

    private var activityKind: WorkoutActivityKind { WorkoutActivityKind(activity: workout.activity) }

    private var xDomain: ClosedRange<Double> {
        let minutes = workout.duration / 60
        return 0...(minutes > 0 ? minutes : 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkoutMetrics.sectionSpacing) {
            if workout.heartRateSeries.count > 1 { heartRateChart }
            if workout.heartRateSeries.count > 10 { HeartRateZonesCard(workout: workout) }
            if workout.speedSeries.count > 1, !workout.stayedInOnePlace { speedChart }
            if workout.elevationSeries.count > 1, !workout.stayedInOnePlace { elevationChart }
            if activityKind == .cycling, workout.cadenceSeries.count > 1 { cadenceChart }
            if [.running, .walking].contains(activityKind), workout.derivedCadenceSeries.count > 1 { derivedCadenceChart }
            if workout.powerSeries.count > 1 { powerChart }
            if hasRunningDynamics { runningDynamicsSection }
            if strokeRatePoints.count > 1 { strokeRateChart }
        }
    }

    private var heartRateChart: some View {
        let points = workout.heartRateSeries.map { WorkoutMetricPoint(t: $0.t, value: $0.bpm) }
        return WorkoutChartFrame(title: "Heart rate", unit: "bpm",
                                  average: workout.avgHeartRate,
                                  maximum: workout.heartRateSeries.map(\.bpm).max(),
                                  cursorT: $cursorT) { cursor in
            lineChart(points, seriesName: "Heart rate", unit: "bpm", color: WorkoutPalette.heartRate, cursor: cursor)
        }
    }

    private var speedChart: some View {
        let points = workout.speedSeries.map { WorkoutMetricPoint(t: $0.t, value: speedValue($0.metersPerSecond)) }
        let unit = settings.distanceUnit == .miles ? "mph" : "km/h"
        return WorkoutChartFrame(title: "Speed", unit: unit,
                                  average: workout.insights?.averageSpeed.map(speedValue),
                                  maximum: workout.insights?.maxSpeed.map(speedValue),
                                  formatValue: { String(format: "%.1f", $0) },
                                  cursorT: $cursorT) { cursor in
            lineChart(points, seriesName: "Speed", unit: unit, color: WorkoutPalette.speed, cursor: cursor)
        }
    }

    private func speedValue(_ metersPerSecond: Double) -> Double {
        metersPerSecond * (settings.distanceUnit == .miles ? 2.236936 : 3.6)
    }

    private var elevationChart: some View {
        WorkoutChartFrame(title: "Elevation", unit: "m",
                           maximum: workout.elevationSeries.map(\.value).max(),
                           cursorT: $cursorT) { cursor in
            VStack(alignment: .leading, spacing: 4) {
                if let caption = elevationCaption {
                    Text(caption).font(.caption2).foregroundStyle(.secondary)
                }
                lineChart(workout.elevationSeries, seriesName: "Elevation", unit: "m", color: WorkoutPalette.elevation, cursor: cursor)
            }
        }
    }

    private var elevationCaption: String? {
        guard let insights = workout.insights else { return nil }
        var parts: [String] = []
        if let gain = insights.elevationGain { parts.append("+\(Int(gain.rounded())) m gain") }
        if let loss = insights.elevationLoss { parts.append("−\(Int(loss.rounded())) m loss") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var cadenceChart: some View {
        WorkoutChartFrame(title: "Cadence", unit: "rpm",
                           average: workout.insights?.averageCadence,
                           maximum: workout.cadenceSeries.map(\.value).max(),
                           cursorT: $cursorT) { cursor in
            lineChart(workout.cadenceSeries, seriesName: "Cadence", unit: "rpm", color: WorkoutPalette.cadence, cursor: cursor)
        }
    }

    private var derivedCadenceChart: some View {
        WorkoutChartFrame(title: "Cadence", unit: "spm",
                           maximum: workout.derivedCadenceSeries.map(\.value).max(),
                           cursorT: $cursorT) { cursor in
            lineChart(workout.derivedCadenceSeries, seriesName: "Cadence", unit: "spm",
                      color: WorkoutPalette.derivedCadence, cursor: cursor)
        }
    }

    private var powerChart: some View {
        WorkoutChartFrame(title: "Power", unit: "watts",
                           average: workout.insights?.averagePower,
                           maximum: workout.powerSeries.map(\.value).max(),
                           cursorT: $cursorT) { cursor in
            lineChart(workout.powerSeries, seriesName: "Power", unit: "watts", color: WorkoutPalette.power, cursor: cursor)
        }
    }

    private var hasRunningDynamics: Bool {
        workout.strideLengthSeries.count > 1 || workout.verticalOscillationSeries.count > 1 || workout.groundContactSeries.count > 1
    }

    private var runningDynamicsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            WorkoutSectionLabel(title: "Running dynamics")
            HStack(alignment: .top, spacing: 12) {
                if workout.strideLengthSeries.count > 1 {
                    strideLengthChart.frame(maxWidth: .infinity)
                }
                if workout.verticalOscillationSeries.count > 1 {
                    verticalOscillationChart.frame(maxWidth: .infinity)
                }
                if workout.groundContactSeries.count > 1 {
                    groundContactChart.frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var strideLengthChart: some View {
        let points = workout.strideLengthSeries.map { WorkoutMetricPoint(t: $0.t, value: $0.value * 100) }
        return WorkoutChartFrame(title: "Stride length", unit: "cm",
                                  maximum: points.map(\.value).max(),
                                  cursorT: $cursorT) { cursor in
            lineChart(points, seriesName: "Stride length", unit: "cm", color: WorkoutPalette.strideLength, cursor: cursor)
        }
    }

    private var verticalOscillationChart: some View {
        let points = workout.verticalOscillationSeries.map { WorkoutMetricPoint(t: $0.t, value: $0.value * 100) }
        return WorkoutChartFrame(title: "Vertical oscillation", unit: "cm",
                                  maximum: points.map(\.value).max(),
                                  cursorT: $cursorT) { cursor in
            lineChart(points, seriesName: "Vertical oscillation", unit: "cm", color: WorkoutPalette.verticalOscillation, cursor: cursor)
        }
    }

    private var groundContactChart: some View {
        let points = workout.groundContactSeries.map { WorkoutMetricPoint(t: $0.t, value: $0.value * 1_000) }
        return WorkoutChartFrame(title: "Ground contact", unit: "ms",
                                  maximum: points.map(\.value).max(),
                                  cursorT: $cursorT) { cursor in
            lineChart(points, seriesName: "Ground contact", unit: "ms", color: WorkoutPalette.groundContact, cursor: cursor)
        }
    }

    private func strokeRateSeries(_ cumulative: [WorkoutMetricPoint]) -> [WorkoutMetricPoint] {
        let sorted = cumulative.sorted { $0.t < $1.t }
        return zip(sorted, sorted.dropFirst()).compactMap { a, b in
            let dt = b.t - a.t
            guard dt > 0, b.value >= a.value else { return nil }
            return WorkoutMetricPoint(t: b.t, value: (b.value - a.value) / dt * 60)
        }
    }

    private var strokeRatePoints: [WorkoutMetricPoint] { strokeRateSeries(workout.strokeSeries) }

    private var strokeRateChart: some View {
        WorkoutChartFrame(title: "Stroke rate", unit: "strokes/min",
                           maximum: strokeRatePoints.map(\.value).max(),
                           cursorT: $cursorT) { cursor in
            lineChart(strokeRatePoints, seriesName: "Stroke rate", unit: "strokes/min", color: WorkoutPalette.strokeRate, cursor: cursor)
        }
    }

    private func lineChart(_ points: [WorkoutMetricPoint], seriesName: String, unit: String, color: Color,
                            cursor: Binding<TimeInterval?>) -> some View {
        Chart {
            ForEach(points, id: \.t) { point in
                LineMark(x: .value("Time", point.t / 60), y: .value(seriesName, point.value))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(color)
            }
            if let t = cursor.wrappedValue {
                RuleMark(x: .value("Cursor", t / 60))
                    .foregroundStyle(Color.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .chartXScale(domain: xDomain)
        .chartPlotStyle { plot in plot.clipped() }
        .chartXAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    if let m = value.as(Double.self) { Text(DS.duration(minutes: m)) }
                }
            }
        }
        .chartOverlay { proxy in scrubOverlay(proxy, cursor: cursor) }
    }

    private func scrubOverlay(_ proxy: ChartProxy, cursor: Binding<TimeInterval?>) -> some View {
        ChartScrubOverlay(proxy: proxy, cursor: cursor)
    }
}

private struct ChartScrubOverlay: View {
    let proxy: ChartProxy
    @Binding var cursor: TimeInterval?

    var body: some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onTapGesture { location in
                    guard let plotFrame = proxy.plotFrame else { return }
                    let origin = geometry[plotFrame].origin
                    guard let minute: Double = proxy.value(atX: location.x - origin.x) else { return }
                    cursor = max(0, minute) * 60
                }
        }
    }
}

private struct HeartRateZonesCard: View {
    let workout: FitnessSessionSummary
    @State private var recentMax: Double?

    var body: some View {
        let ceiling = recentMax ?? HeartRateZones.estimatedMax(peaks: workout.heartRateSeries.map(\.bpm))
        let totals = HeartRateZones.timeInZones(workout.heartRateSeries, max: ceiling)
        let total = max(1, totals.reduce(0, +))
        let ranges = HeartRateZones.ranges(max: ceiling)
        let top = totals.enumerated().max { $0.element < $1.element }?.offset ?? 0

        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .firstTextBaseline) {
                WorkoutSectionLabel(title: "Heart-rate zones")
                Spacer(minLength: DS.Space.s)
                Text("Most time in \(HeartRateZones.names[top])")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            ForEach(0..<totals.count, id: \.self) { index in
                HStack(spacing: DS.Space.s) {
                    Text(HeartRateZones.names[index])
                        .font(.caption)
                        .frame(width: 74, alignment: .leading)
                    Text(rangeText(ranges[index]))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 62, alignment: .leading)
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(DS.Tint.subtle))
                            Capsule().fill(DS.Palette.zones[index])
                                .frame(width: max(totals[index] > 0 ? 4 : 0, proxy.size.width * totals[index] / total))
                        }
                    }
                    .frame(height: 8)
                    Text(WorkoutComparisons.durationText(totals[index]))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                }
                .opacity(totals[index] > 0 ? 1 : DS.Tint.strong)
            }
        }
        .padding(WorkoutMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
        .task(id: workout.id) {
            let cutoff = Date().addingTimeInterval(-182 * 86_400)
            let peaks = FitnessStore.shared.summaries
                .filter { $0.start > cutoff }
                .compactMap { $0.heartRateSeries.map(\.bpm).max() }
            recentMax = HeartRateZones.estimatedMax(peaks: peaks + workout.heartRateSeries.map(\.bpm))
        }
    }

    private func rangeText(_ range: (lower: Int, upper: Int?)) -> String {
        range.upper.map { "\(range.lower)\u{2013}\($0)" } ?? "\(range.lower)+"
    }
}
#endif

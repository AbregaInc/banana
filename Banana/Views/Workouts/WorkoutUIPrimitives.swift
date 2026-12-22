#if BANANA_MODULE_WORKOUTS
import SwiftUI

struct WorkoutMetricGrid<Content: View>: View {
    @ScaledMetric(relativeTo: .title2) private var metricWidth: CGFloat = 100
    @ViewBuilder let content: Content

    var body: some View {
        let columns = [GridItem(.adaptive(minimum: metricWidth), spacing: DS.Space.m, alignment: .topLeading)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: DS.Space.m) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WorkoutMetricTile: View {
    let value: String?
    let label: String
    var alignment: HorizontalAlignment = .trailing
    var size: StatValue.Size = .tile
    var footnote: String? = nil

    var body: some View {
        let parts: (value: String?, unit: String?) = value.map(StatValue.split) ?? (nil, nil)
        StatValue(label: label, value: parts.value, unit: parts.unit, footnote: footnote, size: size, alignment: alignment)
            .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
    }
}

struct WorkoutChartFrame<Content: View>: View {
    let title: String
    var unit: String? = nil
    var average: Double? = nil
    var maximum: Double? = nil
    var formatValue: (Double) -> String = { String(format: "%.0f", $0) }
    @Binding var cursorT: TimeInterval?
    @ViewBuilder var content: (Binding<TimeInterval?>) -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            content($cursorT)
                .frame(height: WorkoutMetrics.chartHeight)
        }
        .padding(WorkoutMetrics.cardPadding)
        .dsCard()
        .accessibilityIdentifier("workout.chart.\(title)")
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(WorkoutType.chartTitle)
                Spacer(minLength: DS.Space.m)
                if let annotation { Text(annotation).font(.caption).foregroundStyle(.secondary) }
            }
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(title).font(WorkoutType.chartTitle)
                if let annotation { Text(annotation).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var annotation: String? {
        var parts: [String] = []
        if let average { parts.append("avg \(formatValue(average))\(unitSuffix)") }
        if let maximum { parts.append("max \(formatValue(maximum))\(unitSuffix)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var unitSuffix: String {
        guard let unit, !unit.isEmpty else { return "" }
        return " \(unit)"
    }
}

struct WorkoutSectionLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(WorkoutType.chartTitle)
            .foregroundStyle(.primary)
    }
}

struct WorkoutSectionNote: View {
    let text: String
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon)
            }
            Text(text)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WorkoutThumbnail: View {
    let activity: String
    let route: [RoutePoint]
    var size: CGFloat = DS.Row.thumbnail

    var body: some View {
        if route.count > 1, !route.isOnePlace {
            let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
            RouteShape(route: route)
                .stroke(Color.secondary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .padding(size * 0.14)
                .frame(width: size, height: size)
                .background(Color.secondary.opacity(DS.Tint.soft), in: shape)
                .accessibilityHidden(true)
        } else {
            IconTile(systemImage: WorkoutActivityKind(activity: activity).systemImage,
                     tint: Color.secondary, style: .soft, size: size)
        }
    }
}

private struct RouteShape: Shape {
    let route: [RoutePoint]

    func path(in rect: CGRect) -> Path {
        guard route.count > 1 else { return Path() }
        let midLat = route.map(\.lat).reduce(0, +) / Double(route.count)
        let scaleX = cos(midLat * .pi / 180)
        let xs = route.map { $0.lon * scaleX }, ys = route.map { $0.lat }
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return Path() }
        let spanX = max(maxX - minX, 1e-9), spanY = max(maxY - minY, 1e-9)
        let scale = min(rect.width / spanX, rect.height / spanY)
        let offX = rect.minX + (rect.width - spanX * scale) / 2
        let offY = rect.minY + (rect.height - spanY * scale) / 2
        var path = Path()
        for (i, (x, y)) in zip(xs, ys).enumerated() {
            let point = CGPoint(x: offX + (x - minX) * scale, y: offY + (maxY - y) * scale)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
#endif

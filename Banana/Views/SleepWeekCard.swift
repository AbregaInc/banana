#if BANANA_MODULE_WORKOUTS
import SwiftUI
import Charts

struct SleepWeekCard: View {
    let sleep: [MetricPoint]
    var bucket: Calendar.Component = .day
    var showsTitle = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(showsTitle ? "Sleep" : "Last 7 nights")
                    .font(.headline)
                Spacer()
                if let avg = average {
                    Text("Avg \(DS.duration(minutes: avg * 60))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(DS.Palette.quietText)
                }
            }
            Chart {
                ForEach(sleep, id: \.date) { point in
                    BarMark(
                        x: .value("When", point.date, unit: bucket),
                        y: .value("Hours", point.value)
                    )
                    .foregroundStyle(DS.Palette.Feature.wake)
                    .cornerRadius(4)
                }
                if let avg = average {
                    RuleMark(y: .value("Average", avg))
                        .foregroundStyle(Color.secondary.opacity(0.75))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, yTop]) { value in
                    AxisGridLine().foregroundStyle(Color.secondary.opacity(DS.Tint.fill))
                    AxisValueLabel {
                        if let h = value.as(Double.self) {
                            Text("\(Int(h))h").foregroundStyle(DS.Palette.quietText)
                        }
                    }
                }
            }
            .chartYScale(domain: 0...yTop)
            .chartXAxis {
                AxisMarks(values: .stride(by: bucket)) {
                    AxisValueLabel(format: xAxisFormat, centered: true)
                        .foregroundStyle(DS.Palette.quietText)
                }
            }
            .padding(.top, DS.Space.xs)
            .frame(height: 146)
            if !weekendVsWeekday.isEmpty {
                Text(weekendVsWeekday).font(.caption).foregroundStyle(DS.Palette.quietText)
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
    }

    private func isWeekend(_ d: Date) -> Bool { Calendar.current.isDateInWeekend(d) }

    private var xAxisFormat: Date.FormatStyle {
        switch bucket {
        case .day:          return .dateTime.weekday(.abbreviated)
        case .weekOfYear:   return .dateTime.month(.abbreviated).day()
        default:            return .dateTime.month(.abbreviated)
        }
    }

    private var average: Double? {
        let v = sleep.map(\.value)
        guard !v.isEmpty else { return nil }
        return v.reduce(0, +) / Double(v.count)
    }

    private var yTop: Double {
        max(1, (sleep.map(\.value).max() ?? 8).rounded(.up))
    }

    var weekendVsWeekday: String {
        guard bucket == .day else { return "" }
        let wknd = sleep.filter { isWeekend($0.date) }.map(\.value)
        let week = sleep.filter { !isWeekend($0.date) }.map(\.value)
        guard !wknd.isEmpty, !week.isEmpty else { return "" }
        let diff = (wknd.reduce(0, +) / Double(wknd.count)) - (week.reduce(0, +) / Double(week.count))
        let mins = Int(abs(diff) * 60)
        if mins < 20 { return "" }
        let amount = DS.duration(minutes: Double(mins))
        return diff > 0 ? "~\(amount) more on weekends — weekday debt."
                        : "~\(amount) less on weekends."
    }
}
#endif

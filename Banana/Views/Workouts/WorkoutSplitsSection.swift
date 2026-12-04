#if BANANA_MODULE_WORKOUTS
import SwiftUI

struct WorkoutSplitsSection: View {
    let workout: FitnessSessionSummary

    @EnvironmentObject private var settings: AppSettings

    private var activityKind: WorkoutActivityKind { WorkoutActivityKind(activity: workout.activity) }

    private var hasSplits: Bool {
        (activityKind.usesLaps && !workout.laps.isEmpty) || workout.distanceSeries.count > 1
    }

    var body: some View {
        if hasSplits {
            VStack(alignment: .leading, spacing: 10) {
                WorkoutSectionLabel(title: "Splits")
                content
            }
            .padding(WorkoutMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dsCard()
        }
    }

    @ViewBuilder
    private var content: some View {
        if activityKind.usesLaps, !workout.laps.isEmpty {
            swolfTable(WorkoutSplits.swolfRows(laps: workout.laps, strokeSeries: workout.strokeSeries))
        } else if workout.distanceSeries.count > 1 {
            distanceSplitsTable(WorkoutSplits.distanceSplits(for: workout, unit: settings.distanceUnit),
                                partial: WorkoutSplits.finalPartial(for: workout, unit: settings.distanceUnit))
        }
    }

    private func swolfTable(_ rows: [SWOLFRow]) -> some View {
        let fastest = WorkoutSplits.fastestIndex(rows, duration: \.duration)
        return VStack(spacing: 0) {
            HStack {
                Text("Lap").frame(width: 44, alignment: .leading)
                Spacer()
                Text("Duration").frame(width: 70, alignment: .trailing)
                Text("Strokes").frame(width: 60, alignment: .trailing)
                Text("SWOLF").frame(width: 60, alignment: .trailing)
            }
            .font(WorkoutType.stripLabel)
            .foregroundStyle(.secondary)
            .padding(.bottom, 4)

            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                let isFastest = fastest == index
                HStack {
                    Text("\(row.lapNumber)")
                        .font(WorkoutType.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .leading)
                    Spacer()
                    Text(durationText(row.duration)).frame(width: 70, alignment: .trailing)
                    Text(row.strokes.map { "\($0)" } ?? "–").frame(width: 60, alignment: .trailing)
                    Text(row.swolf.map { "\($0)" } ?? "–").frame(width: 60, alignment: .trailing)
                }
                .font(WorkoutType.rowMetricValue.weight(isFastest ? .bold : .regular))
                .foregroundStyle(isFastest ? WorkoutPalette.good : Color.primary)
                .monospacedDigit()
                .padding(.vertical, 3)
            }
        }
    }

    private func distanceSplitsTable(_ splits: [DistanceSplit], partial: (meters: Double, duration: TimeInterval)?) -> some View {
        let fastest = WorkoutSplits.fastestIndex(splits, duration: \.duration)
        return VStack(spacing: 0) {
            ForEach(Array(splits.enumerated()), id: \.element.id) { index, split in
                let isFastest = fastest == index
                HStack {
                    Text(WorkoutSplits.label(split, unit: settings.distanceUnit))
                        .font(WorkoutType.rowSubtitle)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(durationText(split.duration))
                        .font(WorkoutType.rowMetricValue.weight(isFastest ? .bold : .regular))
                        .foregroundStyle(isFastest ? WorkoutPalette.good : Color.primary)
                        .monospacedDigit()
                }
                .padding(.vertical, 3)
            }
            if let partial {
                HStack {
                    Text(settings.distanceUnit.format(meters: partial.meters))
                        .font(WorkoutType.rowSubtitle)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(durationText(partial.duration))
                        .font(WorkoutType.rowMetricValue)
                        .monospacedDigit()
                }
                .padding(.vertical, 3)
            }
        }
    }

    private func durationText(_ seconds: TimeInterval) -> String { WorkoutComparisons.durationText(seconds) }
}
#endif

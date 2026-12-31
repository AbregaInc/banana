#if BANANA_MODULE_WORKOUTS
import SwiftUI

struct WorkoutIdentityRow: View {
    let activity: String
    let start: Date
    var source: String = ""

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            IconTile(
                systemImage: WorkoutActivityKind(activity: activity).systemImage,
                tint: DS.Palette.Feature.workouts,
                style: .soft,
                size: WorkoutMetrics.heroGlyphSize
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(activity)
                    .font(WorkoutType.heroActivity)
                    .accessibilityAddTraits(.isHeader)
                Text(start.formatted(.dateTime.weekday(.wide).hour().minute()))
                    .font(WorkoutType.heroWhen)
                    .foregroundStyle(.secondary)
                if !source.isEmpty {
                    Text(source).font(.caption).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct WorkoutHeroHeader: View {
    let workout: FitnessSessionSummary

    @EnvironmentObject private var settings: AppSettings
    private var activityKind: WorkoutActivityKind { WorkoutActivityKind(activity: workout.activity) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WorkoutIdentityRow(activity: workout.activity, start: workout.start)
            statCard
        }
    }

    private var statCard: some View {
        let all = stats
        return WorkoutMetricGrid {
            ForEach(all.indices, id: \.self) { index in
                WorkoutMetricTile(value: all[index].value, label: all[index].label, alignment: .leading)
            }
        }
        .padding(DS.Space.l)
        .dsCard()
    }

    private var stats: [(label: String, value: String)] {
        var out: [(label: String, value: String)] = []
        out.append(("Active time", durationText(workout.activeDuration)))
        if !workout.stayedInOnePlace,
           let moving = workout.insights?.movingDuration,
           moving > 0, moving <= workout.activeDuration {
            out.append(("Moving time", durationText(moving)))
        }
        if let s = distanceOrLaps { out.append(s) }
        if let s = paceOrSpeed { out.append(s) }
        if !workout.stayedInOnePlace,
           let maxSpeed = workout.insights?.maxSpeed,
           maxSpeed > 0 {
            let avgMps = (workout.totalDistance ?? 0) / max(1, workout.activeDuration)
            if workout.totalDistance == nil || maxSpeed >= avgMps {
                out.append(("Max speed", speedText(mps: maxSpeed)))
            }
        }
        if let hr = workout.avgHeartRate, hr > 0 {
            out.append(("Avg heart rate", "\(Int(hr.rounded())) bpm"))
        }
        if let energy = workout.totalEnergy, energy > 0 {
            out.append(("Calories", "\(Int(energy.rounded()).formatted()) kcal"))
        }
        if let power = workout.insights?.averagePower {
            out.append(("Avg power", "\(Int(power.rounded())) W"))
        }
        if activityKind == .cycling, let cadence = workout.insights?.averageCadence {
            out.append(("Avg cadence", "\(Int(cadence.rounded())) rpm"))
        }
        if !workout.stayedInOnePlace, let gain = workout.insights?.elevationGain {
            out.append(("Elevation gain", "\(Int(gain.rounded())) m"))
        }
        if !workout.stayedInOnePlace, let loss = workout.insights?.elevationLoss {
            out.append(("Elevation loss", "\(Int(loss.rounded())) m"))
        }
        if let weather = workout.outdoorConditions {
            out.append(("Weather", "\(Int(weather.temperatureF.rounded()))°"))
            out.append(("Humidity", "\(Int((weather.humidity * 100).rounded()))%"))
        }
        return out
    }

    private var distanceOrLaps: (label: String, value: String)? {
        if activityKind.usesLaps, let laps = lapCount, laps > 0 {
            return ("Laps", "\(laps)")
        } else if let distance = workout.totalDistance, distance > 0 {
            return ("Distance", settings.distanceUnit.format(meters: distance))
        }
        return nil
    }

    private var paceOrSpeed: (label: String, value: String)? {
        if activityKind.usesLaps, let laps = lapCount, laps > 0 {
            return ("Avg lap", durationText(averageLapTime))
        } else if let distance = workout.totalDistance, distance > 0, workout.activeDuration > 0 {
            return activityKind.usesPace
                ? ("Pace", WorkoutComparisons.paceText(distance: distance, seconds: workout.activeDuration, unit: settings.distanceUnit))
                : ("Speed", WorkoutComparisons.speedText(distance: distance, seconds: workout.activeDuration, unit: settings.distanceUnit))
        }
        return nil
    }

    private var lapCount: Int? {
        if !workout.laps.isEmpty { return workout.laps.count }
        guard let distance = workout.totalDistance else { return nil }
        let length = workout.poolLengthMeters ?? settings.poolLength.meters
        guard length > 0 else { return nil }
        return Int((distance / length).rounded(.down))
    }

    private var averageLapTime: TimeInterval {
        if !workout.laps.isEmpty {
            return workout.laps.map(\.duration).reduce(0, +) / Double(workout.laps.count)
        }
        guard let laps = lapCount, laps > 0 else { return 0 }
        return workout.activeDuration / Double(laps)
    }

    private func durationText(_ seconds: TimeInterval) -> String { WorkoutComparisons.durationText(seconds) }

    private func speedText(mps: Double) -> String {
        let value = mps * (settings.distanceUnit == .miles ? 2.236936 : 3.6)
        return String(format: "%.1f %@", value, settings.distanceUnit == .miles ? "mph" : "km/h")
    }
}
#endif

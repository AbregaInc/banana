#if BANANA_MODULE_WORKOUTS
import SwiftUI

struct WorkoutComparisonCard: View {
    let workout: FitnessSessionSummary

    @EnvironmentObject private var fitness: FitnessStore
    @EnvironmentObject private var health: HealthKitStore
    @EnvironmentObject private var settings: AppSettings

    private var activityKind: WorkoutActivityKind { WorkoutActivityKind(activity: workout.activity) }
    private var subject: WorkoutReviewSubject { WorkoutReviewSubject(summary: workout, health: nil) }

    private var peers: [WorkoutReviewSubject] {
        WorkoutReviewCoordinator.recentPeers(of: subject, summaries: fitness.summaries, healthWorkouts: health.workouts)
    }

    private func comparisons(against peers: [WorkoutReviewSubject]) -> [WorkoutComparison] {
        WorkoutComparisons.compute(subject: subject, peers: peers,
                                    distanceUnit: settings.distanceUnit, usesPace: activityKind.usesPace)
    }

    var body: some View {
        let peers = self.peers
        if !peers.isEmpty {
            card(peers)
        }
    }

    private func card(_ peers: [WorkoutReviewSubject]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Compared with your last 90 days")
                    .font(WorkoutType.chartTitle)
                Spacer()
                Text("\(peers.count) \(workout.activity.lowercased()) \(peers.count == 1 ? "workout" : "workouts")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(comparisons(against: peers)) { comparison in
                HStack(spacing: 10) {
                    Text(comparison.title).font(.subheadline)
                    Spacer()
                    Text(comparison.now).font(.subheadline.weight(.semibold).monospacedDigit())
                    Text("usually \(comparison.usual)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Text(comparison.deltaPercent == 0 ? "±0%" : String(format: "%+d%%", comparison.deltaPercent))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(comparison.tone)
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }
        .padding(WorkoutMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
    }
}
#endif

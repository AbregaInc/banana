#if BANANA_MODULE_WORKOUTS
import SwiftUI

struct WorkoutsRouteScreen: View {
    let route: ShellState.WorkoutsRoute
    var wide = false
    @EnvironmentObject private var fitness: FitnessStore
    @EnvironmentObject private var health: HealthKitStore

    var body: some View {
        switch route {
        case .workout(let id):
            let entries = WorkoutEntry.merge(summaries: fitness.summaries, health: health.workouts,
                                             hiddenHealthIDs: health.hiddenWorkoutIDs)
            if let entry = entries.first(where: { $0.matches(routeID: id) }) {
                detail(entry)
            } else {
                RestoreGrace {
                    ContentUnavailableView("Workout unavailable", systemImage: "figure.run",
                                           description: Text("It was deleted, or merged with another recording."))
                }
            }
        case .guidedPlans where Features.guidedPlans:
            WorkoutPlansView()
        case .plan where Features.guidedPlans, .coach where Features.guidedPlans:
            GuidedPlanRoute(route: route)
        case .guidedPlans, .plan, .coach:
            ContentUnavailableView("Guided plans are off", systemImage: "figure.strengthtraining.traditional")
        case .sleep:
            SleepView()
        case .trends(let window):
            TrendsView(window: TrendWindow(rawValue: window) ?? .month) { kind, window in
                .trend(kind.trendID, window: window.rawValue)
            }
        case .trend(let id, let window):
            if let kind = MetricKind(trendID: id) {
                TrendDetailView(kind: kind, window: TrendWindow(rawValue: window) ?? .month)
            }
        }
    }

    @ViewBuilder private func detail(_ entry: WorkoutEntry) -> some View {
        switch entry.detail(wide: wide) {
        case .wide:
            if let summary = entry.summary { WideWorkoutDetailView(workout: summary) }
        case .compact:
            #if os(iOS)
            WorkoutDetailScreen(entry: entry)
            #else
            if let summary = entry.summary { WideWorkoutDetailView(workout: summary) }
            #endif
        case .healthOnly:
            if let workout = entry.health { HealthOnlyWorkoutDetail(workout: workout) }
        }
    }
}

private struct RestoreGrace<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var waited = false

    var body: some View {
        Group {
            if waited { content } else { ProgressView() }
        }
        .task {
            try? await Task.sleep(for: .seconds(3))
            waited = true
        }
    }
}

private struct GuidedPlanRoute: View {
    @EnvironmentObject private var wellness: WellnessStore
    let route: ShellState.WorkoutsRoute

    var body: some View {
        switch route {
        case .plan(let id):
            if let plan = plan(id) { WorkoutPlanDetailView(plan: plan) } else { unavailable }
        case .coach(let id):
            if let plan = plan(id) { WorkoutCoachView(plan: plan) } else { unavailable }
        default:
            unavailable
        }
    }

    private func plan(_ id: UUID) -> WorkoutPlan? { wellness.workoutPlans.first { $0.id == id } }

    private var unavailable: some View {
        RestoreGrace {
            ContentUnavailableView("Plan unavailable", systemImage: "figure.strengthtraining.traditional",
                                   description: Text("It was deleted."))
        }
    }
}

struct HealthOnlyWorkoutDetail: View {
    let workout: HealthWorkout
    @State private var showReview = false

    var body: some View {
        let _ = RenderStats.note("HealthOnlyWorkoutDetail")
        ScrollView {
            VStack(alignment: .leading, spacing: WorkoutMetrics.sectionSpacing) {
                HealthOnlyWorkoutCard(workout: workout)
            }
            .padding(DS.Space.l)
            .frame(maxWidth: WorkoutMetrics.detailContentMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(workout.activity)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button { showReview = true } label: { Label("Review", systemImage: "checkmark.seal") }
                    .accessibilityIdentifier("workout.review")
            }
        }
        .sheet(isPresented: $showReview) {
            PostWorkoutReviewView(subject: WorkoutReviewSubject(summary: nil, health: workout))
        }
        .accessibilityIdentifier("workout.healthOnly")
    }
}

struct HealthOnlyWorkoutCard: View {
    let workout: HealthWorkout
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(workout.start.formatted(date: .complete, time: .shortened))
                    .font(WorkoutType.heroWhen)
                    .foregroundStyle(.secondary)
                if !workout.source.isEmpty {
                    Text(workout.source).font(.caption).foregroundStyle(.secondary)
                }
            }
            WrappingLayout(spacing: 20, lineSpacing: 12) {
                WorkoutMetricTile(value: WorkoutComparisons.durationText(workout.duration), label: "Duration", alignment: .leading)
                if let d = workout.distanceMeters, d > 0 {
                    WorkoutMetricTile(value: settings.distanceUnit.format(meters: d), label: "Distance", alignment: .leading)
                }
                if let hr = workout.avgHeartRate, hr > 0 {
                    WorkoutMetricTile(value: "\(Int(hr.rounded())) bpm", label: "Heart rate", alignment: .leading)
                }
                if let mx = workout.maxHeartRate, mx > 0 {
                    WorkoutMetricTile(value: "\(Int(mx.rounded())) bpm", label: "Max heart rate", alignment: .leading)
                }
                if let e = workout.energyKcal, e > 0 {
                    WorkoutMetricTile(value: "\(Int(e.rounded()).formatted()) kcal", label: "Energy", alignment: .leading)
                }
            }
            WorkoutSectionNote(text: "Recorded outside Banana — no route, charts, or motion data to show.")
        }
        .padding(WorkoutMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
    }
}
#endif

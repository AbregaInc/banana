#if BANANA_MODULE_WORKOUTS
#if os(iOS)
import SwiftUI

struct WorkoutDetailScreen: View {
    let health: HealthWorkout?
    let summary: FitnessSessionSummary?

    init(entry: WorkoutEntry) {
        self.health = entry.health
        self.summary = entry.summary
    }

    init(health: HealthWorkout?, summary: FitnessSessionSummary?) {
        self.health = health
        self.summary = summary
    }

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fitness: FitnessStore
    @EnvironmentObject private var healthStore: HealthKitStore
    @Environment(\.dismiss) private var dismiss

    @State private var showReview = false
    @State private var showTrim = false

    @State private var cursorT: TimeInterval?

    @State private var fullRatePayload: FullRateRoutePayload?

    private var liveSummary: FitnessSessionSummary? {
        guard let summary else { return nil }
        return fitness.summaries.first { $0.id == summary.id } ?? summary
    }

    private var title: String {
        (liveSummary?.start ?? health?.start)?.formatted(date: .abbreviated, time: .omitted) ?? "Workout"
    }
    private var canTrim: Bool { (liveSummary?.sampleCount ?? 0) > 0 }

    var body: some View {
        let _ = RenderStats.note("WorkoutDetailScreen")
        Group {
            if let workout = liveSummary {
                fullDetail(workout)
            } else {
                healthOnlyDetail
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .sheet(isPresented: $showReview) {
            PostWorkoutReviewView(subject: WorkoutReviewSubject(summary: liveSummary, health: health), fromDetail: true)
        }
        .sheet(isPresented: $showTrim) {
            if let workout = liveSummary {
                TrimWorkoutView(summary: workout)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            PageMenu {
                Button { showReview = true } label: { Label("Review", systemImage: "checkmark.seal") }
                    .accessibilityIdentifier("workout.review")
                if canTrim {
                    Button { showTrim = true } label: { Label("Trim", systemImage: "scissors") }
                }
                if liveSummary != nil {
                    Button(role: .destructive) { delete() } label: { Label("Delete", systemImage: "trash") }
                        .accessibilityIdentifier("workout.delete")
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("More")
            .accessibilityIdentifier("workout.more")
        }
    }

    private func delete() {
        WorkoutRemoval.remove(WorkoutEntry(health: health, summary: liveSummary), fitness: fitness, health: healthStore)
        dismiss()
    }

    private func fullDetail(_ workout: FitnessSessionSummary) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: WorkoutMetrics.sectionSpacing) {
                    WorkoutDetailSections(
                        workout: workout,
                        fullRatePayload: fullRatePayload,
                        cursorT: $cursorT
                    )
                }
                .padding(DS.Space.l)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .task(id: RouteLoadKey(id: workout.id, sampleCount: workout.sampleCount)) {
                fullRatePayload = nil
                fullRatePayload = await WorkoutRatePayloadLoader.load(for: workout.id, fitness: fitness)
            }
            #if DEBUG
            .task(id: RouteLoadKey(id: workout.id, sampleCount: workout.sampleCount)) {
                await WorkoutDetailDebugScroller.scrollIfRequested(
                    workoutID: workout.id,
                    fitness: fitness,
                    proxy: proxy
                ) {
                    fullRatePayload != nil
                }
            }
            #endif
        }
    }

    private var healthOnlyDetail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: WorkoutMetrics.sectionSpacing) {
                healthOnlyCard
            }
            .padding(DS.Space.l)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    @ViewBuilder
    private var healthOnlyCard: some View {
        if let health { HealthOnlyWorkoutCard(workout: health) }
    }

    private struct RouteLoadKey: Hashable {
        var id: UUID
        var sampleCount: Int
    }
}
#endif
#endif

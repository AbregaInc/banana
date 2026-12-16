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

    private var activity: String { health?.activity ?? liveSummary?.activity ?? "Workout" }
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
        .navigationTitle(activity)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .sheet(isPresented: $showReview) {
            PostWorkoutReviewView(subject: WorkoutReviewSubject(summary: liveSummary, health: health))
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
                    WorkoutHeroHeader(workout: workout)
                        .id("hero")

                    if WorkoutRouteMap.hasContent(for: workout, fullRate: fullRatePayload) {
                        WorkoutRouteMap(workout: workout, fullRate: fullRatePayload, cursorT: $cursorT)
                            .id("route")
                    }

                    WorkoutChartsSection(workout: workout, cursorT: $cursorT)
                        .id("charts")
                    WorkoutSplitsSection(workout: workout)
                        .id("splits")
                    WorkoutComparisonCard(workout: workout)
                        .id("comparison")
                    WorkoutMotionSection(workout: workout)
                        .id("motion")
                }
                .padding(DS.Space.l)
            }
            .background(Color(.systemGroupedBackground))
            .task(id: RouteLoadKey(id: workout.id, sampleCount: workout.sampleCount)) {
                await loadFullRatePayload(workout)
            }
            #if DEBUG
            .task(id: RouteLoadKey(id: workout.id, sampleCount: workout.sampleCount)) {
                await scrollToDebugSection(workout, proxy)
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
        .background(Color(.systemGroupedBackground))
    }

    @ViewBuilder
    private var healthOnlyCard: some View {
        if let health { HealthOnlyWorkoutCard(workout: health) }
    }

    private struct RouteLoadKey: Hashable {
        var id: UUID
        var sampleCount: Int
    }

    private func loadFullRatePayload(_ workout: FitnessSessionSummary) async {
        fullRatePayload = nil
        guard await fitness.ensureSamples(workout.id) else { return }
        let raw = await fitness.samples(for: workout.id, kinds: [.location, .altitude, .speed, .heartRate])
        guard !raw.isEmpty else { return }
        fullRatePayload = await Task.detached(priority: .userInitiated) {
            FullRateRoutePayload.build(from: raw)
        }.value
    }

    #if DEBUG
    @MainActor
    private func scrollToDebugSection(_ workout: FitnessSessionSummary, _ proxy: ScrollViewProxy) async {
        guard let requested = WorkoutDetailSection.requested() else { return }
        var attempts = 0
        while fullRatePayload == nil, fitness.hasLocalSamples(workout.id), attempts < 40 {
            try? await Task.sleep(for: .milliseconds(100))
            attempts += 1
        }
        for delayMilliseconds in [500, 700, 1_200] {
            try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            proxy.scrollTo(requested.rawValue, anchor: .top)
        }
    }
    #endif
}
#endif
#endif

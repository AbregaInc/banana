#if BANANA_MODULE_WORKOUTS
import SwiftUI
import MapKit

struct WideWorkoutDetailView: View {
    let workout: FitnessSessionSummary
    @EnvironmentObject private var fitness: FitnessStore
    @EnvironmentObject private var health: HealthKitStore
    @Environment(\.dismiss) private var dismiss

    @State private var showReview = false
    @State private var showTrim = false

    @State private var cursorT: TimeInterval?

    @State private var fullRatePayload: FullRateRoutePayload?

    @FocusState private var isFocused: Bool

    var body: some View {
        let _ = RenderStats.note("WideWorkoutDetailView")
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: WorkoutMetrics.sectionSpacing) {
                    WorkoutHeroHeader(workout: workout)
                        .id("hero")

                    if WorkoutRouteMap.hasContent(for: workout, fullRate: fullRatePayload) {
                        routeMapSection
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
                .padding(DS.Space.xl)
                .frame(maxWidth: WorkoutMetrics.detailContentMaxWidth)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(workout.activity)
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onAppear { isFocused = true }
            .onKeyPress(keys: [.leftArrow, .rightArrow, .delete], phases: .down, action: handleKeyPress)
            .toolbar { toolbarContent }
            .sheet(isPresented: $showReview) {
                PostWorkoutReviewView(subject: WorkoutReviewSubject(summary: workout, health: nil))
            }
            .sheet(isPresented: $showTrim) {
                TrimWorkoutView(summary: fitness.summaries.first { $0.id == workout.id } ?? workout)
            }
            .task(id: workout.id) { await loadFullRatePayload() }
            #if DEBUG
            .task(id: workout.id) { await scrollToDebugSection(proxy) }
            #endif
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem {
            Button {
                showReview = true
            } label: {
                Label("Review", systemImage: "checkmark.seal")
            }
            .labelStyle(.titleAndIcon)
        }
        if (fitness.summaries.first { $0.id == workout.id } ?? workout).sampleCount > 0 {
            ToolbarItem {
                Button { showTrim = true } label: { Label("Trim", systemImage: "scissors") }
                    .labelStyle(.titleAndIcon)
                    .disabled(!fitness.hasLocalSamples(workout.id))
                    .help(fitness.hasLocalSamples(workout.id) ? "Trim" : "Recording not here yet")
            }
        }
        ToolbarItem(placement: .destructiveAction) {
            Button(role: .destructive) { delete() } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func delete() {
        WorkoutRemoval.remove(WorkoutEntry(health: nil, summary: workout), fitness: fitness, health: health)
        dismiss()
    }

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .leftArrow:
            guard cursorT != nil else { return .ignored }
            stepCursor(by: press.modifiers.contains(.shift) ? -10 : -1)
            return .handled
        case .rightArrow:
            guard cursorT != nil else { return .ignored }
            stepCursor(by: press.modifiers.contains(.shift) ? 10 : 1)
            return .handled
        case .delete:
            guard press.modifiers.contains(.command) else { return .ignored }
            delete()
            return .handled
        default:
            return .ignored
        }
    }

    private func stepCursor(by deltaSeconds: TimeInterval) {
        guard let current = cursorT else { return }
        cursorT = min(max(0, current + deltaSeconds), workout.duration)
    }

    private var routeMapSection: some View {
        WorkoutRouteMap(workout: workout, fullRate: fullRatePayload, cursorT: $cursorT)
    }

    private func loadFullRatePayload() async {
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
    private func scrollToDebugSection(_ proxy: ScrollViewProxy) async {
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

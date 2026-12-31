#if BANANA_MODULE_WORKOUTS
import SwiftUI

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
                    WorkoutDetailSections(
                        workout: workout,
                        fullRatePayload: fullRatePayload,
                        cursorT: $cursorT
                    )
                }
                .padding(DS.Space.xl)
                .frame(maxWidth: WorkoutMetrics.detailContentMaxWidth)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            #if !os(macOS)
            .navigationTitle(workout.start.formatted(date: .abbreviated, time: .omitted))
            #endif
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onAppear { isFocused = true }
            .onKeyPress(keys: [.leftArrow, .rightArrow, .delete], phases: .down, action: handleKeyPress)
            .toolbar { toolbarContent }
            .sheet(isPresented: $showReview) {
                PostWorkoutReviewView(subject: WorkoutReviewSubject(summary: workout, health: nil), fromDetail: true)
            }
            .sheet(isPresented: $showTrim) {
                TrimWorkoutView(summary: fitness.summaries.first { $0.id == workout.id } ?? workout)
            }
            .task(id: workout.id) {
                fullRatePayload = nil
                fullRatePayload = await WorkoutRatePayloadLoader.load(for: workout.id, fitness: fitness)
            }
            #if DEBUG
            .task(id: workout.id) {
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
        #if os(macOS)
        ToolbarItem {
            MoreMenu {
                Button(role: .destructive) { delete() } label: {
                    Label("Delete workout", systemImage: "trash")
                }
            }
        }
        #else
        ToolbarItem(placement: .destructiveAction) {
            Button(role: .destructive) { delete() } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        #endif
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
}
#endif

#if BANANA_MODULE_WORKOUTS
import SwiftUI

struct WorkoutDetailSections: View {
    let workout: FitnessSessionSummary
    let fullRatePayload: FullRateRoutePayload?
    @Binding var cursorT: TimeInterval?

    var body: some View {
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
}

enum WorkoutRatePayloadLoader {
    @MainActor
    static func load(for workoutID: UUID, fitness: FitnessStore) async -> FullRateRoutePayload? {
        guard await fitness.ensureSamples(workoutID) else { return nil }
        let raw = await fitness.samples(for: workoutID, kinds: [.location, .altitude, .speed, .heartRate])
        guard !raw.isEmpty else { return nil }
        return await Task.detached(priority: .userInitiated) {
            FullRateRoutePayload.build(from: raw)
        }.value
    }
}

#if DEBUG
enum WorkoutDetailDebugScroller {
    @MainActor
    static func scrollIfRequested(
        workoutID: UUID,
        fitness: FitnessStore,
        proxy: ScrollViewProxy,
        hasFullRatePayload: () -> Bool
    ) async {
        guard let requested = WorkoutDetailSection.requested() else { return }
        var attempts = 0
        while !hasFullRatePayload(), fitness.hasLocalSamples(workoutID), attempts < 40 {
            try? await Task.sleep(for: .milliseconds(100))
            attempts += 1
        }
        for delayMilliseconds in [500, 700, 1_200] {
            try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            proxy.scrollTo(requested.rawValue, anchor: .top)
        }
    }
}
#endif
#endif

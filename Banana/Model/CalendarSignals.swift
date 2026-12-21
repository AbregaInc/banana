import Combine
import Foundation
import Observation

@MainActor
final class CalendarSignals: ObservableObject {
    static let shared = CalendarSignals()

    @Published private(set) var workoutDays: Set<Date> = []
    @Published private(set) var playingRoutineID: UUID?

    private var cancellables: Set<AnyCancellable> = []

    #if BANANA_MODULE_WORKOUTS
    func watch(health: HealthKitStore, fitness: FitnessStore) {
        health.$workouts.combineLatest(fitness.$summaries)
            .map { workouts, summaries in
                Self.days(workouts.map(\.start) + summaries.map(\.start))
            }
            .assignChanges(to: \.workoutDays, on: self)
            .store(in: &cancellables)
    }
    #endif

    #if BANANA_MODULE_PODCASTS
    private weak var watchedPlayer: PlayerController?

    func watch(player: PlayerController) {
        guard watchedPlayer !== player else { return }
        watchedPlayer = player
        observe(player: player)
    }

    private func observe(player: PlayerController) {
        withObservationTracking {
            let next = player.isPlaying ? player.activeRoutineID : nil
            if playingRoutineID != next { playingRoutineID = next }
        } onChange: { [weak self, weak player] in
            Task { @MainActor [weak self, weak player] in
                guard let self, let player, self.watchedPlayer === player else { return }
                self.observe(player: player)
            }
        }
    }
    #endif

    func didWorkout(on day: Date) -> Bool {
        workoutDays.contains(Calendar.current.startOfDay(for: day))
    }

    nonisolated static func days(_ starts: [Date], calendar: Calendar = .current) -> Set<Date> {
        Set(starts.map { calendar.startOfDay(for: $0) })
    }
}

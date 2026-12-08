import Combine
import Foundation

@MainActor
final class WhereaboutsStore {
    static let shared = WhereaboutsStore()

    static let syncType = "plan.whereabouts"
    static let syncID = "whereabouts"
    private static let key = "whereaboutsPublished"
    private static let debounce: Duration = .seconds(2)

    private(set) var value: Whereabouts?
    private(set) var lastBuildMilliseconds: Double?

    private var pending: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        value = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Whereabouts.self, from: $0) }
    }

    func start(flightLegs: Published<[SmartScheduleStore.FlightLeg]>.Publisher) {
        guard DeviceRole.current.isHub, cancellables.isEmpty else { return }
        flightLegs.removeDuplicates().dropFirst().sink { [weak self] _ in self?.schedule() }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
            .sink { [weak self] _ in Task { @MainActor in self?.schedule() } }.store(in: &cancellables)
        schedule()
    }

    func schedule() {
        guard DeviceRole.current.isHub else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.debounce)
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    func refresh(now: Date = Date()) async {
        guard DeviceRole.current.isHub else { return }
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) ?? now
        let end = calendar.date(byAdding: .day, value: WhereaboutsBuilder.horizonDays, to: start) ?? now
        let fetch = await GoogleCalendarService.shared.windowFetch(
            from: start, to: end, excluding: SmartScheduleStore.shared.settings.excludedCalendarIDs)
        guard fetch.isComplete else { return }
        let events = fetch.window.travelEvents.map {
            WhereaboutsBuilder.Event(title: $0.title, location: $0.location, notes: $0.notes, start: $0.start, end: $0.end)
        }
        let current = TimeZone.current, home = TripTimeZone.home
        let (next, ms) = await Task.detached(priority: .utility) {
            let began = ContinuousClock.now
            let built = WhereaboutsBuilder.build(flights: WhereaboutsBuilder.flights(from: events),
                                                 current: current, home: home, now: now)
            let took = ContinuousClock.now - began
            return (built, Double(took.components.attoseconds) / 1e15 + Double(took.components.seconds) * 1000)
        }.value
        lastBuildMilliseconds = ms
        publish(next)
    }

    func publish(_ next: Whereabouts) {
        guard DeviceRole.current.isHub, WhereaboutsBuilder.shouldPublish(next, over: value) else { return }
        value = next
        store()
        SyncReport.changed(Self.syncType, [Self.syncID])
    }

    func adoptSynced(_ remote: Whereabouts) {
        guard remote.updatedAt > (value?.updatedAt ?? .distantPast) else { return }
        value = remote
        store()
    }

    func resetForAccountChange() {
        pending?.cancel()
        value = nil
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    private func store() {
        guard let value, let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}

extension WhereaboutsStore: WhereaboutsSyncSource {
    var syncWhereabouts: Whereabouts? { value }
    func adoptSyncedWhereabouts(_ value: Whereabouts) { adoptSynced(value) }
}

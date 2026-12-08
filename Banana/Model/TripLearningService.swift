#if os(iOS) && BANANA_FEATURE_TRIP_LEARNING
import Combine
import CoreLocation
import CoreMotion
import Foundation

@MainActor
final class TripLearningService: NSObject, CLLocationManagerDelegate {
    static let shared = TripLearningService()

    private let manager = CLLocationManager()
    private let motion = CMMotionActivityManager()
    private let travel = TravelService()
    private var store = Stored()
    private var enableContinuation: CheckedContinuation<Bool, Never>?
    private var settingsObserver: AnyCancellable?
    private var askWhenActive = false

    private struct Stored: Codable {
        var visits: [VisitRecord] = []
        var ratios: [String: [Double]] = [:]
        var learnedDepartures: [Date] = []
    }

    private var fileURL: URL { AppSupport.directory.appendingPathComponent("trip-learning.json") }
    private var settings: SmartScheduleSettings { SmartScheduleStore.shared.settings }

    private override init() {
        super.init()
        manager.delegate = self
        load()
    }

    func startIfEnabled() {
        guard DeviceRole.current.isHub else { return }
        Task { await apply(prompting: false) }
        settingsObserver = SmartScheduleStore.shared.$settings
            .map(\.learnFromTrips)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor in await self?.apply(prompting: AppVisibility.shared.isActive) }
            }
    }

    func appBecameActive() {
        guard askWhenActive else { return }
        askWhenActive = false
        Task { await apply(prompting: true) }
    }

    func apply(prompting: Bool) async {
        guard DeviceRole.current.isHub else { return }
        guard settings.learnFromTrips else {
            askWhenActive = false
            disable()
            HubStatusStore.shared.update { $0.tripLearning = .off }
            return
        }
        var allowed = manager.authorizationStatus == .authorizedAlways
        if !allowed, prompting, !needsSettingsToEnable {
            allowed = await enable()
        }
        if allowed { manager.startMonitoringVisits() }
        askWhenActive = !allowed && !prompting
        HubStatusStore.shared.update { $0.tripLearning = allowed ? .running : .needsAlwaysLocation }
    }

    func enable() async -> Bool {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
            _ = await waitForAuthorizationChange()
            guard manager.authorizationStatus == .authorizedWhenInUse else { break }
            manager.requestAlwaysAuthorization()
            _ = await waitForAuthorizationChange()
        case .authorizedWhenInUse:
            manager.requestAlwaysAuthorization()
            _ = await waitForAuthorizationChange()
        default:
            break
        }
        _ = await motionSeconds(from: Date().addingTimeInterval(-300), to: Date())
        let running = manager.authorizationStatus == .authorizedAlways
        if running { manager.startMonitoringVisits() }
        Log.travel.notice("[travel] learning \(running ? "on" : "not allowed", privacy: .public)")
        return running
    }

    func disable() {
        manager.stopMonitoringVisits()
        store.visits = []
        save()
    }

    var needsSettingsToEnable: Bool {
        [.denied, .restricted].contains(manager.authorizationStatus)
    }

    private func waitForAuthorizationChange() async -> Bool {
        await withCheckedContinuation { continuation in
            enableContinuation = continuation
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(60))
                if let pending = enableContinuation { enableContinuation = nil; pending.resume(returning: false) }
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if let pending = enableContinuation {
                enableContinuation = nil
                pending.resume(returning: true)
            } else if DeviceRole.current.isHub, self.settings.learnFromTrips {
                await self.apply(prompting: false)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        let record = VisitRecord(
            latitude: visit.coordinate.latitude, longitude: visit.coordinate.longitude,
            arrival: visit.arrivalDate == .distantPast ? Date() : visit.arrivalDate,
            departure: visit.departureDate == .distantFuture ? nil : visit.departureDate)
        Task { @MainActor in await self.record(record) }
    }

    private func record(_ visit: VisitRecord) async {
        if let index = store.visits.firstIndex(where: {
            abs($0.arrival.timeIntervalSince(visit.arrival)) < 60
                && TripLearning.distance($0.coordinate, visit.coordinate) < TripLearning.placeRadius
        }) {
            store.visits[index].departure = visit.departure ?? store.visits[index].departure
        } else {
            store.visits.append(visit)
        }
        let cutoff = Date().addingTimeInterval(-60 * 86_400)
        store.visits.removeAll { $0.arrival < cutoff }
        store.learnedDepartures.removeAll { $0 < cutoff }
        save()
        await learnFromNewTrips()
    }

    private func learnFromNewTrips() async {
        let visits = store.visits.sorted { $0.arrival < $1.arrival }
        var modes: [Date: TransitMode] = [:]
        for (a, b) in zip(visits, visits.dropFirst()) {
            guard let left = a.departure, !store.learnedDepartures.contains(left),
                  b.arrival > left, b.arrival.timeIntervalSince(left) <= TripLearning.maximumDuration else { continue }
            let seconds = await motionSeconds(from: left, to: b.arrival)
            modes[left] = TripLearning.mode(from: seconds, defaultMode: settings.transitMode)
        }
        let trips = TripLearning.trips(from: visits) { departure, _ in modes[departure] }
        guard !trips.isEmpty else { return }

        var learned = settings.learnedTravel
        let home = settings.hasHome
            ? CLLocationCoordinate2D(latitude: settings.homeLatitude ?? 0, longitude: settings.homeLongitude ?? 0) : nil
        for trip in trips where !store.learnedDepartures.contains(trip.departure) {
            let estimate = await travel.groundTime(from: trip.from, to: trip.to, arriveBy: nil,
                                                   departAt: trip.departure, mode: trip.mode)
            let fromHome = home.map { TripLearning.distance($0, trip.from) < 300 } ?? false
            let key = fromHome
                ? (TripLearning.nearestPlaceKey(to: trip.to, in: learned) ?? TripLearning.placeKey(trip.to))
                : nil
            TripLearning.learn(trip, estimate: estimate, destinationKey: key,
                               into: &learned, recentRatios: &store.ratios)
            store.learnedDepartures.append(trip.departure)
            Log.travel.notice("[travel] learned trip \(trip.mode.rawValue, privacy: .public) \(Int(trip.seconds))s vs estimate \(Int(estimate ?? -1))s")
        }
        save()
        if learned != settings.learnedTravel {
            SmartScheduleStore.shared.settings.learnedTravel = learned
        }
    }

    private func motionSeconds(from start: Date, to end: Date) async -> [TripLearning.MotionKind: TimeInterval] {
        guard CMMotionActivityManager.isActivityAvailable() else { return [:] }
        let activities: [CMMotionActivity] = await withCheckedContinuation { continuation in
            motion.queryActivityStarting(from: start, to: end, to: .main) { list, _ in
                continuation.resume(returning: list ?? [])
            }
        }
        var totals: [TripLearning.MotionKind: TimeInterval] = [:]
        let following: [CMMotionActivity?] = activities.dropFirst().map { Optional($0) } + [nil]
        for (current, next) in zip(activities, following) {
            guard current.confidence != .low else { continue }
            let until = next?.startDate ?? end
            let duration = max(0, min(until, end).timeIntervalSince(max(current.startDate, start)))
            let kind: TripLearning.MotionKind? = current.automotive ? .automotive
                : current.cycling ? .cycling
                : current.running ? .running
                : current.walking ? .walking : nil
            if let kind { totals[kind, default: 0] += duration }
        }
        return totals
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        store = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(store) else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
#endif

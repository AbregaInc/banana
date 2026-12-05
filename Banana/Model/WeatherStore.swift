import Foundation
import Combine
import WeatherKit
import CoreLocation
import MapKit

struct HourlyWeather: Identifiable, Hashable, Codable, Sendable {
    let date: Date
    let hour: Int
    let tempF: Double
    let feelsF: Double
    let precip: Double
    let windMph: Double
    let humidity: Double
    let symbol: String
    let condition: String
    var id: Date { date }
}

struct DayForecast: Identifiable, Hashable, Sendable {
    let date: Date
    let hours: [HourlyWeather]
    let highF: Double
    let lowF: Double
    let sunrise: Date?
    let sunset: Date?
    let symbol: String
    let condition: String
    let timeZone: TimeZone
    var id: Date { date }

    var calendar: Calendar {
        var cal = Calendar.current
        cal.timeZone = timeZone
        return cal
    }

    func hour(at date: Date) -> HourlyWeather? {
        let target = calendar.component(.hour, from: date)
        return hours.first { $0.hour == target } ?? hours.first
    }
}

extension DayForecast: Codable {
    private enum CodingKeys: String, CodingKey {
        case date, hours, highF, lowF, sunrise, sunset, symbol, condition, tzIdentifier, tzSeconds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let identifier = try c.decodeIfPresent(String.self, forKey: .tzIdentifier)
        let seconds = try c.decodeIfPresent(Int.self, forKey: .tzSeconds)
        let zone = identifier.flatMap(TimeZone.init(identifier:))
            ?? seconds.flatMap(TimeZone.init(secondsFromGMT:))
            ?? .current
        self.init(date: try c.decode(Date.self, forKey: .date),
                  hours: try c.decode([HourlyWeather].self, forKey: .hours),
                  highF: try c.decode(Double.self, forKey: .highF),
                  lowF: try c.decode(Double.self, forKey: .lowF),
                  sunrise: try c.decodeIfPresent(Date.self, forKey: .sunrise),
                  sunset: try c.decodeIfPresent(Date.self, forKey: .sunset),
                  symbol: try c.decode(String.self, forKey: .symbol),
                  condition: try c.decode(String.self, forKey: .condition),
                  timeZone: zone)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(date, forKey: .date)
        try c.encode(hours, forKey: .hours)
        try c.encode(highF, forKey: .highF)
        try c.encode(lowF, forKey: .lowF)
        try c.encodeIfPresent(sunrise, forKey: .sunrise)
        try c.encodeIfPresent(sunset, forKey: .sunset)
        try c.encode(symbol, forKey: .symbol)
        try c.encode(condition, forKey: .condition)
        try c.encode(timeZone.identifier, forKey: .tzIdentifier)
        try c.encode(timeZone.secondsFromGMT(), forKey: .tzSeconds)
    }
}

@MainActor
final class WeatherStore: NSObject, ObservableObject {
    static let shared = WeatherStore()

    @Published private(set) var days: [DayForecast] = []
    @Published private(set) var placeName: String?
    @Published private(set) var source: String = ""
    @Published private(set) var attribution: Attribution?

    struct Attribution: Equatable {
        let markLight: URL
        let markDark: URL
        let legalPage: URL
        let serviceName: String
    }
    @Published private(set) var lastError: String?
    private(set) var debugStatus: String = "not run"

    var hourly: [HourlyWeather] { forecast(for: Date())?.hours ?? [] }

    func forecast(for day: Date) -> DayForecast? {
        days.first { Calendar.current.isDate($0.date, inSameDayAs: day) }
    }

    struct GridKey: Hashable, Sendable {
        let lat: Int, lon: Int
        init(_ c: CLLocationCoordinate2D) { lat = Int((c.latitude * 4).rounded()); lon = Int((c.longitude * 4).rounded()) }
    }
    private struct Cell: Sendable {
        var days: [DayForecast]
        var fetchedAt: Date
        var placeName: String?
        var lat: Double
        var lon: Double
        var hoursByEpochHour: [Int64: HourlyWeather]

        init(days: [DayForecast], fetchedAt: Date, placeName: String?, lat: Double, lon: Double) {
            self.days = days
            self.fetchedAt = fetchedAt
            self.placeName = placeName
            self.lat = lat
            self.lon = lon
            hoursByEpochHour = days.flatMap(\.hours).reduce(into: [:]) { index, hour in
                index[Int64((hour.date.timeIntervalSince1970 / 3600).rounded())] = hour
            }
        }
    }
    private var cache: [GridKey: Cell] = [:]
    private static let maxCells = 8

    weak var smart: SmartScheduleStore?
    private var travelEvents: [TravelEvent] = []
    private var travelEventsLoaded = false

    private struct SegKey: Hashable { let day: Date; let startHour: Int; let endHour: Int }
    private var segmentMemo: [SegKey: [LocationSegment]] = [:]
    func segments(for day: Date, startHour: Int = 6, endHour: Int = 22) -> [LocationSegment] {
        let key = SegKey(day: Calendar.current.startOfDay(for: day), startHour: startHour, endHour: endHour)
        if let cached = segmentMemo[key] { return cached }
        let segs = LocationTimeline.segments(for: day, travelEvents: travelEvents,
                                             currentLocation: lastCoordinate, startHour: startHour, endHour: endHour)
        segmentMemo[key] = segs
        return segs
    }

    private func sample(_ coord: CLLocationCoordinate2D, at instant: Date) -> HourlyWeather? {
        guard let cell = cache[GridKey(coord)] else { return nil }
        let hour = Int64((instant.timeIntervalSince1970 / 3600).rounded())
        let candidates = [hour, hour - 1, hour + 1].compactMap { cell.hoursByEpochHour[$0] }
        guard let nearest = candidates.min(by: {
            abs($0.date.timeIntervalSince(instant)) < abs($1.date.timeIntervalSince(instant))
        }) else { return nil }
        return abs(nearest.date.timeIntervalSince(instant)) < 5400 ? nearest : nil
    }

    func located(at instant: Date) -> (days: [DayForecast], placeName: String?) {
        let day = Calendar.current.startOfDay(for: instant)
        if let seg = segments(for: day).first(where: { instant >= $0.start && instant < $0.end }),
           let place = seg.place, let cell = cache[GridKey(place.coordinate)] {
            return (cell.days, place.placeName)
        }
        return (days, placeName)
    }

    func tempF(lat: Double, lon: Double, at instant: Date) -> Int? {
        sample(CLLocationCoordinate2D(latitude: lat, longitude: lon), at: instant).map { Int($0.tempF.rounded()) }
    }

    #if BANANA_MODULE_WORKOUTS
    func outdoorConditions(lat: Double, lon: Double, at instant: Date) -> OutdoorConditions? {
        guard let hour = sample(CLLocationCoordinate2D(latitude: lat, longitude: lon), at: instant) else { return nil }
        return OutdoorConditions(temperatureF: hour.tempF, humidity: hour.humidity, condition: hour.condition)
    }
    #endif

    struct RainOutlook: Equatable {
        let startsAt: Date
        let peakChance: Int
        let condition: String
    }

    func rainOutlook(from start: Date, to end: Date, minimumChance: Double = 0.4) -> RainOutlook? {
        guard end > start else { return nil }
        let wet = hourly.filter { $0.date >= start && $0.date <= end && $0.precip >= minimumChance }
        guard let first = wet.min(by: { $0.date < $1.date }),
              let peak = wet.max(by: { $0.precip < $1.precip }) else { return nil }
        return RainOutlook(startsAt: first.date,
                           peakChance: Int((peak.precip * 100).rounded()),
                           condition: peak.condition)
    }

    private var service: WeatherService { .shared }
    private lazy var locationManager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyReduced
        return manager
    }()
    private var locationCont: CheckedContinuation<CLLocation?, Never>?
    private var coordinate: CLLocationCoordinate2D?

    override init() {
        super.init()
        loadSnapshot()
        locationWatch = LocationAccess.shared.$standing.sink { [weak self] standing in
            Task { @MainActor in self?.locationStanding(became: standing) }
        }
    }

    private var locationWatch: AnyCancellable?
    private var lastStanding: LocationUse.Standing = .unknown

    private func locationStanding(became standing: LocationUse.Standing) {
        let before = lastStanding
        lastStanding = standing
        guard standing == .allowed, before == .notAsked || before == .refused else { return }
        Task { await refresh() }
    }

    private struct CellSnap: Codable { var lat: Double; var lon: Double; var days: [DayForecast]; var fetchedAt: Date; var placeName: String? }
    private struct Snapshot: Codable {
        var cells: [CellSnap]
        var homeLat: Double?
        var homeLon: Double?
        var placeName: String?
        var fetchedAt: Date
    }
    private struct LegacySnapshot: Codable {
        var days: [DayForecast]; var fetchedAt: Date; var latitude: Double?; var longitude: Double?; var placeName: String?
    }

    private static let snapshotURL: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("weather-snapshot.json")
    }()

    private func loadSnapshot() {
        guard days.isEmpty, let data = try? Data(contentsOf: Self.snapshotURL) else { return }
        if let snap = try? JSONDecoder().decode(Snapshot.self, from: data) {
            for c in snap.cells.sorted(by: { $0.fetchedAt > $1.fetchedAt }).prefix(Self.maxCells) {
                let coord = CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon)
                cache[GridKey(coord)] = Cell(days: c.days, fetchedAt: c.fetchedAt, placeName: c.placeName, lat: c.lat, lon: c.lon)
            }
            lastFetch = snap.fetchedAt
            placeName = placeName ?? snap.placeName
            if let lat = snap.homeLat, let lon = snap.homeLon {
                lastCoordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                days = cache[GridKey(lastCoordinate!)]?.days ?? cache.values.first?.days ?? []
            } else {
                days = cache.values.first?.days ?? []
            }
        } else if let legacy = try? JSONDecoder().decode(LegacySnapshot.self, from: data) {
            days = legacy.days
            lastFetch = legacy.fetchedAt
            placeName = placeName ?? legacy.placeName
            if let lat = legacy.latitude, let lon = legacy.longitude {
                let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                lastCoordinate = coord
                cache[GridKey(coord)] = Cell(days: legacy.days, fetchedAt: legacy.fetchedAt, placeName: legacy.placeName, lat: lat, lon: lon)
            }
        }
        LaunchClock.mark("weather.snapshot")
    }

    private func saveSnapshot() {
        let cells = cache.values.sorted(by: { $0.fetchedAt > $1.fetchedAt }).prefix(Self.maxCells)
            .map { CellSnap(lat: $0.lat, lon: $0.lon, days: $0.days, fetchedAt: $0.fetchedAt, placeName: $0.placeName) }
        let snap = Snapshot(cells: cells, homeLat: lastCoordinate?.latitude, homeLon: lastCoordinate?.longitude,
                            placeName: placeName, fetchedAt: lastFetch ?? Date())
        let url = Self.snapshotURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snap) { try? data.write(to: url, options: .atomic) }
        }
    }

    private var lastFetch: Date?
    private var lastCoordinate: CLLocationCoordinate2D?
    private static let ttl: TimeInterval = 15 * 60
    private var refreshTask: Task<Void, Never>?

    func refreshIfStale() async {
        if let lastFetch, !days.isEmpty, travelEventsLoaded, Date().timeIntervalSince(lastFetch) < Self.ttl {
            return
        }
        await refresh()
    }

    func refresh() async {
        #if DEBUG
        if source == "Preview" { return }
        #endif
        if let refreshTask {
            await refreshTask.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.refreshTask = nil }
            await self.performRefresh()
        }
        refreshTask = task
        await task.value
    }

    private func performRefresh() async {
        guard let location = await currentLocation() else { return }
        coordinate = location.coordinate
        lastFetch = Date()
        var changed = false
        let previousHomeKey = lastCoordinate.map(GridKey.init)
        lastCoordinate = location.coordinate

        let excluded = smart?.settings.excludedCalendarIDs ?? []
        let cal = Calendar.current
        let winStart = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: Date())) ?? Date()
        let winEnd = cal.date(byAdding: .day, value: 8, to: cal.startOfDay(for: Date())) ?? Date()
        travelEvents = await GoogleCalendarService.shared.windowFetch(
            from: winStart, to: winEnd, excluding: excluded).window.travelEvents
        travelEventsLoaded = true
        segmentMemo.removeAll()

        let homeKey = GridKey(location.coordinate)
        if homeKey != previousHomeKey { changed = true }
        var needed: [(key: GridKey, coord: CLLocationCoordinate2D, zone: TimeZone, name: String?)] =
            [(homeKey, location.coordinate, .current, placeName)]
        for offset in 0..<8 {
            guard let day = cal.date(byAdding: .day, value: offset, to: Date()) else { continue }
            for seg in segments(for: day) {
                guard let p = seg.place else { continue }
                let k = GridKey(p.coordinate)
                if !needed.contains(where: { $0.key == k }) { needed.append((k, p.coordinate, p.timeZone, p.placeName)) }
            }
        }
        if needed.count > Self.maxCells {
            PlaybackDiagnostics.shared.log("weather cells capped", "kept \(Self.maxCells) of \(needed.count)")
            needed = Array(needed.prefix(Self.maxCells))
        }

        var resolvedSource = source
        var resolvedError: String?
        let missing = needed.filter {
            guard let cell = cache[$0.key] else { return true }
            return Date().timeIntervalSince(cell.fetchedAt) >= Self.ttl
        }
        var remaining = missing
        if let homeIndex = remaining.firstIndex(where: { $0.key == homeKey }) {
            let item = remaining.remove(at: homeIndex)
            let result = await fetchCell(item.coord, zone: item.zone, name: item.name)
            if let cell = result.cell { cache[item.key] = cell; changed = true }
            if let fetchedSource = result.source { resolvedSource = fetchedSource }
            if let error = result.error { resolvedError = error }
        }
        await withTaskGroup(of: (GridKey, Cell?, String?, String?).self) { group in
            var next = remaining.makeIterator()
            func enqueueNext() {
                guard let item = next.next() else { return }
                group.addTask { [self] in
                    let result = await fetchCell(item.coord, zone: item.zone, name: item.name)
                    return (item.key, result.cell, result.source, result.error)
                }
            }
            for _ in 0..<min(3, remaining.count) { enqueueNext() }
            while let (key, cell, fetchedSource, error) = await group.next() {
                if let cell { cache[key] = cell; changed = true }
                if let fetchedSource { resolvedSource = fetchedSource }
                if let error { resolvedError = error }
                enqueueNext()
            }
        }
        if pruneCache(preferred: Set(needed.map(\.key))) { changed = true }

        if let home = cache[homeKey] {
            if days != home.days { days = home.days }
        }
        if source != resolvedSource { source = resolvedSource }
        if lastError != resolvedError { lastError = resolvedError }
        let placeNameWasNil = placeName == nil
        await resolvePlaceName(location)
        if placeNameWasNil && placeName != nil { changed = true }
        if changed { saveSnapshot() }
    }

    private func fetchCell(_ coord: CLLocationCoordinate2D, zone: TimeZone, name: String?)
        async -> (cell: Cell?, source: String?, error: String?) {
        #if targetEnvironment(simulator)
        return (nil, nil, "Apple Weather doesn't answer in the Simulator")
        #else
        let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        do {
            let days = try await weatherKitForecast(for: loc, zone: zone)
            return (Cell(days: days, fetchedAt: Date(), placeName: name,
                         lat: coord.latitude, lon: coord.longitude), "Apple Weather", nil)
        } catch {
            return (nil, nil, error.localizedDescription)
        }
        #endif
    }

    @discardableResult
    private func pruneCache(preferred: Set<GridKey>) -> Bool {
        guard cache.count > Self.maxCells else { return false }
        let victims = cache.keys.sorted {
            let leftPreferred = preferred.contains($0), rightPreferred = preferred.contains($1)
            if leftPreferred != rightPreferred { return !leftPreferred }
            return (cache[$0]?.fetchedAt ?? .distantPast) < (cache[$1]?.fetchedAt ?? .distantPast)
        }
        for key in victims.prefix(cache.count - Self.maxCells) { cache[key] = nil }
        return true
    }

    private func weatherKitForecast(for location: CLLocation, zone: TimeZone) async throws -> [DayForecast] {
        let weather = try await service.weather(for: location)
        if attribution == nil, let a = try? await service.attribution {
            attribution = Attribution(markLight: a.combinedMarkLightURL, markDark: a.combinedMarkDarkURL,
                                      legalPage: a.legalPageURL, serviceName: a.serviceName)
        }
        var cal = Calendar.current
        cal.timeZone = zone

        var byDay: [Date: [HourlyWeather]] = [:]
        for h in weather.hourlyForecast.forecast {
            let day = cal.startOfDay(for: h.date)
            byDay[day, default: []].append(
                HourlyWeather(date: h.date,
                              hour: cal.component(.hour, from: h.date),
                              tempF: h.temperature.converted(to: .fahrenheit).value,
                              feelsF: h.apparentTemperature.converted(to: .fahrenheit).value,
                              precip: max(0, min(1, h.precipitationChance)),
                              windMph: h.wind.speed.converted(to: .milesPerHour).value,
                              humidity: max(0, min(1, h.humidity)),
                              symbol: h.symbolName,
                              condition: h.condition.description)
            )
        }

        return weather.dailyForecast.forecast.compactMap { day -> DayForecast? in
            let start = cal.startOfDay(for: day.date)
            guard let hours = byDay[start], !hours.isEmpty else { return nil }
            return DayForecast(date: start,
                               hours: hours.sorted { $0.date < $1.date },
                               highF: day.highTemperature.converted(to: .fahrenheit).value,
                               lowF: day.lowTemperature.converted(to: .fahrenheit).value,
                               sunrise: day.sun.sunrise,
                               sunset: day.sun.sunset,
                               symbol: day.symbolName,
                               condition: day.condition.description,
                               timeZone: zone)
        }
    }

    private func resolvePlaceName(_ location: CLLocation) async {
        guard placeName == nil else { return }
        guard let request = MKReverseGeocodingRequest(location: location),
              let item = try? await request.mapItems.first else { return }
        if placeName != item.name { placeName = item.name }
    }

    private func currentLocation() async -> CLLocation? {
        guard LocationUse.unprompted(await LocationAccess.shared.settled()) == .fetch else { return nil }
        if let cached = locationManager.location { return cached }
        return await withCheckedContinuation { cont in
            locationCont = cont
            locationManager.requestLocation()
        }
    }

    private func finishLocation(_ location: CLLocation?) {
        locationCont?.resume(returning: location)
        locationCont = nil
    }

    #if DEBUG
    func injectSampleForPreview() {
        cache = [:]
        segmentMemo = [:]
        travelEvents = []
        lastCoordinate = nil
        let calendar = Calendar.current
        let zone = TimeZone.current
        let today = calendar.startOfDay(for: Date())
        days = WeatherSample.week().enumerated().compactMap { dayOffset, sample in
            guard let start = calendar.date(byAdding: .day, value: dayOffset, to: today) else { return nil }
            let hours = sample.hours.compactMap { hour -> HourlyWeather? in
                guard let date = calendar.date(byAdding: .hour, value: hour.hour, to: start) else { return nil }
                return HourlyWeather(
                    date: date, hour: hour.hour, tempF: hour.tempF, feelsF: hour.tempF - 1,
                    precip: hour.precip, windMph: hour.windMph, humidity: hour.humidity,
                    symbol: hour.symbol, condition: hour.condition
                )
            }
            return DayForecast(
                date: start, hours: hours, highF: sample.highF, lowF: sample.lowF,
                sunrise: calendar.date(bySettingHour: 6, minute: 32, second: 0, of: start),
                sunset: calendar.date(bySettingHour: 16, minute: 41, second: 0, of: start),
                symbol: sample.symbol, condition: sample.condition, timeZone: zone
            )
        }
        placeName = "New York"
        source = "Preview"
        lastError = nil
    }
    #endif
}

extension WeatherStore: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways:
                if self.locationCont != nil { manager.requestLocation() }
            case .denied, .restricted:
                self.finishLocation(nil)
            default:
                break
            }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let loc = locations.last
        Task { @MainActor in self.finishLocation(loc) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finishLocation(nil) }
    }
}

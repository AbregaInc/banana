import Foundation
import MapKit
import CoreLocation

extension TransitMode {
    var directionsType: MKDirectionsTransportType {
        switch self {
        case .drive: return .automobile
        case .transit: return .transit
        case .walk: return .walking
        }
    }
}

@MainActor
final class TravelService {
    struct Estimate {
        let duration: TimeInterval
        let destination: CLLocationCoordinate2D
        var detail: TravelLegDetail
        let resolvedPlace: ResolvedPlace
    }

    struct ResolvedPlace {
        let coordinate: CLLocationCoordinate2D
        let name: String
        let confidence: PlaceConfidence
        let savedMode: TransitMode?
    }

    private static let maxRoutes = 1_024
    private static let routeTTL: TimeInterval = 3_600
    private static let maxGeocodes = 512
    private static let maxConcurrentMapKitRequests = 4

    private let routeCache = TravelCoalescingCache<String, TimeInterval>(
        maxEntries: TravelService.maxRoutes, ttl: TravelService.routeTTL)
    private let geocodeCache = TravelCoalescingCache<TravelGeocodeKey, TravelCoordinate>(
        maxEntries: TravelService.maxGeocodes, ttl: nil)
    private let mapKitLimiter = AsyncConcurrencyLimiter(limit: TravelService.maxConcurrentMapKitRequests)

    func travelTime(to meeting: MeetingInfo,
                    from home: CLLocationCoordinate2D,
                    settings: SmartScheduleSettings) async -> TimeInterval? {
        await estimate(to: meeting, from: home, settings: settings)?.duration
    }

    func resolvePlace(for meeting: MeetingInfo, near origin: CLLocationCoordinate2D,
                      saved: [SavedPlace]) async -> ResolvedPlace? {
        if let place = saved.place(for: meeting.address) {
            return ResolvedPlace(coordinate: place.coordinate, name: place.name,
                                 confidence: .saved, savedMode: place.mode)
        }
        if let coordinate = meeting.coordinate {
            return ResolvedPlace(coordinate: coordinate,
                                 name: meeting.address.map(PlaceQuery.shortName) ?? meeting.title,
                                 confidence: .exact, savedMode: nil)
        }
        guard let address = meeting.address, !address.isEmpty else { return nil }
        return await resolvePlace(address, near: origin, saved: saved)
    }

    func resolvePlace(_ text: String, near origin: CLLocationCoordinate2D,
                      saved: [SavedPlace]) async -> ResolvedPlace? {
        if let place = saved.place(for: text) {
            return ResolvedPlace(coordinate: place.coordinate, name: place.name,
                                 confidence: .saved, savedMode: place.mode)
        }
        guard !MeetingInfo.isDialIn(text), !MeetingInfo.isNonPhysicalPlaceholder(text) else { return nil }
        let key = TravelGeocodeKey(query: text, origin: TravelCoordinate(origin))
        guard let resolved = await geocodeCache.value(for: key, compute: {
            await self.geocode(text, near: origin).map { TravelCoordinate($0) }
        }) else {
            return nil
        }
        return ResolvedPlace(coordinate: resolved.clCoordinate, name: PlaceQuery.shortName(text),
                             confidence: PlaceQuery.looksLikeAddress(text) ? .address : .guessed,
                             savedMode: nil)
    }

    func candidates(for text: String, eventTitle: String? = nil, useModel: Bool = true,
                    near: CLLocationCoordinate2D, limit: Int = 12) async -> [PlaceCandidate] {
        let keywordHints = eventTitle.map(PlaceQuery.activityHints(forTitle:)) ?? []
        let modelHints: [String]?
        if let eventTitle {
            modelHints = useModel
                ? await PlaceHintModel.terms(title: eventTitle, location: text)
                : PlaceHintModel.cachedTerms(title: eventTitle, location: text)
        } else {
            modelHints = nil
        }
        let hints = PlaceSearchHints.merge(model: modelHints, keywords: keywordHints, location: text)
        if !hints.isEmpty {
            Log.travel.notice("[travel] searching \(text, privacy: .public) with \(hints.joined(separator: ", "), privacy: .public) (\(modelHints == nil ? "keywords" : "Apple Intelligence", privacy: .public))")
        }
        var queries = [text] + hints.map { "\(text) \($0)" }
        queries = queries.filter { !$0.isEmpty }
        let origin = CLLocation(latitude: near.latitude, longitude: near.longitude)
        let perQuery = await TravelConcurrency.map(
            queries,
            maxConcurrency: Self.maxConcurrentMapKitRequests
        ) { query in
            await self.searchCandidates(query: query, fallbackText: text, near: near, origin: origin)
        }
        let found = perQuery.flatMap { $0 }
        return Array(PlaceCandidate.ranked(found, for: text).prefix(limit))
    }

    private func searchCandidates(
        query: String,
        fallbackText: String,
        near: CLLocationCoordinate2D,
        origin: CLLocation
    ) async -> [PlaceCandidate] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = [.pointOfInterest, .address]
        request.region = MKCoordinateRegion(center: near, latitudinalMeters: 30_000, longitudinalMeters: 30_000)
        request.regionPriority = .required
        guard let response = await mapKitLimiter.withPermit({
            try? await MKLocalSearch(request: request).start()
        }) else { return [] }
        return response.mapItems.map { item in
            let c = item.location.coordinate
            return PlaceCandidate(
                name: item.name ?? PlaceQuery.shortName(fallbackText),
                subtitle: item.address?.shortAddress,
                latitude: c.latitude, longitude: c.longitude,
                distanceMeters: origin.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)),
                isPointOfInterest: item.pointOfInterestCategory != nil)
        }
    }

    func estimate(to meeting: MeetingInfo,
                  from origin: CLLocationCoordinate2D,
                  settings: SmartScheduleSettings) async -> Estimate? {
        guard meeting.hasPhysicalLocation,
              let place = await resolvePlace(for: meeting, near: origin, saved: settings.savedPlaces)
        else { return nil }
        let destination = place.coordinate
        let metres = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
            .distance(from: CLLocation(latitude: destination.latitude, longitude: destination.longitude))
        let mode = TravelModePolicy.mode(savedMode: place.savedMode, distanceMeters: metres, settings: settings)
        func estimate(_ mapSeconds: TimeInterval) -> Estimate {
            var seconds = mapSeconds
            var basis: String?
            if settings.learnFromTrips {
                let fromHome = settings.hasHome
                    && TripLearning.distance(origin, .init(latitude: settings.homeLatitude ?? 0,
                                                            longitude: settings.homeLongitude ?? 0)) < 300
                let key = fromHome ? TripLearning.nearestPlaceKey(to: destination, in: settings.learnedTravel) : nil
                let learned = TripLearning.adjusted(mapSeconds, mode: mode, placeKey: key, learned: settings.learnedTravel)
                seconds = learned.seconds
                switch learned.source {
                case .observed(let n): basis = "Usually \(Int((seconds / 60).rounded())) min, from \(n) trips"
                case .paced(let f): basis = "At your pace (\(String(format: "%.2g", f))\u{00D7} Apple Maps)"
                case .estimate: basis = nil
                }
            }
            var detail = TravelLegDetail(
                mode: mode, minutes: max(1, Int((seconds / 60).rounded(.up))),
                placeName: place.name,
                query: meeting.address,
                confidence: place.confidence,
                latitude: destination.latitude, longitude: destination.longitude)
            detail.basis = basis
            Self.log(meeting.title, at: meeting.start, detail, seconds: seconds, metres: metres)
            return Estimate(duration: seconds, destination: destination, detail: detail, resolvedPlace: place)
        }

        let key = TravelRouteCacheKey.estimate(
            from: origin,
            to: destination,
            arrival: meeting.start,
            mode: mode
        )
        guard let mapSeconds = await routeCache.value(for: key, compute: {
            #if DEBUG
            if CalendarRig.isRequested {
                return await CalendarRig.route(from: origin, to: destination)
            }
            #endif

            let request = MKDirections.Request()
            request.source = MKMapItem(location: CLLocation(latitude: origin.latitude, longitude: origin.longitude), address: nil)
            request.destination = MKMapItem(location: CLLocation(latitude: destination.latitude, longitude: destination.longitude), address: nil)
            request.transportType = mode.directionsType
            request.arrivalDate = meeting.start

            return await self.mapKitLimiter.withPermit {
                do {
                    let eta = try await MKDirections(request: request).calculateETA()
                    return eta.expectedTravelTime
                } catch {
                    Log.travel.notice("[travel] no route to \(meeting.title, privacy: .public) by \(mode.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    return nil
                }
            }
        }) else {
            return nil
        }
        return estimate(mapSeconds)
    }

    private static var lastLogged: [String: String] = [:]
    private static func log(_ title: String, at start: Date, _ detail: TravelLegDetail,
                            seconds: TimeInterval, metres: Double) {
        let line = "\(detail.mode.rawValue) \(Int(seconds))s \(Int(metres))m → \(detail.placeName ?? "?") (\(detail.confidence.rawValue))"
        let key = "\(title)|\(Int(start.timeIntervalSince1970))"
        guard lastLogged[key] != line else { return }
        if lastLogged.count > 500 { lastLogged.removeAll() }
        lastLogged[key] = line
        Log.travel.notice("[travel] \(title, privacy: .public): \(line, privacy: .public)")
        DiagnosticJournal.shared.record(
            operation: "travel.estimate", name: title,
            attributes: ["mode": detail.mode.rawValue, "seconds": "\(Int(seconds))",
                         "metres": "\(Int(metres))", "place": detail.placeName ?? "",
                         "confidence": detail.confidence.rawValue, "query": detail.query ?? ""])
    }

    func groundTime(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                    arriveBy: Date?, departAt: Date? = nil, mode: TransitMode) async -> TimeInterval? {
        let key = TravelRouteCacheKey.groundTime(
            from: from,
            to: to,
            arriveBy: arriveBy,
            departAt: departAt,
            mode: mode
        )
        return await routeCache.value(for: key, compute: {
            #if DEBUG
            if CalendarRig.isRequested {
                return await CalendarRig.route(from: from, to: to)
            }
            #endif

            let request = MKDirections.Request()
            request.source = MKMapItem(location: CLLocation(latitude: from.latitude, longitude: from.longitude), address: nil)
            request.destination = MKMapItem(location: CLLocation(latitude: to.latitude, longitude: to.longitude), address: nil)
            request.transportType = mode.directionsType
            if let arriveBy {
                request.arrivalDate = arriveBy
            } else if let departAt {
                request.departureDate = departAt
            }
            return await self.mapKitLimiter.withPermit {
                do {
                    let eta = try await MKDirections(request: request).calculateETA()
                    return eta.expectedTravelTime
                } catch {
                    return nil
                }
            }
        })
    }

    func geocode(_ address: String, near: CLLocationCoordinate2D? = nil) async -> CLLocationCoordinate2D? {
        #if DEBUG
        if CalendarRig.isRequested { return CalendarRig.place }
        #endif
        guard let request = MKGeocodingRequest(addressString: address) else { return nil }
        guard let items = await mapKitLimiter.withPermit({
            try? await request.mapItems
        }), !items.isEmpty else { return nil }
        guard let near else { return items.first?.location.coordinate }

        let origin = CLLocation(latitude: near.latitude, longitude: near.longitude)
        let ranked = items
            .map { ($0, origin.distance(from: CLLocation(latitude: $0.location.coordinate.latitude,
                                                         longitude: $0.location.coordinate.longitude))) }
            .sorted { $0.1 < $1.1 }
        guard let (best, metres) = ranked.first, metres < 300_000 else { return nil }
        return best.location.coordinate
    }
}

@MainActor
final class OneShotLocation: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation?, Never>?

    func current(timeout seconds: Double = 15) async -> CLLocation? {
        manager.delegate = self
        return await withCheckedContinuation { cont in
            self.continuation = cont
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.resume(nil)
            }
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
            case .notDetermined: manager.requestWhenInUseAuthorization()
            default: resume(nil)
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
            case .denied, .restricted: resume(nil)
            default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in resume(locations.first) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in resume(nil) }
    }

    private func resume(_ location: CLLocation?) {
        continuation?.resume(returning: location)
        continuation = nil
    }
}


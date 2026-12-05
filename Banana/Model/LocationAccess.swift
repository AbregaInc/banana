import Combine
import CoreLocation

@MainActor
final class LocationAccess: NSObject, ObservableObject {
    static let shared = LocationAccess()

    @Published private(set) var status: CLAuthorizationStatus = .notDetermined
    @Published private(set) var standing: LocationUse.Standing = .unknown

    private let manager = CLLocationManager()
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private override init() {
        super.init()
        manager.delegate = self
    }

    func ask() {
        manager.requestWhenInUseAuthorization()
    }

    func recheck() {
        nonisolated(unsafe) let manager = manager
        Task.detached(priority: .userInitiated) {
            let status = manager.authorizationStatus
            await MainActor.run { LocationAccess.shared.heard(status) }
        }
    }

    func settled(patience: Double = 5) async -> LocationUse.Standing {
        guard standing == .unknown else { return standing }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiting.append(continuation)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(patience))
                self?.release()
            }
        }
        return standing
    }

    private func release() {
        let continuations = waiting
        waiting = []
        continuations.forEach { $0.resume() }
    }

    static func standing(for status: CLAuthorizationStatus) -> LocationUse.Standing {
        switch status {
        case .notDetermined: return .notAsked
        case .denied, .restricted: return .refused
        case .authorizedAlways, .authorizedWhenInUse: return .allowed
        @unknown default: return .notAsked
        }
    }

    private func heard(_ status: CLAuthorizationStatus) {
        if self.status != status { self.status = status }
        let standing = Self.standing(for: status)
        if self.standing != standing { self.standing = standing }
        release()
    }
}

extension LocationAccess: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in self.heard(status) }
    }
}

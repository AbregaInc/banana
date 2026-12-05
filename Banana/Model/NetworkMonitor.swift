import Foundation
import Network

@MainActor
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    @Published private(set) var isExpensive = false
    @Published private(set) var isConstrained = false
    @Published private(set) var isOnline = true

    var onWiFiAvailable: (() -> Void)?

    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let wasExpensive = self.isExpensive
                self.isOnline = path.status == .satisfied
                self.isExpensive = path.isExpensive
                self.isConstrained = path.isConstrained
                if wasExpensive && !self.isExpensive && self.isOnline {
                    self.onWiFiAvailable?()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.boris.banana.network"))
    }

    var isCheap: Bool { isOnline && !isExpensive && !isConstrained }
}

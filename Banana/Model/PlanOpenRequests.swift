import Foundation

@MainActor
final class PlanOpenRequests: ObservableObject {
    static let shared = PlanOpenRequests()
    @Published var pending: BananaService.BookingPushTarget?

    func take(_ target: BananaService.BookingPushTarget) -> Bool {
        guard pending == target else { return false }
        pending = nil
        return true
    }
}

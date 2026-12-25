import Combine
import Foundation

extension BookingCenter {
    static let shared: BookingCenter = {
        let center = BookingCenter(signedIn: { BananaAccount.shared.isSignedIn }) {
            await BananaAccount.shared.bookingCall($0)
        }
        if !center.isPreview {
            center.accountWatch = BananaAccount.shared.$account.dropFirst().sink { [weak center] account in
                guard let center else { return }
                center.objectWillChange.send()
                center.accountChanged(to: account?.id, signedIn: BananaAccount.shared.isSignedIn)
            }
        }
        return center
    }()

    var suggestion: String? {
        guard handle == nil else { return nil }
        return state.suggested.first
            ?? BookingHandle.ideas(name: state.name, email: GoogleCalendarService.shared.accounts.first?.email).first
    }
}

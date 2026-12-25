import SwiftUI

extension View {
    func groupedCard() -> some View {
        padding(DS.Space.l).dsCard()
    }

    func groupedPage() -> some View {
        background(Color(uiColor: .systemGroupedBackground))
    }
}

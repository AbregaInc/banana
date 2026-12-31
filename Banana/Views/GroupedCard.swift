import SwiftUI

extension View {
    func groupedCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(DS.Space.l).dsCard()
    }

    func groupedPage() -> some View {
        background(Color(uiColor: .systemGroupedBackground))
    }
}

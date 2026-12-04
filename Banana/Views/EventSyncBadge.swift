import SwiftUI

struct EventSyncBadge: View {
    let state: OccurrenceSyncState

    var body: some View {
        Image(systemName: state.symbolName)
            .font(.system(size: state == .failed ? 11 : 9, weight: .bold))
            .foregroundStyle(state == .failed ? Color.white : Color.secondary)
            .padding(state == .failed ? 3 : 2)
            .background {
                if state == .failed {
                    Circle().fill(DS.Palette.danger)
                }
            }
            .padding(2)
            .accessibilityLabel(state == .failed ? "Not saved" : "Saving")
            .accessibilityIdentifier("event.sync.\(state.rawValue)")
    }
}


#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import SwiftUI

struct MessagesRowActions: ViewModifier {
    let unread: Bool
    let lane: MessagesInboxLane
    let enabled: Bool
    let mark: () -> Void
    let done: () -> Void
    let snooze: (Date) -> Void
    let move: () -> Void
    @State private var choosingTime = false

    private var markButton: some View {
        Button(unread ? "Mark read" : "Mark unread", systemImage: unread ? "envelope.open" : "envelope.badge", action: mark)
    }

    private var doneButton: some View {
        Button("Archive", systemImage: "archivebox", action: done)
    }

    @ViewBuilder private var times: some View {
        ForEach(MailTimePresets.snoozeRows(now: Date())) { preset in
            Button(preset.title) { snooze(preset.date) }
        }
    }

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .contextMenu {
                if enabled {
                    markButton
                    doneButton
                    Menu("Snooze", systemImage: "clock") { times }
                    Divider()
                    Button("Move to " + lane.other.title, systemImage: "tray", action: move)
                }
            }
            #if os(iOS)
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                markButton.tint(.blue)
                Button("Snooze", systemImage: "clock") { choosingTime = true }.tint(.orange)
            }
            .swipeActions(edge: .trailing) { doneButton.tint(.green) }
            .confirmationDialog("Snooze until", isPresented: $choosingTime) { times }
            #endif
    }
}
#endif

import SwiftUI

struct CalendarEventAccessibility: ViewModifier {
    let occurrence: Occurrence
    let timeRange: String
    let activate: () -> Void
    var conflict = false
    var selected = false

    static let enabled: Bool = {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("--calendar-reference-mac-event-accessibility")
        #else
        true
        #endif
    }()

    static func state(of occurrence: Occurrence, conflict: Bool = false) -> String {
        var parts = occurrence.calendarStatus(conflict: conflict).descriptions(overdue: occurrence.isOverdueReminder)
        if occurrence.meeting?.othersAllDeclined == true { parts.append("Everyone else declined") }
        switch occurrence.syncState {
        case .syncing?: parts.append("Saving")
        case .failed?: parts.append(occurrence.pendingWriteID == nil ? "Save failed" : "Save failed, retry available")
        case nil:
            if occurrence.pendingWriteID != nil { parts.append("Awaiting calendar refresh") }
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder func body(content: Content) -> some View {
        if Self.enabled {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(occurrence.title), \(timeRange)")
                .accessibilityValue(Self.state(of: occurrence, conflict: conflict))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { activate() }
                .accessibilityActions {
                    if occurrence.behavior == .task, occurrence.reminderID != nil {
                        Button(occurrence.completed ? "Mark not done" : "Mark done") { TaskTick.toggle(occurrence) }
                    }
                }
                .accessibilityIdentifier("mac.week.occurrence.\(occurrence.id)")
        } else {
            content
                .accessibilityLabel("\(occurrence.title), \(timeRange)")
                .accessibilityIdentifier("mac.week.occurrence.\(occurrence.id)")
        }
    }
}

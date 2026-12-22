import SwiftUI

struct EventAlertPickers: View {
    enum Mode {
        case create
        case edit
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var first: Int
    @Binding var second: Int
    var identifier = "event"
    var mode: Mode = .create

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            pickers.pickerStyle(.inline)
        } else {
            pickers
        }
    }

    @ViewBuilder private var pickers: some View {
        let alerts = EventAlertPresentation(first: first, second: second)
        EventSchedulingPicker(
            title: "Alert",
            selection: $first,
            choices: mode == .create ? EventAlertPresentation.newFirstChoices : EventAlertPresentation.editFirstChoices
        ) {
            Text(mode == .create
                 ? EventAlertPresentation.title(for: $0, empty: alerts.emptyFirstChoice)
                 : EventAlertPresentation.title(for: $0))
        }
        .accessibilityIdentifier("\(identifier).alert")
        if mode == .create || alerts.showsSecondInEditor {
            EventSchedulingPicker(
                title: "Second alert",
                selection: $second,
                choices: EventAlertPresentation.secondChoices
            ) {
                Text(EventAlertPresentation.title(for: $0))
            }
            .accessibilityIdentifier("\(identifier).secondAlert")
        }
        if let notice = alerts.notice {
            Text(notice)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(alerts.hasMatchingTimes ? "\(identifier).matchingAlerts" : "\(identifier).secondAlertOnly")
        }
    }
}

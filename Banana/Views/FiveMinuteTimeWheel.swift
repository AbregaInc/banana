import Foundation

enum FiveMinuteGrid {
    static func snapped(_ date: Date, calendar: Calendar = .current) -> Date {
        let minute = calendar.component(.minute, from: date)
        let snappedMinute = Int((Double(minute) / 5).rounded()) * 5
        let topOfHour = calendar.date(
            bySettingHour: calendar.component(.hour, from: date),
            minute: 0,
            second: 0,
            of: date) ?? date
        return calendar.date(byAdding: .minute, value: snappedMinute, to: topOfHour) ?? date
    }

    static func stepped(from old: Date, to new: Date, calendar: Calendar = .current) -> Date {
        let deltaSeconds = new.timeIntervalSince(old)
        let deltaMinutes = Int((deltaSeconds / 60).rounded())
        let start = snapped(old, calendar: calendar)
        if deltaMinutes == 1 {
            return calendar.date(byAdding: .minute, value: 5, to: start) ?? new
        }
        if deltaMinutes == -1 {
            return calendar.date(byAdding: .minute, value: -5, to: start) ?? new
        }
        let before = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: old)
        let after = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: new)
        let sameHour = before.year == after.year && before.month == after.month
            && before.day == after.day && before.hour == after.hour
        if sameHour, let was = before.minute, let now = after.minute {
            switch now - was {
            case -59: return calendar.date(byAdding: .minute, value: 5, to: start) ?? new
            case 59: return calendar.date(byAdding: .minute, value: -5, to: start) ?? new
            default: break
            }
        }
        return snapped(new, calendar: calendar)
    }
}

#if os(iOS)
import SwiftUI
import UIKit

struct FiveMinuteTimeWheel: UIViewRepresentable {
    enum Mode {
        case hourAndMinuteOnly
        case fullDate
    }

    @Binding var selection: Date
    let mode: Mode
    var style: UIDatePickerStyle = .wheels
    var minimum: Date?
    var maximum: Date?

    func makeUIView(context: Context) -> UIDatePicker {
        let picker = UIDatePicker()
        picker.datePickerMode = mode == .fullDate ? .dateAndTime : .time
        picker.preferredDatePickerStyle = style
        picker.minuteInterval = 5
        picker.setContentHuggingPriority(.required, for: .horizontal)
        picker.setContentCompressionResistancePriority(.required, for: .horizontal)
        picker.addTarget(
            context.coordinator,
            action: #selector(Coordinator.changed(_:)),
            for: .valueChanged)
        return picker
    }

    func updateUIView(_ picker: UIDatePicker, context: Context) {
        context.coordinator.parent = self
        picker.isEnabled = context.environment.isEnabled
        picker.minimumDate = minimum
        picker.maximumDate = maximum
        if abs(picker.date.timeIntervalSince(selection)) >= 1 {
            picker.date = selection
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIDatePicker, context: Context) -> CGSize? {
        guard style == .compact else { return nil }
        let fitted = uiView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let proposedWidth = proposal.width ?? fitted.width
        let width = min(max(fitted.width, 96), max(96, proposedWidth))
        return CGSize(width: width, height: fitted.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject {
        var parent: FiveMinuteTimeWheel
        init(_ parent: FiveMinuteTimeWheel) { self.parent = parent }

        @objc func changed(_ sender: UIDatePicker) {
            switch parent.mode {
            case .fullDate:
                parent.selection = sender.date
            case .hourAndMinuteOnly:
                let calendar = Calendar.current
                let time = calendar.dateComponents([.hour, .minute], from: sender.date)
                if let merged = calendar.date(
                    bySettingHour: time.hour ?? 0,
                    minute: time.minute ?? 0,
                    second: 0,
                    of: parent.selection) {
                    parent.selection = merged
                }
            }
        }
    }
}
#endif

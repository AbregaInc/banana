#if BANANA_MODULE_FOOD
import SwiftUI

enum SupplementActions {
    @MainActor
    static func deferDelete(_ supplement: SupplementSchedule, in wellness: WellnessStore) {
        Task {
            await ToastCenter.shared.deferRemoval(
                id: supplement.id.uuidString,
                message: "Deleted \u{201C}\(supplement.name)\u{201D}",
                failure: { "Couldn\u{2019}t delete: \($0)" }
            ) {
                wellness.deleteSupplement(supplement.id)
                return nil
            }
        }
    }
}

struct SupplementDoseRow: View {
    let title: String
    let subtitle: String
    let status: SupplementLog.Status?
    let isDue: Bool
    let toggleAccessibilityLabel: String
    var editAccessibilityIdentifier: String? = nil
    let onToggle: () -> Void
    let onEdit: () -> Void

    private var isTaken: Bool { status == .taken }

    var body: some View {
        HStack(spacing: DS.Space.m) {
            Button(action: onToggle) {
                if isTaken {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color.white, DS.Palette.success)
                } else {
                    Image(systemName: "circle")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
            .iconButton()
            .tint(.secondary)
            .accessibilityLabel(toggleAccessibilityLabel)
            Button(action: onEdit) {
                HStack(spacing: DS.Space.m) {
                    VStack(alignment: .leading, spacing: DS.Space.hair) {
                        Text(title)
                        Text(subtitle)
                            .font(.caption.weight(isDue ? .semibold : .regular))
                            .foregroundStyle(isDue ? DS.Palette.warning : Color.secondary)
                    }
                    Spacer()
                    if status == .skipped {
                        Text("Skipped").font(.caption).foregroundStyle(.secondary)
                    }
                    #if !os(macOS)
                    RowChevron()
                    #endif
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(OptionalAccessibilityIdentifier(identifier: editAccessibilityIdentifier))
        }
        .accessibilityElement(children: .contain)
        .accessibilityValue(isDue ? "Due" : "")
        .accessibilityIdentifier(isDue ? "taken.row.due" : "taken.row")
    }
}

private struct OptionalAccessibilityIdentifier: ViewModifier {
    let identifier: String?

    func body(content: Content) -> some View {
        if let identifier {
            content.accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}

struct SupplementKindSection: View {
    @Binding var kind: SupplementSchedule.Kind

    var body: some View {
        Section {
            #if os(macOS)
            Picker("Type", selection: $kind) {
                ForEach(SupplementSchedule.Kind.allCases, id: \.self) { kind in
                    Text(kind.label).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("wellness.supplementKind")
            #else
            Picker("Kind", selection: $kind) {
                ForEach(SupplementSchedule.Kind.allCases, id: \.self) { kind in
                    Text(kind.label).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .accessibilityIdentifier("wellness.supplementKind")
            #endif
        }
    }
}

struct SupplementWhenSection: View {
    @Binding var anchor: TimingAnchor?
    @Binding var time: Date
    @Binding var enabled: Bool
    let others: [TimingAnchor.Moment]

    var body: some View {
        Section("When") {
            TimingFields(anchor: $anchor, time: $time, others: others, modeLabel: "Schedule")
            Toggle("Reminder", isOn: $enabled)
        }
    }
}
#endif

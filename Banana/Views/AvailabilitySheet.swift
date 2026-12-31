import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

@propertyWrapper
private struct StoredAvailability: DynamicProperty {
    @AppStorage(AvailabilityPreferences.Key.durationMinutes) private var duration = AvailabilityPreferences.defaultDurationMinutes
    @AppStorage(AvailabilityPreferences.Key.dayCount) private var days = AvailabilityPreferences.defaultDayCount
    @AppStorage(AvailabilityPreferences.Key.dayStartMinutes) private var start = AvailabilityPreferences.defaultDayStartMinutes
    @AppStorage(AvailabilityPreferences.Key.dayEndMinutes) private var end = AvailabilityPreferences.defaultDayEndMinutes
    @AppStorage(AvailabilityPreferences.Key.includeWeekends) private var weekends = AvailabilityPreferences.defaultIncludeWeekends
    @AppStorage(AvailabilityPreferences.Key.bufferMinutes) private var buffer = AvailabilityPreferences.defaultBufferMinutes

    var wrappedValue: AvailabilityRequest {
        get {
            AvailabilityPreferences.request(durationMinutes: duration, dayCount: days, dayStartMinutes: start,
                                            dayEndMinutes: end, includeWeekends: weekends, bufferMinutes: buffer)
        }
        nonmutating set {
            let old = wrappedValue
            if newValue.duration != old.duration { duration = Int(newValue.duration / 60) }
            if newValue.dayCount != old.dayCount { days = newValue.dayCount }
            if newValue.dayStartMinutes != old.dayStartMinutes { start = newValue.dayStartMinutes }
            if newValue.dayEndMinutes != old.dayEndMinutes { end = newValue.dayEndMinutes }
            if newValue.includeWeekends != old.includeWeekends { weekends = newValue.includeWeekends }
            if newValue.buffer != old.buffer { buffer = Int(newValue.buffer / 60) }
        }
    }

    var projectedValue: Binding<AvailabilityRequest> {
        Binding(get: { wrappedValue }, set: { wrappedValue = $0 })
    }
}

@MainActor
struct AvailabilityControls {
    let request: Binding<AvailabilityRequest>

    var length: some View {
        Picker("Meeting length", selection: request.duration) {
            ForEach(AvailabilityPreferences.durationOptions, id: \.self) {
                Text(DS.duration(minutes: Double($0))).tag(TimeInterval($0 * 60))
            }
        }
        .tint(.secondary)
    }

    var days: some View {
        Picker("Look ahead", selection: request.dayCount) {
            ForEach(AvailabilityPreferences.dayCountOptions, id: \.self) {
                Text(BookingText.horizon($0)).tag($0)
            }
        }
        .tint(.secondary)
    }

    var weekends: some View {
        Toggle("Include weekends", isOn: request.includeWeekends)
    }

    @ViewBuilder var hours: some View {
        clock("From", value: request.dayStartMinutes, choices: AvailabilityPreferences.dayStartMinutesOptions)
        clock("Until", value: request.dayEndMinutes, choices: AvailabilityPreferences.dayEndMinutesOptions)
        Picker("Gap around meetings", selection: request.buffer) {
            ForEach(AvailabilityPreferences.bufferOptions, id: \.self) {
                Text(BookingText.buffer($0)).tag(TimeInterval($0 * 60))
            }
        }
        .tint(.secondary)
    }

    private func clock(_ label: LocalizedStringKey, value: Binding<Int>, choices: [Int]) -> some View {
        Picker(label, selection: value) {
            ForEach(choices, id: \.self) { Text(Self.clockLabel($0)).tag($0) }
        }
        .tint(.secondary)
    }

    static func clockLabel(_ minutes: Int) -> String {
        ClockTime.date(minutes: minutes).formatted(date: .omitted, time: .shortened)
    }

    var summary: String {
        let options = request.wrappedValue
        let hours = Self.clockLabel(options.dayStartMinutes) + " – " + Self.clockLabel(options.dayEndMinutes)
        return BookingText.horizon(options.dayCount) + " · " + hours
    }

    func apply(_ relaxation: AvailabilityRelaxation) {
        request.wrappedValue = relaxation.applying(to: request.wrappedValue)
    }
}

private struct AvailabilityPreview: View {
    let controls: AvailabilityControls
    let slots: [DateInterval]
    let text: String

    init(controls: AvailabilityControls, occurrences: [Occurrence]) {
        self.controls = controls
        let request = controls.request.wrappedValue
        slots = AvailabilityFinder.freeSlots(busy: occurrences.compactMap(\.planBusyInterval), request: request,
                                             now: Date(), calendar: .current)
        text = slots.isEmpty ? "" : AvailabilityFinder.text(for: slots, request: request, timeZone: .current)
    }

    var body: some View {
        if slots.isEmpty {
            AvailabilityEmptyState(relaxation: AvailabilityFinder.nextRelaxation(for: controls.request.wrappedValue),
                                   onApply: controls.apply)
        } else {
            Text(text)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("availability.preview")
        }
    }

    func copy() -> Bool {
        guard !text.isEmpty else { return false }
        #if os(iOS)
        UIPasteboard.general.string = text
        return true
        #else
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

struct AvailabilitySheet: View {
    var close: (() -> Void)? = nil
    @ObservedObject private var store = OccurrenceStore.shared
    @ObservedObject private var booking = BookingCenter.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    @StoredAvailability private var request: AvailabilityRequest
    @State private var copied = false

    var body: some View {
        let controls = AvailabilityControls(request: $request)
        let preview = AvailabilityPreview(controls: controls, occurrences: store.occurrences)
        #if os(macOS)
        VStack(spacing: 0) {
            MacSheetHeader("Share Availability")
            Form {
                if booking.isAvailable, booking.shareURL != nil {
                    Section {
                        LabeledContent("Booking link") {
                            CopyBookingLinkButton(label: "Copy Link")
                                .buttonStyle(.secondarySmall)
                        }
                    }
                }
                Section {
                    controls.length
                    controls.days
                    controls.weekends
                }
                Section("Hours") { controls.hours }
                Section("Preview") { preview }
            }
            .editingFormStyle()
            MacSheetFooter {
                Button("Done") {
                    if let close { close() } else { dismiss() }
                }
                .buttonStyle(.secondary)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("sheet.cancel")
                Button(copied ? "Copied" : "Copy Times") { copy(preview) }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(preview.slots.isEmpty)
                    .accessibilityIdentifier("availability.copy")
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 460, idealWidth: 480, maxWidth: .infinity,
               minHeight: 580, idealHeight: 680, maxHeight: .infinity)
        #else
        NavigationStack {
            Form {
                if booking.isAvailable, booking.shareURL != nil {
                    Section { CopyBookingLinkButton() }
                }
                Section {
                    controls.length
                    controls.days
                    controls.weekends
                }
                Section("Hours") { controls.hours }
                Section("Preview") {
                    preview
                }
            }
            .editingFormStyle()
            .safeAreaInset(edge: .bottom) {
                shareActions(preview)
                    .frame(maxWidth: LayoutClass.readableWidth)
                    .padding(.horizontal, DS.Space.l)
                    .padding(.vertical, DS.Space.m)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
            .navigationTitle("Share availability")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetCancel {
                    if let close { close() } else { dismiss() }
                }
            }
        }
        .ipadPageSheet()
        #endif
    }

    #if os(iOS)
    private func shareActions(_ preview: AvailabilityPreview) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: DS.Space.s))
            : AnyLayout(HStackLayout(spacing: DS.Space.m))
        return layout {
            Button {
                copy(preview)
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(
                        DS.FilledControl.action.background.opacity(preview.slots.isEmpty ? 0.35 : 1),
                        in: Capsule()
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(preview.slots.isEmpty)
            .accessibilityIdentifier("availability.copy")
            ShareLink(item: preview.text) {
                Label("Share", systemImage: "square.and.arrow.up")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(preview.slots.isEmpty ? Color.secondary : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: Capsule()
                    )
                    .overlay {
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                    }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(preview.slots.isEmpty)
            .accessibilityIdentifier("availability.share")
        }
    }
    #endif

    private func copy(_ preview: AvailabilityPreview) {
        guard preview.copy() else { return }
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

private struct AvailabilityEmptyState: View {
    let relaxation: AvailabilityRelaxation?
    let onApply: (AvailabilityRelaxation) -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No open times", systemImage: "calendar.badge.exclamationmark")
        } description: {
            if relaxation == nil {
                Text("Try a shorter length or wider hours.")
            }
        } actions: {
            if let relaxation {
                Button(relaxation.title) { onApply(relaxation) }
                    .buttonStyle(.secondary)
                    .accessibilityIdentifier("availability.relax")
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("availability.preview")
    }
}

#if os(macOS)
struct MacAvailabilityPanel: View {
    @ObservedObject private var store = OccurrenceStore.shared
    @ObservedObject private var booking = BookingCenter.shared
    @ObservedObject private var nav = MacNavigator.shared

    @StoredAvailability private var request: AvailabilityRequest
    @State private var closeHovered = false

    var body: some View {
        let controls = AvailabilityControls(request: $request)
        let preview = AvailabilityPreview(controls: controls, occurrences: store.occurrences)
        VStack(spacing: 0) {
            HStack {
                Text("Share Availability")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Button { nav.setPanel(nil) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(closeHovered ? .primary : .secondary)
                        .frame(width: 24, height: 24)
                        .background(
                            closeHovered ? Color.primary.opacity(0.08) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { closeHovered = $0 }
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
                .help("Close (Esc)")
            }
            .padding(.horizontal, DS.Space.l)
            .frame(height: 44)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    if booking.isAvailable, booking.shareURL != nil {
                        HStack {
                            Text("Booking link")
                                .font(.system(size: 13))
                                .foregroundStyle(.primary)
                            Spacer(minLength: DS.Space.s)
                            CopyBookingLinkButton(label: "Copy Link")
                                .buttonStyle(.secondarySmall)
                        }
                    }

                    VStack(spacing: DS.Space.s + 2) {
                        panelRow("Meeting length") {
                            controls.length.labelsHidden().frame(width: 132, alignment: .trailing)
                        }
                        panelRow("Look ahead") {
                            controls.days.labelsHidden().frame(width: 132, alignment: .trailing)
                        }
                        panelRow("Include weekends") {
                            Toggle("Include weekends", isOn: $request.includeWeekends)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .tint(DS.Palette.accent)
                        }
                        Divider().padding(.vertical, 2)
                        panelRow("From") {
                            Picker("From", selection: $request.dayStartMinutes) {
                                ForEach(AvailabilityPreferences.dayStartMinutesOptions, id: \.self) {
                                    Text(AvailabilityControls.clockLabel($0)).tag($0)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 132, alignment: .trailing)
                        }
                        panelRow("Until") {
                            Picker("Until", selection: $request.dayEndMinutes) {
                                ForEach(AvailabilityPreferences.dayEndMinutesOptions, id: \.self) {
                                    Text(AvailabilityControls.clockLabel($0)).tag($0)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 132, alignment: .trailing)
                        }
                        panelRow("Gap around meetings") {
                            Picker("Gap around meetings", selection: $request.buffer) {
                                ForEach(AvailabilityPreferences.bufferOptions, id: \.self) {
                                    Text(BookingText.buffer($0)).tag(TimeInterval($0 * 60))
                                }
                            }
                            .labelsHidden()
                            .frame(width: 132, alignment: .trailing)
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: DS.Space.s) {
                        Text("Preview")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        preview
                            .padding(DS.Space.m)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                Color.primary.opacity(0.04),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                            }
                    }
                }
                .padding(DS.Space.l)
            }

            MacSheetFooter {
                Button("Copy Times") {
                    if preview.copy() { ToastCenter.shared.notify("Times copied to clipboard") }
                }
                .buttonStyle(.primary)
                .keyboardShortcut("c", modifiers: .command)
                .disabled(preview.slots.isEmpty)
                .accessibilityIdentifier("availability.copy")
                .help("Copy Times (⌘C)")
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: preview.slots, initial: true) { _, slots in nav.offeredSlots = slots }
    }

    private func panelRow<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: DS.Space.s) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
            Spacer(minLength: DS.Space.s)
            control()
        }
        .frame(minHeight: 24)
    }
}
#endif

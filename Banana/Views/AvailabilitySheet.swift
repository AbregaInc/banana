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
        .tint(.primary)
    }

    var days: some View {
        Picker("Look ahead", selection: request.dayCount) {
            ForEach(AvailabilityPreferences.dayCountOptions, id: \.self) {
                Text(BookingText.horizon($0)).tag($0)
            }
        }
        .tint(.primary)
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
        .tint(.primary)
    }

    private func clock(_ label: LocalizedStringKey, value: Binding<Int>, choices: [Int]) -> some View {
        Picker(label, selection: value) {
            ForEach(choices, id: \.self) { Text(Self.clockLabel($0)).tag($0) }
        }
        .tint(.primary)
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
                    #if os(iOS)
                    shareActions(preview)
                    #endif
                }
            }
            .editingFormStyle()
            .navigationTitle("Share availability")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetCancel {
                    if let close { close() } else { dismiss() }
                }
                #if os(macOS)
                ToolbarItem(placement: .confirmationAction) {
                    Button(copied ? "Copied" : "Copy") { copy(preview) }
                        .sheetConfirm()
                        .keyboardShortcut(.defaultAction)
                        .disabled(preview.slots.isEmpty)
                        .accessibilityIdentifier("availability.copy")
                }
                #endif
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 500, minHeight: 560, idealHeight: 620)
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
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.primary)
            .disabled(preview.slots.isEmpty)
            .accessibilityIdentifier("availability.copy")
            ShareLink(item: preview.text) {
                Label("Share", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.secondary)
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

    var body: some View {
        let controls = AvailabilityControls(request: $request)
        let preview = AvailabilityPreview(controls: controls, occurrences: store.occurrences)
        VStack(spacing: 0) {
            HStack {
                Text("Share availability").font(.headline)
                Spacer()
                Button { nav.setPanel(nil) } label: {
                    Image(systemName: "xmark")
                }
                .iconButton()
                .foregroundStyle(.secondary)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
                .help("Close (Esc)")
            }
            .padding(DS.Space.l)

            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    if booking.isAvailable, booking.shareURL != nil {
                        CopyBookingLinkButton().buttonStyle(.secondary)
                    }
                    Form {
                        controls.length
                        controls.days
                        controls.hours
                        controls.weekends
                    }
                    .formStyle(.columns)
                    .formControls()
                    Divider()
                    preview
                }
                .padding(DS.Space.l)
            }
            Divider()
            Button("Copy times") {
                if preview.copy() { ToastCenter.shared.notify("Times copied to clipboard") }
            }
            .buttonStyle(.primary)
            .keyboardShortcut("c", modifiers: .command)
            .disabled(preview.slots.isEmpty)
            .accessibilityIdentifier("availability.copy")
            .help("Copy times (⌘C)")
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(DS.Space.l)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: preview.slots, initial: true) { _, slots in nav.offeredSlots = slots }
    }
}
#endif

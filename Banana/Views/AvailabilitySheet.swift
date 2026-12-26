import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct AvailabilitySheet: View {
    var close: (() -> Void)? = nil
    @ObservedObject private var store = OccurrenceStore.shared
    @ObservedObject private var booking = BookingCenter.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    @AppStorage(AvailabilityPreferences.Key.durationMinutes) private var durationMinutes = AvailabilityPreferences.defaultDurationMinutes
    @AppStorage(AvailabilityPreferences.Key.dayCount) private var dayCount = AvailabilityPreferences.defaultDayCount
    @AppStorage(AvailabilityPreferences.Key.dayStartMinutes) private var dayStartMinutes = AvailabilityPreferences.defaultDayStartMinutes
    @AppStorage(AvailabilityPreferences.Key.dayEndMinutes) private var dayEndMinutes = AvailabilityPreferences.defaultDayEndMinutes
    @AppStorage(AvailabilityPreferences.Key.includeWeekends) private var includeWeekends = AvailabilityPreferences.defaultIncludeWeekends
    @AppStorage(AvailabilityPreferences.Key.bufferMinutes) private var bufferMinutes = AvailabilityPreferences.defaultBufferMinutes
    @State private var copied = false

    private var request: AvailabilityRequest {
        AvailabilityPreferences.request(
            durationMinutes: durationMinutes,
            dayCount: dayCount,
            dayStartMinutes: dayStartMinutes,
            dayEndMinutes: dayEndMinutes,
            includeWeekends: includeWeekends,
            bufferMinutes: bufferMinutes
        )
    }

    static func busyIntervals(in occurrences: [Occurrence]) -> [DateInterval] {
        occurrences.compactMap { occurrence in
            if occurrence.blocksWholeDay, let end = occurrence.end, end > occurrence.start {
                return DateInterval(start: occurrence.start, end: end)
            }
            guard occurrence.hasScheduledTime, !occurrence.skipped else { return nil }
            let isMeeting = occurrence.source == .external && occurrence.behavior == .event
                && !occurrence.showsAsFree
                && occurrence.meeting?.calendarBlocksTime != false
            let isOwnBusyBlock = occurrence.isWritable && occurrence.writePolicy == .busy
            guard isMeeting || isOwnBusyBlock else { return nil }
            let end = occurrence.resolvedEnd
            guard end > occurrence.start else { return nil }
            return DateInterval(start: occurrence.start, end: end)
        }
    }

    static func slots(for request: AvailabilityRequest, in occurrences: [Occurrence]) -> [DateInterval] {
        AvailabilityFinder.freeSlots(busy: busyIntervals(in: occurrences), request: request,
                                     now: Date(), calendar: .current)
    }

    var body: some View {
        let request = self.request
        let slots = Self.slots(for: request, in: store.occurrences)
        let text = slots.isEmpty ? "" : AvailabilityFinder.text(for: slots, request: request, timeZone: .current)
        let relaxation = slots.isEmpty ? AvailabilityFinder.nextRelaxation(for: request) : nil
        NavigationStack {
            Form {
                if booking.isAvailable, booking.shareURL != nil {
                    Section { CopyBookingLinkButton() }
                }
                Section {
                    Picker("Meeting length", selection: $durationMinutes) {
                        ForEach(AvailabilityPreferences.durationOptions, id: \.self) { Text(Self.lengthLabel($0)).tag($0) }
                    }
                    .tint(.secondary)
                    Picker("Days", selection: $dayCount) {
                        ForEach(AvailabilityPreferences.dayCountOptions, id: \.self) { Text(Self.dayCountLabel($0)).tag($0) }
                    }
                    .tint(.secondary)
                    Toggle("Include weekends", isOn: $includeWeekends)
                }
                Section("Hours") {
                    Picker("From", selection: $dayStartMinutes) {
                        ForEach(AvailabilityPreferences.dayStartMinutesOptions, id: \.self) {
                            Text(Self.clockLabel($0)).tag($0)
                        }
                    }
                    .tint(.secondary)
                    Picker("Until", selection: $dayEndMinutes) {
                        ForEach(AvailabilityPreferences.dayEndMinutesOptions, id: \.self) {
                            Text(Self.clockLabel($0)).tag($0)
                        }
                    }
                    .tint(.secondary)
                    Picker("Gap around meetings", selection: $bufferMinutes) {
                        ForEach(AvailabilityPreferences.bufferOptions, id: \.self) {
                            Text(Self.bufferLabel($0)).tag($0)
                        }
                    }
                    .tint(.secondary)
                }
                Section("Preview") {
                    if slots.isEmpty {
                        AvailabilityEmptyState(relaxation: relaxation, onApply: apply)
                    } else {
                        Text(text)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("availability.preview")
                    }
                    #if os(iOS)
                    shareActions(text: text, disabled: slots.isEmpty)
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
                    Button(copied ? "Copied" : "Copy") { copy(text) }
                        .sheetConfirm()
                        .keyboardShortcut(.defaultAction)
                        .disabled(slots.isEmpty)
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
    private func shareActions(text: String, disabled: Bool) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: DS.Space.s))
            : AnyLayout(HStackLayout(spacing: DS.Space.m))
        return layout {
            Button {
                copy(text)
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.primary)
            .disabled(disabled)
            .accessibilityIdentifier("availability.copy")
            ShareLink(item: text) {
                Label("Share", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.secondary)
            .disabled(disabled)
            .accessibilityIdentifier("availability.share")
        }
    }
    #endif

    private func apply(_ relaxation: AvailabilityRelaxation) {
        switch relaxation {
        case .extendDays(let days): dayCount = days
        case .includeWeekends: includeWeekends = true
        case .clearBuffer: bufferMinutes = 0
        }
    }

    private func copy(_ text: String) {
        guard !text.isEmpty else { return }
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    static func lengthLabel(_ minutes: Int) -> String {
        DS.duration(minutes: Double(minutes))
    }

    static func dayCountLabel(_ days: Int) -> String {
        "Next \(days) days"
    }

    static func bufferLabel(_ minutes: Int) -> String {
        minutes == 0 ? "None" : "\(minutes) min"
    }

    private static func clockLabel(_ minutes: Int) -> String {
        let date = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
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

    @AppStorage(AvailabilityPreferences.Key.durationMinutes) private var durationMinutes = AvailabilityPreferences.defaultDurationMinutes
    @AppStorage(AvailabilityPreferences.Key.dayCount) private var dayCount = AvailabilityPreferences.defaultDayCount
    @AppStorage(AvailabilityPreferences.Key.dayStartMinutes) private var dayStartMinutes = AvailabilityPreferences.defaultDayStartMinutes
    @AppStorage(AvailabilityPreferences.Key.dayEndMinutes) private var dayEndMinutes = AvailabilityPreferences.defaultDayEndMinutes
    @AppStorage(AvailabilityPreferences.Key.includeWeekends) private var includeWeekends = AvailabilityPreferences.defaultIncludeWeekends
    @AppStorage(AvailabilityPreferences.Key.bufferMinutes) private var bufferMinutes = AvailabilityPreferences.defaultBufferMinutes

    private var request: AvailabilityRequest {
        AvailabilityPreferences.request(
            durationMinutes: durationMinutes,
            dayCount: dayCount,
            dayStartMinutes: dayStartMinutes,
            dayEndMinutes: dayEndMinutes,
            includeWeekends: includeWeekends,
            bufferMinutes: bufferMinutes
        )
    }

    var body: some View {
        let request = self.request
        let slots = AvailabilitySheet.slots(for: request, in: store.occurrences)
        let text = slots.isEmpty ? "" : AvailabilityFinder.text(for: slots, request: request, timeZone: .current)
        let relaxation = slots.isEmpty ? AvailabilityFinder.nextRelaxation(for: request) : nil
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Share availability").font(.system(size: 15, weight: .semibold))
                    Text("Offered times are outlined on the calendar.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { nav.setPanel(nil) } label: {
                    Image(systemName: "xmark")
                }
                .iconButton()
                .foregroundStyle(.secondary)
                .help("Close (Esc)")
            }
            .padding(DS.Space.l)

            if booking.isAvailable, booking.shareURL != nil {
                CopyBookingLinkButton()
                    .buttonStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .bottom], DS.Space.l)
            }

            Divider()

            VStack(spacing: 0) {
                row("clock", "Length") {
                    Picker("Length", selection: $durationMinutes) {
                        ForEach(AvailabilityPreferences.durationOptions, id: \.self) {
                            Text(AvailabilitySheet.lengthLabel($0)).tag($0)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                row("calendar", "Days") {
                    Picker("Days", selection: $dayCount) {
                        ForEach(AvailabilityPreferences.dayCountOptions, id: \.self) {
                            Text(AvailabilitySheet.dayCountLabel($0)).tag($0)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                row("sun.max", "Hours") {
                    HStack(spacing: DS.Space.xs) {
                        clockPicker($dayStartMinutes, options: AvailabilityPreferences.dayStartMinutesOptions)
                        Text("–").foregroundStyle(.secondary)
                        clockPicker($dayEndMinutes, options: AvailabilityPreferences.dayEndMinutesOptions)
                    }
                }
                row("arrow.left.and.right", "Gap around meetings") {
                    Picker("Gap", selection: $bufferMinutes) {
                        ForEach(AvailabilityPreferences.bufferOptions, id: \.self) {
                            Text(AvailabilitySheet.bufferLabel($0)).tag($0)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                row("calendar.day.timeline.left", "Include weekends") {
                    Toggle("Include weekends", isOn: $includeWeekends).formControls().controlSize(.small).labelsHidden()
                }
            }
            .padding(.vertical, DS.Space.xs)

            Divider()

            ScrollView {
                if slots.isEmpty {
                    AvailabilityEmptyState(relaxation: relaxation, onApply: apply)
                        .padding(DS.Space.l)
                } else {
                    Text(text)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(DS.Space.l)
                        .accessibilityIdentifier("availability.preview")
                }
            }

            Divider()

            HStack(spacing: DS.Space.s) {
                Button("Close") { nav.setPanel(nil) }
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    guard !text.isEmpty else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    ToastCenter.shared.notify("Times copied to clipboard")
                } label: {
                    HStack(spacing: DS.Space.s) {
                        Text("Copy times")
                        Text("⌘C").font(.caption).foregroundStyle(DS.Palette.onAccent.opacity(0.7))
                    }
                }
                .buttonStyle(.primary)
                .keyboardShortcut("c", modifiers: .command)
                .disabled(slots.isEmpty)
                .accessibilityIdentifier("availability.copy")
            }
            .padding(DS.Space.l)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { nav.offeredSlots = slots }
        .onChange(of: slots) { _, new in nav.offeredSlots = new }
    }

    private func apply(_ relaxation: AvailabilityRelaxation) {
        switch relaxation {
        case .extendDays(let days): dayCount = days
        case .includeWeekends: includeWeekends = true
        case .clearBuffer: bufferMinutes = 0
        }
    }

    private func row(_ symbol: String, _ label: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: DS.Space.m) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(label).font(.system(size: 13)).lineLimit(1).fixedSize()
            Spacer(minLength: DS.Space.s)
            control()
        }
        .padding(.horizontal, DS.Space.l)
        .frame(height: 36)
    }

    private func clockPicker(_ value: Binding<Int>, options: [Int]) -> some View {
        Picker("", selection: value) {
            ForEach(options, id: \.self) { minutes in
                let date = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60,
                                                 second: 0, of: Date()) ?? Date()
                Text(TimeRangeText.time(date)).tag(minutes)
            }
        }
        .labelsHidden()
        .fixedSize()
    }
}
#endif

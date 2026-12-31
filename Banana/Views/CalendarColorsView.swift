import SwiftUI
#if os(macOS)
import AppKit
#endif

struct CalendarColorsView: View {
    @EnvironmentObject private var smart: SmartScheduleStore
    @ObservedObject private var google = GoogleCalendarService.shared

    private var byAccount: [(account: String, calendars: [CalendarSourceInfo])] {
        let grouped = Dictionary(grouping: smart.availableCalendars, by: \.sourceTitle)
        return grouped.keys.sorted().map { ($0, grouped[$0] ?? []) }
    }

    var body: some View {
        Group {
            if smart.availableCalendars.isEmpty {
                ContentUnavailableView {
                    Label("No Calendars", systemImage: "calendar")
                } description: {
                    Text(google.isConnected
                         ? "Your connected account hasn\u{2019}t synced any calendars yet."
                         : "Connect a Google account to customize calendar colors.")
                } actions: {
                    if google.isConnected {
                        Button("Refresh") {
                            Task {
                                await google.refresh()
                                await smart.refreshCalendarAuthorization()
                            }
                        }
                        .disabled(google.isWorking)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    let labels = TaskCalendarChoice.groupedLabels(smart.availableCalendars.map { ($0.id, $0.title, $0.sourceTitle) }) {
                        GoogleCalendarIDs.rawCalendarID(from: $0) ?? $0
                    }
                    ForEach(byAccount, id: \.account) { group in
                        Section(group.account) {
                            ForEach(group.calendars) { row($0, name: labels[$0.id] ?? $0.title) }
                        }
                    }
                }
                .settingsFormStyle()
            }
        }
        .navigationTitle("Calendar Colors")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func row(_ calendar: CalendarSourceInfo, name: String) -> some View {
        let shown = smart.shownColor(calendar.id, google: calendar.colorHex)
        return Picker(selection: Binding<String?>(
            get: { smart.settings.calendarColorChoices[calendar.id] },
            set: { smart.settings.calendarColorChoices[calendar.id] = $0 })) {
            colorMenuOption(title: "Automatic", hex: calendar.colorHex)
                .tag(String?.none)
            ForEach(CalendarColorAssignment.palette, id: \.self) { hex in
                colorMenuOption(title: Self.name(hex), hex: hex)
                    .tag(String?.some(hex))
            }
        } label: {
            HStack(spacing: DS.Space.m) {
                Circle().fill(calendarTint(shown)).frame(width: 12, height: 12).accessibilityHidden(true)
                CalendarSettingsName(name: name).foregroundStyle(.primary)
            }
        }
        #if os(iOS)
        .pickerStyle(.navigationLink)
        #endif
        .accessibilityIdentifier("calendarColor.\(calendar.id)")
    }

    @ViewBuilder
    private func colorMenuOption(title: String, hex: String?) -> some View {
        #if os(macOS)
        if let hex, let swatch = Self.macSwatchImage(hex: hex) {
            Label {
                Text(title)
            } icon: {
                Image(nsImage: swatch)
            }
        } else {
            Text(title)
        }
        #else
        if let hex {
            HStack {
                Circle().fill(calendarTint(hex)).frame(width: 14, height: 14).accessibilityHidden(true)
                Text(title)
            }
        } else {
            Text(title)
        }
        #endif
    }

    #if os(macOS)
    private static func macSwatchImage(hex: String) -> NSImage? {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        let color = NSColor(
            srgbRed: CGFloat((value >> 16) & 255) / 255,
            green: CGFloat((value >> 8) & 255) / 255,
            blue: CGFloat(value & 255) / 255,
            alpha: 1
        )
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
    #endif

    static func name(_ hex: String) -> String {
        CalendarColorAssignment.name(hex) ?? "Custom"
    }
}

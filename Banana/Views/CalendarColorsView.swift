import SwiftUI

struct CalendarColorsView: View {
    @EnvironmentObject private var smart: SmartScheduleStore

    private var byAccount: [(account: String, calendars: [CalendarSourceInfo])] {
        let grouped = Dictionary(grouping: smart.availableCalendars, by: \.sourceTitle)
        return grouped.keys.sorted().map { ($0, grouped[$0] ?? []) }
    }

    var body: some View {
        Form {
            ForEach(byAccount, id: \.account) { group in
                Section(group.account) {
                    ForEach(group.calendars) { row($0) }
                }
            }
            if smart.availableCalendars.isEmpty {
                Text("No calendars available").foregroundStyle(.secondary)
            } else {
                Section { EmptyView() } footer: {
                    Text("Automatic separates similar colors. Changes apply only in Banana.")
                }
            }
        }
        .settingsFormStyle()
        .navigationTitle("Calendar colors")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func row(_ calendar: CalendarSourceInfo) -> some View {
        let shown = smart.shownColor(calendar.id, google: calendar.colorHex)
        return Picker(selection: Binding<String?>(
            get: { smart.settings.calendarColorChoices[calendar.id] },
            set: { smart.settings.calendarColorChoices[calendar.id] = $0 })) {
            Text("Automatic").tag(String?.none)
            ForEach(CalendarColorAssignment.palette, id: \.self) { hex in
                HStack {
                    Circle().fill(calendarTint(hex)).frame(width: 14, height: 14).accessibilityHidden(true)
                    Text(Self.name(hex))
                }
                .tag(String?.some(hex))
            }
        } label: {
            HStack(spacing: DS.Space.m) {
                if smart.settings.calendarColorChoices[calendar.id] == nil {
                    Circle().fill(calendarTint(shown)).frame(width: 14, height: 14).accessibilityHidden(true)
                }
                Text(calendar.title).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            }
        }
        #if os(iOS)
        .pickerStyle(.navigationLink)
        #endif
        .accessibilityIdentifier("calendarColor.\(calendar.id)")
    }

    static func name(_ hex: String) -> String {
        CalendarColorAssignment.name(hex) ?? hex
    }
}

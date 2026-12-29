import SwiftUI

struct CalendarSettingsName: View {
    let name: String

    static func groupedLabels(for calendars: [GoogleCalendar]) -> [String: String] {
        TaskCalendarChoice.groupedLabels(calendars.map { ($0.id, $0.displayTitle, $0.accountEmail) }) { $0 }
    }

    var body: some View {
        let parts = name.split(separator: "\n", maxSplits: 1)
        VStack(alignment: .leading, spacing: DS.Space.hair) {
            Text(verbatim: TaskCalendarChoice.wrappingLabel(parts.first.map(String.init) ?? name))
            if parts.count > 1 {
                Text(verbatim: TaskCalendarChoice.wrappingLabel(String(parts[1])))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name))
    }
}

struct IndividualCalendarsView: View {
    @EnvironmentObject private var smart: SmartScheduleStore
    @ObservedObject private var google = GoogleCalendarService.shared

    var previewCalendars: [GoogleCalendar]? = nil

    private var calendars: [GoogleCalendar] {
        (previewCalendars ?? google.calendars).filter { !$0.isDeleted && !$0.isHidden }
    }

    private enum Control: String, CaseIterable { case visibility = "Visibility", blocking = "Blocks my time", notifications = "Notifications" }
    @State private var control: Control = .visibility

    var body: some View {
        Form {
            let available = calendars
            let byAccount = Dictionary(grouping: available, by: \.accountEmail)
            let labels = CalendarSettingsName.groupedLabels(for: available)
            Section {
                let picker = Picker("Calendar control", selection: $control) {
                    ForEach(Control.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                ViewThatFits(in: .horizontal) {
                    picker.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
                    picker.pickerStyle(.menu)
                }
                .accessibilityIdentifier("calendars.control")
            }
            if available.isEmpty {
                Section {
                    Text(google.isConnected ? "No calendars loaded. Refresh to try again." : "Connect a Google account to choose its calendars.")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(byAccount.keys.sorted(), id: \.self) { account in
                Section {
                    ForEach((byAccount[account] ?? [])
                        .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }) { calendar in
                        let name = labels[calendar.id] ?? calendar.displayTitle
                        calendarRow(calendar, name: name)
                        if control == .visibility && !calendar.isOwnedByAccount {
                            Toggle("Show private Busy entries", isOn: Binding(
                                get: { !smart.settings.hiddenSharedAvailabilityCalendarIDs.contains(calendar.id) },
                                set: { show in
                                    if show { smart.settings.hiddenSharedAvailabilityCalendarIDs.remove(calendar.id) }
                                    else { smart.settings.hiddenSharedAvailabilityCalendarIDs.insert(calendar.id) }
                                }))
                            .font(.subheadline)
                            .accessibilityLabel("Show private Busy entries for \(name)")
                        }
                    }
                } header: {
                    Text(verbatim: account.isEmpty ? "Calendars" : account)
                        .fixedSize(horizontal: false, vertical: true)
                        .textCase(nil)
                }
            }
            if google.isConnected {
                Section {
                    Button("Refresh calendars") {
                        Task {
                            await google.refresh()
                            await smart.refreshCalendarAuthorization()
                        }
                    }
                    .disabled(google.isWorking)
                    if let error = google.lastError {
                        Text(error).font(.footnote).foregroundStyle(DS.Palette.danger)
                    }
                }
            }
        }
        .settingsFormStyle()
        .navigationTitle("Calendar visibility")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func calendarRow(_ calendar: GoogleCalendar, name: String) -> some View {
        let included = inclusion(calendar).wrappedValue
        let selected = control == .visibility ? included : included && (control == .blocking ? blocking(calendar).wrappedValue : notifications(calendar).wrappedValue)
        let disabled = control != .visibility && !included
        return Button {
            if control == .visibility { inclusion(calendar).wrappedValue.toggle() }
            else if control == .blocking { blocking(calendar).wrappedValue.toggle() }
            else { notifications(calendar).wrappedValue.toggle() }
        } label: {
            HStack(spacing: 12) {
                Circle().fill(calendarColor(calendar)).frame(width: 12, height: 12)
                CalendarSettingsName(name: name).foregroundStyle(disabled ? .secondary : .primary)
                Spacer()
                if disabled {
                    Text("Hidden").font(.subheadline).foregroundStyle(.secondary)
                }
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: DS.Row.minHeight)
            .contentShape(Rectangle())
        }
        .disabled(disabled)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(disabled ? "Hidden" : control == .visibility ? (included ? "Shown" : "Hidden") : (control == .blocking ? (selected ? "Blocks my time" : "Does not block my time") : (selected ? "Notifications on" : "Notifications off")))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("calendars.\(control == .visibility ? "include" : control == .blocking ? "block" : "notify").\(calendar.id)")
    }

    private func calendarColor(_ calendar: GoogleCalendar) -> Color {
        guard let hex = calendar.backgroundColor?.trimmingCharacters(in: CharacterSet(charactersIn: "#")),
              let value = UInt32(hex, radix: 16), hex.count == 6 else { return .accentColor }
        return Color(red: Double((value >> 16) & 255) / 255,
                     green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }

    private func blocking(_ calendar: GoogleCalendar) -> Binding<Bool> {
        Binding(get: { calendar.blocksTime(overrides: smart.settings.calendarBlockingOverrides) },
                set: { smart.settings.calendarBlockingOverrides[calendar.id] = $0 })
    }

    private func notifications(_ calendar: GoogleCalendar) -> Binding<Bool> {
        Binding(
            get: { !smart.settings.mutedCalendarIDs.contains(calendar.id) },
            set: { enabled in
                if enabled { smart.settings.mutedCalendarIDs.remove(calendar.id) }
                else { smart.settings.mutedCalendarIDs.insert(calendar.id) }
            })
    }

    private func inclusion(_ calendar: GoogleCalendar) -> Binding<Bool> {
        let id = GoogleCalendarService.calendarInfoID(calendar.id)
        return Binding(
            get: { !smart.settings.excludedCalendarIDs.contains(id) },
            set: { included in
                if included { smart.settings.excludedCalendarIDs.remove(id) }
                else { smart.settings.excludedCalendarIDs.insert(id) }
            })
    }
}

struct AllDayCalendarsView: View {
    @EnvironmentObject private var smart: SmartScheduleStore
    @ObservedObject private var google = GoogleCalendarService.shared

    private var readable: [GoogleCalendar] {
        google.calendars.filter { !$0.isDeleted && !$0.isHidden
            && !smart.settings.excludedCalendarIDs.contains(GoogleCalendarService.calendarInfoID($0.id)) }
    }

    var body: some View {
        Form {
            let available = readable
            let labels = TaskCalendarChoice.labels(available.map { ($0.id, $0.displayTitle, $0.accountEmail) }) { $0 }
            let owned = available.filter { $0.isOwnedByAccount }
            let others = available.filter { !$0.isOwnedByAccount }
            if !owned.isEmpty {
                Section {
                    ForEach(owned, id: \.id) { toggle($0, name: labels[$0.id] ?? $0.displayTitle, isOwner: true) }
                } header: {
                    Text("Your calendars")
                } footer: {
                    Text("Invitations you accept land here too. Working-location markers (\u{201C}Home\u{201D}, \u{201C}Office\u{201D}) never show.")
                }
            }
            if !others.isEmpty {
                Section {
                    ForEach(others, id: \.id) { toggle($0, name: labels[$0.id] ?? $0.displayTitle, isOwner: false) }
                } header: {
                    Text("Shared and subscribed")
                } footer: {
                    Text("Shown by default. To change availability, choose Blocks my time in Calendar visibility.")
                }
            }
            Section {
                Toggle("Birthdays", isOn: $smart.settings.showsBirthdays)
                    .accessibilityIdentifier("allDay.birthdays")
            } footer: {
                Text("Your contacts\u{2019} birthdays from Google. Hide just one from its menu: Hide in Banana.")
            }
            let hidden = smart.settings.allDayHiddenTitles.sorted()
            if !hidden.isEmpty {
                Section {
                    ForEach(hidden, id: \.self) { title in
                        HStack {
                            Text(title.capitalizedFirst).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Show") { smart.settings.allDayHiddenTitles.remove(title) }
                                .buttonStyle(.inline)
                        }
                    }
                } header: {
                    Text("Hidden")
                } footer: {
                    Text("Hidden here, still in Google. Show brings one back.")
                }
            }
            Section {
                EmptyView()
            } footer: {
                Text("An all-day event marked Busy blocks its day \u{2014} here, in what you share, and on your other calendars, which is what Calendly reads. Google makes all-day events Free, so most only show; open one and choose Block this day.")
            }
        }
        .settingsFormStyle()
        .navigationTitle("All-day events")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func toggle(_ calendar: GoogleCalendar, name: String, isOwner: Bool) -> some View {
        Toggle(isOn: Binding(
            get: {
                AllDayEvents.shows(calendarID: calendar.id, isOwner: isOwner,
                                   hidden: smart.settings.allDayHiddenCalendarIDs,
                                   shown: smart.settings.allDayShownCalendarIDs)
            },
            set: { on in
                if on {
                    smart.settings.allDayHiddenCalendarIDs.remove(calendar.id)
                    smart.settings.allDayShownCalendarIDs.insert(calendar.id)
                } else {
                    smart.settings.allDayHiddenCalendarIDs.insert(calendar.id)
                    smart.settings.allDayShownCalendarIDs.remove(calendar.id)
                }
            })) {
            CalendarSettingsName(name: name)
        }
        .accessibilityIdentifier("allDay.calendar.\(calendar.id)")
    }
}

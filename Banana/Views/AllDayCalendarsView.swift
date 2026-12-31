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
    var initialExpandedIDs: Set<String> = []

    @State private var expandedIDs: Set<String> = []
    @State private var seededExpansion = false

    private var calendars: [GoogleCalendar] {
        (previewCalendars ?? google.calendars).filter { !$0.isDeleted && !$0.isHidden }
    }

    var body: some View {
        let available = calendars
        Group {
            if available.isEmpty {
                ContentUnavailableView {
                    Label(google.isConnected ? "No Calendars Loaded" : "No Calendars", systemImage: "calendar")
                } description: {
                    Text(google.isConnected
                         ? "Check Accounts or refresh to load your calendars."
                         : "Connect a Google account to choose its calendars.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    let byAccount = Dictionary(grouping: available, by: \.accountEmail)
                    let labels = CalendarSettingsName.groupedLabels(for: available)
                    ForEach(byAccount.keys.sorted(), id: \.self) { account in
                        Section {
                            ForEach((byAccount[account] ?? [])
                                .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }) { calendar in
                                let name = labels[calendar.id] ?? calendar.displayTitle
                                let included = inclusion(calendar).wrappedValue
                                let expanded = included && expandedIDs.contains(calendar.id)
                                calendarHeaderRow(calendar, name: name, included: included, expanded: expanded)
                                if expanded {
                                    calendarOptions(calendar, name: name)
                                }
                            }
                        } header: {
                            Text(verbatim: account.isEmpty ? "Calendars" : account)
                                .fixedSize(horizontal: false, vertical: true)
                                .textCase(nil)
                        }
                    }
                }
                .settingsFormStyle()
            }
        }
        .navigationTitle("Calendars")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if google.isConnected && previewCalendars == nil {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task {
                            await google.refresh()
                            await smart.refreshCalendarAuthorization()
                        }
                    } label: {
                        if google.isWorking {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(google.isWorking)
                }
            }
        }
        .onAppear {
            guard !seededExpansion, !initialExpandedIDs.isEmpty else { return }
            seededExpansion = true
            expandedIDs = initialExpandedIDs
        }
    }

    private func calendarHeaderRow(_ calendar: GoogleCalendar, name: String, included: Bool, expanded: Bool) -> some View {
        let summary = optionsSummary(calendar)
        return HStack(spacing: DS.Space.m) {
            Button {
                guard included else { return }
                withAnimation(.snappy(duration: 0.2)) {
                    if expandedIDs.contains(calendar.id) {
                        expandedIDs.remove(calendar.id)
                    } else {
                        expandedIDs.insert(calendar.id)
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Circle().fill(calendarColor(calendar)).frame(width: 12, height: 12)
                    VStack(alignment: .leading, spacing: DS.Space.hair) {
                        CalendarSettingsName(name: name)
                            .foregroundStyle(included ? .primary : .secondary)
                        if included, !expanded, let summary {
                            Text(summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: DS.Space.s)
                    if included {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                #if os(iOS)
                .frame(minHeight: DS.Row.minHeight)
                #endif
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!included)
            .accessibilityLabel(Text(verbatim: name))
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("calendars.options.\(calendar.id)")

            Toggle(isOn: inclusion(calendar)) {
                Text(verbatim: name)
            }
            .labelsHidden()
            .accessibilityLabel(Text(verbatim: name))
            .accessibilityIdentifier("calendars.include.\(calendar.id)")
        }
    }

    @ViewBuilder
    private func calendarOptions(_ calendar: GoogleCalendar, name: String) -> some View {
        let hasSharedOption = !calendar.isOwnedByAccount
        Toggle("Blocks my time", isOn: blocking(calendar))
            .padding(.leading, 22)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 22 }
            .accessibilityLabel("Blocks my time for \(name)")
            .accessibilityIdentifier("calendars.block.\(calendar.id)")
        Toggle("Notifications", isOn: notifications(calendar))
            .padding(.leading, 22)
            .alignmentGuide(.listRowSeparatorLeading) { _ in hasSharedOption ? 22 : 0 }
            .accessibilityLabel("Notifications for \(name)")
            .accessibilityIdentifier("calendars.notify.\(calendar.id)")
        if hasSharedOption {
            Toggle("Show busy-only events", isOn: Binding(
                get: { !smart.settings.hiddenSharedAvailabilityCalendarIDs.contains(calendar.id) },
                set: { show in
                    if show { smart.settings.hiddenSharedAvailabilityCalendarIDs.remove(calendar.id) }
                    else { smart.settings.hiddenSharedAvailabilityCalendarIDs.insert(calendar.id) }
                }))
            .padding(.leading, 22)
            .accessibilityLabel("Show busy-only events for \(name)")
            .accessibilityIdentifier("calendars.sharedBusy.\(calendar.id)")
        }
    }

    private func optionsSummary(_ calendar: GoogleCalendar) -> String? {
        var parts: [String] = []
        let blocks = calendar.blocksTime(overrides: smart.settings.calendarBlockingOverrides)
        if blocks != calendar.isOwnedByAccount {
            parts.append(blocks ? "Blocks my time" : "Doesn’t block time")
        }
        if smart.settings.mutedCalendarIDs.contains(calendar.id) {
            parts.append("Muted")
        }
        if !calendar.isOwnedByAccount && smart.settings.hiddenSharedAvailabilityCalendarIDs.contains(calendar.id) {
            parts.append("Busy-only hidden")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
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
                if included {
                    smart.settings.excludedCalendarIDs.remove(id)
                } else {
                    smart.settings.excludedCalendarIDs.insert(id)
                    expandedIDs.remove(calendar.id)
                }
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

    private var visibleHiddenTitles: [String] {
        smart.settings.allDayHiddenTitles
            .filter { smart.settings.showsBirthdays || !Self.isBirthdayTitle($0) }
            .sorted { displayTitle(for: $0).localizedStandardCompare(displayTitle(for: $1)) == .orderedAscending }
    }

    private var emptyCalendarsMessage: String {
        if !google.isConnected {
            return "Connect a Google account to choose its calendars"
        }
        let nonDeleted = google.calendars.filter { !$0.isDeleted && !$0.isHidden }
        return nonDeleted.isEmpty ? "No calendars loaded" : "No calendars enabled"
    }

    var body: some View {
        Form {
            let available = readable
            let labels = TaskCalendarChoice.labels(available.map { ($0.id, $0.displayTitle, $0.accountEmail) }) { $0 }
            let owned = available
                .filter { $0.isOwnedByAccount }
                .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
            let others = available
                .filter { !$0.isOwnedByAccount }
                .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
            if available.isEmpty {
                Section("Calendars") {
                    Text(emptyCalendarsMessage)
                        .foregroundStyle(.secondary)
                }
            } else {
                if !owned.isEmpty {
                    Section("Your Calendars") {
                        ForEach(owned, id: \.id) { toggle($0, name: labels[$0.id] ?? $0.displayTitle, isOwner: true) }
                    }
                }
                if !others.isEmpty {
                    Section("Shared & Subscribed") {
                        ForEach(others, id: \.id) { toggle($0, name: labels[$0.id] ?? $0.displayTitle, isOwner: false) }
                    }
                }
            }
            Section("Other") {
                Toggle("Birthdays", isOn: $smart.settings.showsBirthdays)
                    .accessibilityIdentifier("allDay.birthdays")
            }
            let hidden = visibleHiddenTitles
            if !hidden.isEmpty {
                Section {
                    ForEach(hidden, id: \.self) { title in
                        HStack {
                            Text(displayTitle(for: title))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            #if os(macOS)
                            Button("Show") {
                                smart.settings.allDayHiddenTitles.remove(title)
                                smart.settings.allDayHiddenDisplayTitles.removeValue(forKey: title)
                            }
                            .buttonStyle(.bordered)
                            #else
                            Button("Show") {
                                smart.settings.allDayHiddenTitles.remove(title)
                                smart.settings.allDayHiddenDisplayTitles.removeValue(forKey: title)
                            }
                            .buttonStyle(.inline)
                            #endif
                        }
                    }
                } header: {
                    Text("Hidden Events")
                }
            }
        }
        .settingsFormStyle()
        .navigationTitle("All-Day Events")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if google.isConnected {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task {
                            await google.refresh()
                            await smart.refreshCalendarAuthorization()
                        }
                    } label: {
                        if google.isWorking {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(google.isWorking)
                }
            }
        }
    }

    private func displayTitle(for key: String) -> String {
        if let stored = smart.settings.allDayHiddenDisplayTitles[key], !stored.isEmpty {
            return stored
        }
        return Self.fallbackFormattedTitle(key)
    }

    private static func isBirthdayTitle(_ title: String) -> Bool {
        title.lowercased().hasSuffix("'s birthday") || title.lowercased().hasSuffix("\u{2019}s birthday")
    }

    private static func formatNameWord(_ word: Substring) -> String {
        let lower = word.lowercased()
        if lower.hasPrefix("mc"), lower.count > 3 {
            let tail = lower.dropFirst(2)
            return "Mc" + tail.prefix(1).uppercased() + tail.dropFirst()
        }
        return lower.prefix(1).uppercased() + lower.dropFirst()
    }

    private static func fallbackFormattedTitle(_ title: String) -> String {
        let lower = title.lowercased()
        for suffix in ["'s birthday", "\u{2019}s birthday"] where lower.hasSuffix(suffix) {
            let person = String(title.dropLast(suffix.count))
            let formattedPerson = person
                .split(separator: " ")
                .map(formatNameWord)
                .joined(separator: " ")
            return "\(formattedPerson)\u{2019}s birthday"
        }
        return title.localizedCapitalized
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

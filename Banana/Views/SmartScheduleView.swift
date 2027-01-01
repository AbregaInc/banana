import SwiftUI

struct SmartScheduleView: View {
    var fromRoutineEditor = false
    @EnvironmentObject var store: SmartScheduleStore
    @ObservedObject private var modules = ModuleStore.shared

    private enum DepartureAlertMode: String, CaseIterable, Identifiable {
        case off, leaveBy, commute
        var id: String { rawValue }
        var label: String {
            switch self {
            case .off: "Off"
            case .leaveBy: "When to leave"
            case .commute: "Live commute"
            }
        }
    }

    private var departureAlertMode: Binding<DepartureAlertMode> {
        Binding(
            get: {
                if store.settings.commuteAlerts { return .commute }
                if store.settings.leaveByAlerts { return .leaveBy }
                return .off
            },
            set: { mode in
                switch mode {
                case .off:
                    store.settings.commuteAlerts = false
                    store.settings.leaveByAlerts = false
                case .leaveBy:
                    store.settings.commuteAlerts = false
                    store.settings.leaveByAlerts = true
                case .commute:
                    store.settings.commuteAlerts = true
                    store.settings.leaveByAlerts = false
                }
            }
        )
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $store.settings.enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Schedule wake and bedtime")
                        Text("Calculates wake and bedtime around your first calendar event.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .id("wake.enabled")
            }

            if store.settings.enabled {
                if !store.calendarAuthorized {
                    Section {
                        #if os(macOS)
                        LabeledContent("Google account") {
                            Button(GoogleScopes.connectTitle) {
                                Task { await store.requestCalendarAccess() }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        #else
                        Button {
                            Task { await store.requestCalendarAccess() }
                        } label: {
                            Label(GoogleScopes.connectTitle, systemImage: "calendar")
                        }
                        .tint(DS.Palette.accent)
                        #endif
                    }
                } else if let plan = store.plan {
                    planSection(plan)
                }

                sleepSection.id("wake.sleep")
                wakeWindowSection.id("wake.window")
                daysOffSection.id("wake.daysOff")
                bedtimeSection.id("wake.bedtime")
                if AppModule.workouts.isAvailable && modules.fitnessEligible {
                    healthSection.id("wake.recovery")
                }
            }
            travelSection
            if store.settings.enabled && store.calendarAuthorized {
                calendarsSection.id("wake.calendars")
            }
        }
        .settingsFormStyle()
        .shellBottomBarClearance()
        .navigationTitle("Wake & Bedtime")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { if store.settings.enabled { await store.recompute() } }
    }

    private var healthSection: some View {
        Section {
            Toggle("Adapt to sleep & recovery", isOn: $store.settings.healthAdaptive)
            if store.settings.healthAdaptive, let note = store.healthNote {
                Label(note, systemImage: "bed.double.fill")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Recovery")
        }
    }

    private var travelSection: some View {
        Section {
            if store.settings.enabled {
                Toggle("Account for travel time", isOn: $store.settings.accountForTravel)
                let alertOptions: [DepartureAlertMode] = store.settings.offersLeaveByAlerts
                    ? [.off, .leaveBy, .commute]
                    : [.off, .commute]
                Picker("Departure alerts", selection: departureAlertMode) {
                    ForEach(alertOptions) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .id("wake.commute")
                if store.settings.commuteAlerts {
                    #if os(macOS)
                    Picker("Advance notice", selection: $store.settings.commuteBufferMinutes) {
                        ForEach([0, 5, 10, 15, 20, 25, 30], id: \.self) { mins in
                            Text(mins == 0 ? "At departure" : "\(mins) min before").tag(mins)
                        }
                    }
                    #else
                    Stepper(value: $store.settings.commuteBufferMinutes, in: 0...30, step: 5) {
                        labeledValue("Advance notice", "\(store.settings.commuteBufferMinutes) min before")
                    }
                    #endif
                }
            }
            NavigationLink {
                TravelSettingsView()
            } label: {
                LabeledContent("Travel", value: store.settings.transitMode.label)
            }
            .accessibilityIdentifier("schedule.travel")
        } header: {
            if store.settings.enabled { Text("Travel Time") }
        } footer: {
            if store.settings.enabled {
                if store.settings.accountForTravel {
                    Text(store.settings.hasHome
                         ? "Wake times include travel from Home to in-person meetings."
                         : "Set Home in Travel to include travel in your wake time.")
                } else if store.settings.commuteAlerts {
                    Text("Live commute checks current traffic before each in-person meeting.")
                } else if store.settings.leaveByAlerts {
                    Text("Notifies you when it\u{2019}s time to leave for an in-person meeting.")
                }
            }
        }
        .id("wake.travel")
    }

    private func planSection(_ plan: WakePlan) -> some View {
        let now = Date()
        let nextWake = plan.days.compactMap(\.wake).first { $0 > now }
        return Section {
            ForEach(plan.days) { day in
                let isPast = (day.wake.map { $0 <= now }) ?? false
                let isNext = day.wake != nil && day.wake == nextWake
                let weekday = day.date.formatted(.dateTime.weekday(.abbreviated).day())
                let wakeTime = day.wake?.formatted(date: .omitted, time: .shortened)
                let meetingTime = day.firstMeeting?.formatted(date: .omitted, time: .shortened)
                let status = isNext ? "Next alarm" : isPast ? "Past alarm" : "Alarm"
                let alarm = wakeTime.map { "\(status) at \($0)" } ?? "No alarm"
                let meeting = meetingTime.map { "First meeting at \($0)" }
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text(weekday).foregroundStyle(.secondary)
                        if let wakeTime {
                            Label(wakeTime, systemImage: isPast ? "checkmark.circle" : "alarm")
                                .foregroundStyle(isPast ? .secondary : .primary)
                        } else {
                            Text("No alarm").foregroundStyle(.secondary)
                        }
                        if isNext {
                            Text("Next")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(DS.Palette.accent)
                        }
                        Spacer()
                        if let meetingTime {
                            Label(meetingTime, systemImage: "calendar")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        Text(weekday).foregroundStyle(.secondary)
                        Text(alarm).foregroundStyle(isPast ? .secondary : .primary)
                        if let meeting { Text(meeting).foregroundStyle(.secondary) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .font(.subheadline)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(day.date.formatted(.dateTime.weekday(.wide).month().day()))
                .accessibilityValue([alarm, meeting].compactMap { $0 }.joined(separator: ", "))
            }
        } header: {
            Text("This Week")
        } footer: {
            Text(plan.displayExplanation)
        }
    }

    private var sleepSection: some View {
        Section("Sleep") {
            #if os(macOS)
            Picker("Sleep target", selection: $store.settings.sleepTargetMinutes) {
                ForEach(Array(stride(from: 300, through: 600, by: 15)), id: \.self) { mins in
                    Text(duration(mins)).tag(mins)
                }
            }
            Picker("Wake before meeting", selection: $store.settings.prepBufferMinutes) {
                ForEach(Array(stride(from: 0, through: 180, by: 15)), id: \.self) { mins in
                    Text(mins == 0 ? "None" : duration(mins)).tag(mins)
                }
            }
            Picker("Time to fall asleep", selection: $store.settings.fallAsleepMinutes) {
                ForEach(Array(stride(from: 0, through: 60, by: 5)), id: \.self) { mins in
                    Text(mins == 0 ? "None" : duration(mins)).tag(mins)
                }
            }
            #else
            Stepper(value: $store.settings.sleepTargetMinutes, in: 300...600, step: 15) {
                labeledValue("Sleep target", duration(store.settings.sleepTargetMinutes))
            }
            Stepper(value: $store.settings.prepBufferMinutes, in: 0...180, step: 15) {
                labeledValue("Wake before meeting", duration(store.settings.prepBufferMinutes))
            }
            Stepper(value: $store.settings.fallAsleepMinutes, in: 0...60, step: 5) {
                labeledValue("Time to fall asleep", duration(store.settings.fallAsleepMinutes))
            }
            #endif
        }
    }

    private var wakeWindowSection: some View {
        Section {
            TimeField("Earliest routine wake", selection: ClockTime.binding($store.settings.earliestWakeMinutes))
            TimeField("Default wake", selection: ClockTime.binding($store.settings.defaultWakeMinutes))
        } header: {
            Text("Wake Window")
        }
    }

    private var daysOffSection: some View {
        Section("Days Without Meetings") {
            Picker("Wake time", selection: $store.settings.weekendMode) {
                ForEach(WeekendMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            if store.settings.weekendMode == .later {
                #if os(macOS)
                Picker("Sleep in by", selection: $store.settings.offDayShiftMinutes) {
                    ForEach(Array(stride(from: 15, through: 240, by: 15)), id: \.self) { mins in
                        Text(duration(mins)).tag(mins)
                    }
                }
                #else
                Stepper(value: $store.settings.offDayShiftMinutes, in: 15...240, step: 15) {
                    labeledValue("Sleep in by", duration(store.settings.offDayShiftMinutes))
                }
                #endif
            }
        }
    }

    private var bedtimeSection: some View {
        Section {
            Toggle("Bedtime reminder", isOn: $store.settings.bedtimeRemindersEnabled)
            if store.settings.bedtimeRemindersEnabled {
                Toggle("Wind-down reminder", isOn: $store.settings.windDownEnabled)
            }
        } header: {
            Text("Bedtime")
        } footer: {
            if store.settings.bedtimeRemindersEnabled {
                Text("Wind-down reminds you 30 minutes before bedtime.")
            }
        }
    }

    private var calendarsSection: some View {
        Section {
            NavigationLink("Calendars") { IndividualCalendarsView() }
        } footer: {
            Text("Wake times use the calendars visible in Banana. All-day events, declined invites, and events marked Free are ignored.")
        }
    }

    private func labeledValue(_ label: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(label).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: DS.Space.s)
                Text(value).foregroundStyle(.secondary).fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading) {
                Text(label)
                Text(value).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func duration(_ minutes: Int) -> String { DS.duration(minutes: Double(minutes)) }
}

struct TravelLocationsSection: View {
    @EnvironmentObject private var store: SmartScheduleStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var editing: LocationKind?

    var body: some View {
        Section {
            locationRow(.home)
                .id("travel.home")
                .accessibilityIdentifier("schedule.home")
            locationRow(.work)
                .id("travel.work")
                .accessibilityIdentifier("schedule.work")
            if store.settings.hasHome && store.settings.hasWork {
                Picker("Default starting point", selection: $store.settings.defaultTravelStart) {
                    Text("Home").tag(LocationKind.home)
                    Text("Work").tag(LocationKind.work)
                }
                .id("travel.start")
                .accessibilityIdentifier("schedule.start")
            }
            NavigationLink {
                SavedPlacesView()
            } label: {
                let count = store.settings.savedPlaces.count
                LabeledContent("Saved Places", value: count == 0 ? "None" : count.formatted())
            }
            .id("travel.places")
        } header: {
            Text("Locations")
        } footer: {
            if store.settings.hasHome && store.settings.hasWork {
                Text("Used for your first trip to a meeting and for nearby searches. Wake times still use Home.")
            }
        }
        #if os(macOS)
        .sheet(item: $editing) { kind in
            HomeLocationPicker(kind: kind)
        }
        #endif
    }

    @ViewBuilder
    private func locationRow(_ kind: LocationKind) -> some View {
        let address = store.settings.locationLabel(for: kind)
        #if os(macOS)
        LabeledContent(kind.title) {
            HStack(spacing: DS.Space.s) {
                if let address {
                    Text(address)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Button(address == nil ? "Add…" : "Edit…") {
                    editing = kind
                }
                .buttonStyle(.bordered)
            }
        }
        .accessibilityLabel(kind.title)
        .accessibilityValue(address ?? "Not set")
        #else
        let value = address ?? "Add"
        let symbol = kind == .home ? "house" : "briefcase"
        NavigationLink {
            HomeLocationPicker(kind: kind, embeddedInNavigation: true)
        } label: {
            HStack(spacing: DS.Space.s) {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        Text(kind.title)
                            .foregroundStyle(.primary)
                        Text(value)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                } else {
                    Text(kind.title)
                        .foregroundStyle(.primary)
                    Spacer(minLength: DS.Space.m)
                    Text(value)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, minHeight: DS.Row.minHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(kind.title)
        .accessibilityValue(address ?? "Not set")
        .accessibilityHint(address == nil ? "Add an address" : "Change or clear this address")
        #endif
    }
}

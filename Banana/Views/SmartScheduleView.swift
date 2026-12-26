import SwiftUI

struct SmartScheduleView: View {
    var fromRoutineEditor = false
    @EnvironmentObject var store: SmartScheduleStore
    @ObservedObject private var modules = ModuleStore.shared

    var body: some View {
        Form {
            Section {
                Toggle("Plan my wake and bedtime", isOn: $store.settings.enabled)
                    .id("wake.enabled")
            } footer: {
                if fromRoutineEditor {
                    Text("Changes save immediately in Settings. Canceling the routine edit won’t undo them.")
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("schedule.routineScope")
                } else {
                    Text("Wakes you before your first meeting.")
                }
            }

            if store.settings.enabled {
                if !store.calendarAuthorized {
                    Section {
                        Button {
                            Task { await store.requestCalendarAccess() }
                        } label: {
                            Label(GoogleScopes.connectTitle, systemImage: "calendar")
                        }
                        .tint(DS.Palette.accent)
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
        .navigationTitle("Wake & bedtime")
        .navigationBarTitleDisplayMode(.inline)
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
                if store.settings.offersLeaveByAlerts {
                    Toggle("Leave-by alerts", isOn: $store.settings.leaveByAlerts)
                }
                Toggle("Commute nudges", isOn: $store.settings.commuteAlerts)
                    .id("wake.commute")
                if store.settings.commuteAlerts {
                    Stepper(value: $store.settings.commuteBufferMinutes, in: 0...30, step: 5) {
                        labeledValue("Heads-up", "\(store.settings.commuteBufferMinutes) min before")
                    }
                }
            }
            NavigationLink {
                TravelSettingsView()
            } label: {
                LabeledContent("Travel settings", value: store.settings.transitMode.label)
            }
            .accessibilityIdentifier("schedule.travel")
        } header: {
            if store.settings.enabled { Text("Travel time") }
        } footer: {
            if store.settings.enabled && store.settings.accountForTravel {
                if store.settings.hasHome {
                    Text("Wake times include travel from Home to in-person meetings.")
                } else {
                    Text("Set Home in Travel settings to include travel in your wake time.")
                }
                if store.settings.commuteAlerts && store.settings.hasHome {
                    Text("Commute nudges replace leave-by alerts.")
                }
            }
        }
        .id("wake.travel")
    }

    private func planSection(_ plan: WakePlan) -> some View {
        let now = Date()
        let nextWake = plan.days.compactMap(\.wake).first { $0 > now }
        return Section("This week") {
            Text(plan.displayExplanation)
                .font(.subheadline)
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
                                .strikethrough(isPast, color: .secondary)
                        } else {
                            Text("No alarm").foregroundStyle(.secondary)
                        }
                        if isNext { Tag(text: "NEXT", tint: DS.Palette.accent) }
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
        }
    }

    private var sleepSection: some View {
        Section("Sleep") {
            Stepper(value: $store.settings.sleepTargetMinutes, in: 300...600, step: 15) {
                labeledValue("Sleep target", duration(store.settings.sleepTargetMinutes))
            }
            Stepper(value: $store.settings.prepBufferMinutes, in: 0...180, step: 15) {
                labeledValue("Wake before meeting", duration(store.settings.prepBufferMinutes))
            }
            Stepper(value: $store.settings.fallAsleepMinutes, in: 0...60, step: 5) {
                labeledValue("Time to fall asleep", duration(store.settings.fallAsleepMinutes))
            }
        }
    }

    private var wakeWindowSection: some View {
        Section {
            TimeField("Earliest routine wake", selection: ClockTime.binding($store.settings.earliestWakeMinutes))
            TimeField("Default wake (no meetings)", selection: ClockTime.binding($store.settings.defaultWakeMinutes))
        } header: {
            Text("Wake window")
        }
    }

    private var daysOffSection: some View {
        Section("Days without meetings") {
            Picker("Wake time", selection: $store.settings.weekendMode) {
                ForEach(WeekendMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            if store.settings.weekendMode == .later {
                Stepper(value: $store.settings.offDayShiftMinutes, in: 15...240, step: 15) {
                    labeledValue("Sleep in by", duration(store.settings.offDayShiftMinutes))
                }
            }
        }
    }

    private var bedtimeSection: some View {
        Section("Bedtime") {
            Toggle("Bedtime reminder", isOn: $store.settings.bedtimeRemindersEnabled)
            if store.settings.bedtimeRemindersEnabled {
                Toggle("Wind-down nudge (30 min before)", isOn: $store.settings.windDownEnabled)
            }
        }
    }

    private var calendarsSection: some View {
        Section {
            NavigationLink("Calendar visibility") { IndividualCalendarsView() }
        } footer: {
            Text("Wake times use the calendars visible in Banana. All-day events, declined invites and events marked Free are ignored.")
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
        } header: {
            Text("Locations")
        } footer: {
            if store.settings.hasHome && store.settings.hasWork {
                Text("Used for your first trip to a meeting and for nearby searches. Wake times still use Home.")
            }
        }
        .sheet(item: $editing) { kind in
            HomeLocationPicker(kind: kind)
        }
    }

    private func locationRow(_ kind: LocationKind) -> some View {
        let address = store.settings.locationLabel(for: kind)
        let value = address ?? "Add"
        let symbol = kind == .home ? "house" : "briefcase"
        return Button {
            editing = kind
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Label(kind.title, systemImage: symbol).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: DS.Space.m)
                    Text(value).foregroundStyle(.secondary).fixedSize(horizontal: true, vertical: false)
                }
                Label {
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        Text(kind.title)
                        Text(value).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: symbol)
                }
            }
            .frame(maxWidth: .infinity, minHeight: DS.Row.minHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(kind.title)
        .accessibilityValue(address ?? "Not set")
        .accessibilityHint(address == nil ? "Add an address" : "Change or clear this address")
    }
}

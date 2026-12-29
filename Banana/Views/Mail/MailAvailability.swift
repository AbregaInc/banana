#if !BANANA_PUBLIC
import SwiftUI

private struct MailCalendarSources<Content: View>: View {
    let account: String
    let sample: Bool
    @ViewBuilder let content: ([GoogleCalendar]) -> Content
    @ObservedObject private var google = GoogleCalendarService.shared
    @ObservedObject private var smart = SmartScheduleStore.shared
    @ObservedObject private var network = NetworkMonitor.shared
    @State private var loading = true
    @State private var retry = 0
    @State private var listed: [GoogleCalendar] = []

    private struct Load: Equatable {
        let account: String
        let online: Bool
        let attempt: Int
    }

    var body: some View {
        let address = account.lowercased()
        let connected = google.accounts.contains { $0.id == address } && !google.accountsToSignInAgain.contains(address)
        let sources = GoogleCalendar.availabilitySources(in: listed, account: address,
                                                        excluding: smart.settings.excludedCalendarIDs,
                                                        overrides: smart.settings.calendarBlockingOverrides)
        Group {
            if sample || !network.isOnline {
                MailAvailabilityUnavailable(offline: !network.isOnline, retry: nil)
            } else if loading {
                ProgressView("Checking calendars…")
            } else if !connected || sources.isEmpty {
                MailAvailabilityUnavailable(offline: false) { retry += 1 }
            } else {
                content(sources)
            }
        }
        .task(id: Load(account: address, online: network.isOnline, attempt: retry)) {
            listed = []
            guard !sample, !address.isEmpty, network.isOnline else { loading = false; return }
            loading = true
            let calendars = await google.availabilityCalendars(for: address)
            guard !Task.isCancelled else { return }
            listed = calendars
            loading = false
        }
    }
}

private struct MailAvailabilityUnavailable: View {
    let offline: Bool
    let retry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Label(offline ? "Offline · Availability unknown" : "Availability unknown", systemImage: "calendar.badge.exclamationmark")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let retry {
                Button("Retry", action: retry).accessibilityIdentifier("mail.availability.retry")
            }
        }
        .padding(DS.Space.m)
        .accessibilityIdentifier("mail.availability.unknown")
    }
}

private struct MailBusyQuery: Equatable {
    let account: String
    let calendars: Set<String>
    let range: DateInterval
    var omitting: String?
    var includePlan = false

    @MainActor func read() async -> [DateInterval]? {
        let store = OccurrenceStore.shared
        let signature = store.currentPendingSignature
        let revision = store.availabilityRevision
        guard !calendars.isEmpty, !hasUnconfirmedChanges else { return nil }
        let google = GoogleCalendarService.shared
        guard var busy = await google.busyTimes(in: range, account: account, calendars: calendars,
                                                omitting: omitting),
              !Task.isCancelled, !hasUnconfirmedChanges else { return nil }
        if includePlan {
            let local = OccurrenceStore.shared.occurrences
            let blocks = await Task.detached(priority: .userInitiated) {
                local.compactMap { $0.source == .external ? nil : $0.planBusyInterval }
            }.value
            busy += blocks
        }
        guard !Task.isCancelled, NetworkMonitor.shared.isOnline,
              google.accounts.contains(where: { $0.id == account.lowercased() }),
              !google.accountsToSignInAgain.contains(account.lowercased()),
              signature == store.currentPendingSignature, !hasUnconfirmedChanges,
              !includePlan || revision == store.availabilityRevision else { return nil }
        return AvailabilityFinder.busyPeriods(busy, in: range)
    }

    @MainActor private var hasUnconfirmedChanges: Bool {
        let store = OccurrenceStore.shared
        for entry in store.pendingWrites.pending where entry.input.start < range.end && entry.input.end > range.start {
            if let id = entry.calendarID, !calendars.contains(GoogleCalendarIDs.rawCalendarID(from: id) ?? id) { continue }
            return true
        }
        for change in store.pendingEdits.edits.values where !change.isWritten {
            if let route = GoogleCalendarIDs.rawEventRoute(from: change.eventID), !calendars.contains(route.calendarID) { continue }
            if let start = change.start, start >= range.end { continue }
            if let end = change.end, end <= range.start { continue }
            if change.start != nil || change.end != nil || change.response != nil { return true }
        }
        return false
    }
}

private struct MailBusySnapshot: Equatable {
    let periods: [DateInterval]
    let checkedAt: Date
}

private struct MailBusyMessage: View {
    let loading: Bool
    let expired: Bool
    let retry: () -> Void

    var body: some View {
        if loading {
            ProgressView("Checking availability…")
        } else if expired {
            Button("Refresh availability", systemImage: "arrow.clockwise", action: retry)
                .accessibilityIdentifier("mail.availability.refresh")
        } else {
            MailAvailabilityUnavailable(offline: false, retry: retry)
        }
    }
}

private struct MailBusyResults<Content: View>: View {
    let query: MailBusyQuery?
    var refresh = 0
    @ViewBuilder let content: (MailBusySnapshot?, MailBusyMessage) -> Content
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var pending = OccurrenceStore.shared.pendingWrites
    @ObservedObject private var store = OccurrenceStore.shared
    @State private var result: MailBusySnapshot?
    @State private var expired = false
    @State private var fulfilled: Request?
    @State private var retry = 0

    private struct Request: Equatable {
        let query: MailBusyQuery?
        let attempt: Int
        let refresh: Int
        let active: Bool
        let pending: String
        let planRevision: Int
    }

    var body: some View {
        let request = Request(query: query, attempt: retry, refresh: refresh, active: scenePhase != .background,
                              pending: store.currentPendingSignature,
                              planRevision: query?.includePlan == true ? store.availabilityRevision : 0)
        let message = MailBusyMessage(loading: fulfilled != request, expired: expired) { retry += 1 }
        content(fulfilled == request ? result : nil, message)
        .task(id: request) {
            result = nil
            expired = false
            fulfilled = nil
            guard request.active, let query else { return }
            let periods = await query.read()
            guard !Task.isCancelled else { return }
            result = periods.map { MailBusySnapshot(periods: $0, checkedAt: Date()) }
            fulfilled = request
            if periods != nil {
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled {
                    expired = true
                    result = nil
                }
            }
        }
    }
}

struct MailOfferTimesSheet: View {
    let account: String
    let sample: Bool
    let insert: (String) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var options = MailOfferOptions()
    @State private var selection = AvailabilitySelection()
    @State private var configured = false

    var body: some View {
        NavigationStack {
            MailCalendarSources(account: account, sample: sample) { sources in
                MailOfferForm(account: account, sources: sources, insert: insert, options: $options,
                              selection: $selection, close: { dismiss() })
                    .id(account)
                    .onAppear {
                        if !configured {
                            options.selected = Set(sources.map(\.id))
                            configured = true
                        }
                    }
            }
            .navigationTitle("Offer times")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetCancel(id: "mail.times.cancel") { dismiss() }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 540, idealHeight: 660)
        #endif
    }
}

private struct MailOfferOptions: Hashable {
    var request = AvailabilityPreferences.snapshot(read: UserDefaults.standard.object(forKey:))
    var zone = TimeZone.current.identifier
    var start = Date()
    var selected = Set<String>()

    var calendar: Calendar {
        var result = Calendar.current
        result.timeZone = TimeZone(identifier: zone) ?? .current
        return result
    }

    func from(_ now: Date) -> Date { max(now, calendar.startOfDay(for: start)) }
}

private struct MailOfferForm: View {
    let account: String
    let sources: [GoogleCalendar]
    let insert: (String) -> Bool
    @Binding var options: MailOfferOptions
    @Binding var selection: AvailabilitySelection
    let close: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var more = false
    @State private var reference = Date()
    @State private var refresh = 0
    @State private var check: MailBusyQuery?
    @State private var notice: String?
    @State private var day: Date?

    private var query: MailBusyQuery? {
        guard !options.selected.isEmpty, options.selected.isSubset(of: sources.map(\.id)),
              let range = AvailabilityFinder.readRange(for: options.request, now: options.from(reference),
                                                       calendar: options.calendar) else { return nil }
        return MailBusyQuery(account: account, calendars: options.selected, range: range, includePlan: true)
    }

    var body: some View {
        let query = query
        MailBusyResults(query: query, refresh: refresh) { snapshot, message in
            let choices = choices(for: query, snapshot: snapshot)
            Form {
                settings
                Section {
                    if let notice {
                        Label(notice, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("mail.times.notice")
                    }
                    if options.selected.isEmpty {
                        Text("Choose at least one calendar.")
                    } else if query == nil {
                        Text("A calendar is unavailable. Review your selection.")
                        Button("Review calendars") {
                            options.selected.formIntersection(sources.map(\.id))
                            more = true
                        }
                    } else if let choices {
                        MailOfferChoices(options: options, choices: choices, selection: $selection,
                                         day: $day, notice: $notice, relax: controls.apply)
                    } else if snapshot != nil {
                        ProgressView("Refreshing availability…")
                    } else {
                        message
                    }
                }
            }
            .editingFormStyle()
            .disabled(check != nil)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    confirmation(query: query, choices: choices)
                        .sheetConfirm()
                }
            }
            .onChange(of: snapshot, initial: true) { _, value in
                if let value, choices == nil { reference = value.checkedAt }
            }
            .onChange(of: choices, initial: true) { _, value in
                if let value, !selection.reconcile(with: value, calendar: options.calendar) {
                    notice = "Availability changed. Review your times."
                }
            }
        }
        .onChange(of: options) { _, _ in
            selection.edit()
            reference = Date()
            check = nil
            notice = nil
        }
        .onChange(of: query) { _, _ in check = nil }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { check = nil }
            if phase == .active { reference = Date() }
        }
        .task(id: check) {
            if let check { await verify(check) }
        }
    }

    private func choices(for query: MailBusyQuery?, snapshot: MailBusySnapshot?) -> [DateInterval]? {
        guard let query, let snapshot else { return nil }
        return AvailabilityFinder.checkedChoices(busy: snapshot.periods, coverage: query.range, request: options.request,
                                                 now: options.from(snapshot.checkedAt), calendar: options.calendar)
    }

    private func confirmation(query: MailBusyQuery?, choices: [DateInterval]?) -> some View {
        let preview = selection.preview != nil
        return Button {
            guard let query, let choices else { return }
            notice = nil
            if preview { check = query }
            else { selection.review(among: choices, calendar: options.calendar) }
        } label: {
            if check != nil { ProgressView().accessibilityLabel("Checking availability") }
            else if preview { Text("Insert") }
            else if selection.slots.isEmpty { Text("Preview") }
            else { Text("Preview (\(selection.slots.count))") }
        }
        .disabled(choices == nil || selection.slots.isEmpty || check != nil)
        .accessibilityIdentifier(preview ? "mail.times.insert" : "mail.times.review")
    }

    private func verify(_ request: MailBusyQuery) async {
        let periods = await request.read()
        guard !Task.isCancelled, check == request, query == request else { return }
        defer { check = nil }
        guard let periods else {
            notice = "Couldn’t verify availability. Try again."
            return
        }
        let snapshot = MailBusySnapshot(periods: periods, checkedAt: Date())
        guard let current = choices(for: request, snapshot: snapshot),
              let text = selection.verified(among: current, calendar: options.calendar) else {
            selection.edit()
            notice = "Availability changed. Review your times."
            reference = snapshot.checkedAt
            refresh += 1
            return
        }
        if insert(text) { close() }
        else { notice = "This draft can’t be edited right now." }
    }

    private var controls: AvailabilityControls { AvailabilityControls(request: $options.request) }

    private var settings: some View {
        let labels = CalendarSettingsName.groupedLabels(for: sources)
        return Section {
            controls.length
            NavigationLink {
                BookingZonePicker(selection: $options.zone, title: "Time zone")
            } label: {
                LabeledContent("Time zone", value: BookingText.city(options.zone))
            }
            DisclosureGroup(isExpanded: $more) { filters(labels: labels) } label: {
                if more {
                    Text("Dates, hours and calendars")
                } else {
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        Text(controls.summary)
                        CalendarSettingsName(name: summary(labels: labels)).foregroundStyle(.secondary).font(.subheadline)
                    }
                }
            }
        }
    }

    private func summary(labels: [String: String]) -> String {
        let chosen = sources.filter { options.selected.contains($0.id) }
        if chosen.count == 1 { return labels[chosen[0].id] ?? chosen[0].displayTitle }
        return chosen.count == sources.count ? "All calendars · \(account)" : "\(chosen.count) calendars · \(account)"
    }

    @ViewBuilder private func filters(labels: [String: String]) -> some View {
        DatePicker("Start", selection: $options.start, in: options.calendar.startOfDay(for: Date())..., displayedComponents: .date)
            .environment(\.timeZone, options.calendar.timeZone)
        controls.days
        controls.hours
        controls.weekends
        ForEach(sources) { source in
            Toggle(isOn: Binding(
                get: { options.selected.contains(source.id) },
                set: { enabled in
                    if enabled { options.selected.insert(source.id) } else { options.selected.remove(source.id) }
                })) {
                CalendarSettingsName(name: labels[source.id] ?? source.displayTitle)
            }
        }
    }
}

private struct MailOfferChoices: View {
    let options: MailOfferOptions
    let choices: [DateInterval]
    @Binding var selection: AvailabilitySelection
    @Binding var day: Date?
    @Binding var notice: String?
    let relax: (AvailabilityRelaxation) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var slotWidth: CGFloat = 118
    @ScaledMetric(relativeTo: .caption2) private var markWidth: CGFloat = 10

    var body: some View {
        let calendar = options.calendar
        let grouped = Dictionary(grouping: choices) { calendar.startOfDay(for: $0.start) }
        let days = grouped.keys.sorted()
        return VStack(alignment: .leading, spacing: DS.Space.m) {
            if let text = selection.preview {
                Text(text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("mail.times.preview")
                Button("Change times") { selection.edit() }
                    .buttonStyle(.borderless)
            } else if let first = days.first {
                let shown = day.flatMap { grouped[$0] != nil ? $0 : nil } ?? first
                let slots = grouped[shown] ?? []
                let zoned = AvailabilityTimeText.needsZonePerSlot(slots, in: calendar.timeZone)
                if days.count > 1 { dayStrip(days, showing: shown) }
                Text(dateLabel(shown)).font(.headline)
                let column: GridItem.Size = typeSize.isAccessibilitySize || zoned ? .flexible() : .adaptive(minimum: slotWidth)
                LazyVGrid(columns: [GridItem(column)]) {
                    ForEach(slots, id: \.self) { slot in
                        timeButton(slot, includeZone: zoned)
                    }
                }
            } else {
                Text("No open times in this range.").foregroundStyle(.secondary)
                if let next = AvailabilityFinder.nextRelaxation(for: options.request) {
                    Button(next.title) { relax(next) }.buttonStyle(.borderless)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, DS.Space.s)
    }

    private func dateLabel(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .complete, time: .omitted, timeZone: options.calendar.timeZone))
    }

    private func dayStrip(_ days: [Date], showing: Date) -> some View {
        let calendar = options.calendar
        let style = Date.FormatStyle(date: .omitted, time: .omitted, timeZone: calendar.timeZone)
        return ScrollView(.horizontal) {
            HStack(spacing: DS.Space.xs) {
                ForEach(days, id: \.self) { date in
                    let count = selection.slots.filter { calendar.isDate($0.start, inSameDayAs: date) }.count
                    Button { day = date } label: {
                        VStack(spacing: DS.Space.hair) {
                            Text(date.formatted(style.weekday(.abbreviated))).font(.caption)
                            Text(date.formatted(style.day()))
                                .font(.body.weight(date == showing ? .bold : .medium))
                                .padding(.horizontal, markWidth + DS.Space.xs)
                                .overlay(alignment: .trailing) {
                                    if count > 0 {
                                        Image(systemName: "checkmark").font(.caption2.weight(.bold))
                                            .frame(width: markWidth)
                                            .padding(.trailing, DS.Space.hair)
                                            .accessibilityHidden(true)
                                    }
                                }
                        }
                        .padding(.vertical, DS.Space.xs)
                        .frame(minWidth: DS.Mail.header, minHeight: DS.Mail.controlTarget)
                        .background(date == showing ? DS.Palette.selection : Color.clear, in: RoundedRectangle(cornerRadius: DS.Radius.control))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(dateLabel(date))
                    .accessibilityValue(count > 0 ? "\(count) selected" : "")
                    .accessibilityAddTraits(date == showing ? .isSelected : [])
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func timeButton(_ slot: DateInterval, includeZone: Bool) -> some View {
        let chosen = selection.slots.contains(slot)
        let title = AvailabilityTimeText.period(start: slot.start, end: nil, allDay: false, includeZone: includeZone,
                                                calendar: options.calendar)
        let label = AvailabilityTimeText.period(start: slot.start, end: slot.end, allDay: false, includeZone: includeZone,
                                                calendar: options.calendar)
        return ChoiceChip(isOn: Binding(get: { chosen }, set: { value in
            guard value != chosen else { return }
            selection.toggle(slot)
            notice = nil
        }), size: DS.Mail.choiceSize, neutralSelection: true) {
            HStack(spacing: DS.Space.xs) {
                if chosen { Image(systemName: "checkmark").imageScale(.small).accessibilityHidden(true) }
                Text(title).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(minHeight: DS.Mail.controlTarget)
        .contentShape(Rectangle())
        .accessibilityLabel(label)
    }
}

struct MailInvitationDay: Identifiable {
    let id = UUID()
    let conversation: MailConversationID
    let start: Date
    let end: Date?
    let allDay: Bool
    let proposed: Bool
    let uncertain: Bool
    let zone: String?
    let event: MailInviteEvent?
    let sample: Bool

    var window: InvitationWindow? {
        InvitationWindow(start: start, end: end, allDay: allDay, uncertain: uncertain, calendar: .current)
    }
}

extension EnvironmentValues {
    @Entry var mailDayInspector: Binding<MailInvitationDay?>?
}

struct MailInviteAvailability: View {
    let invitation: MailInvitationDay
    var close: (() -> Void)?
    @State private var calendarID: String?
    @State private var showingCalendars = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let close {
                HStack {
                    Text("Availability").font(.headline)
                    Spacer(minLength: DS.Space.xs)
                    Button(action: close) {
                        Image(systemName: "xmark").mailSymbolTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close availability")
                    .accessibilityIdentifier("mail.day.close")
                }
                .padding(.leading, DS.Space.l)
                MailDivider(axis: .horizontal)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    if !AvailabilityTimeText.spansDays(start: invitation.start, end: invitation.end, allDay: invitation.allDay) {
                        Text(invitation.start.formatted(date: .complete, time: .omitted)).font(.headline)
                    }
                    let time = AvailabilityTimeText.period(start: invitation.start, end: invitation.end,
                                                           allDay: invitation.allDay, includeZone: true)
                    MailAvailabilityTimes(title: invitation.proposed ? "Proposed time" : "Invitation",
                                          symbol: "calendar", times: [time])
                    if !invitation.allDay, let name = invitation.zone, let zone = TimeZone(identifier: name),
                       let source = AvailabilityTimeText.sourceTime(start: invitation.start, end: invitation.end, in: zone) {
                        Text(verbatim: source)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let window = invitation.window {
                        MailCalendarSources(account: invitation.conversation.account, sample: invitation.sample) { sources in
                            calendarChoice(sources, window: window)
                        }
                    } else {
                        MailAvailabilityUnavailable(offline: false, retry: nil)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DS.Space.l)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mail.invite.day")
    }

    @ViewBuilder
    private func calendarChoice(_ sources: [GoogleCalendar], window: InvitationWindow) -> some View {
        let preferred = sources.first { $0.id == invitation.event?.calendarID } ?? sources.first { $0.isPrimary } ?? sources.first
        let selected = calendarID ?? preferred?.id
        if sources.count > 1 || selected != sources.first?.id {
            let labels = CalendarSettingsName.groupedLabels(for: sources)
            let current = selected.flatMap { labels[$0] } ?? "Choose calendar"
            DisclosureGroup(isExpanded: $showingCalendars) {
                ForEach(sources) { source in
                    Button {
                        calendarID = source.id
                        showingCalendars = false
                    } label: {
                        HStack(alignment: .firstTextBaseline) {
                            CalendarSettingsName(name: labels[source.id] ?? source.displayTitle)
                            Spacer(minLength: DS.Space.xs)
                            if selected == source.id { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }
                        .frame(minHeight: DS.Mail.controlTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected == source.id ? .isSelected : [])
                }
            } label: {
                CalendarSettingsName(name: showingCalendars ? "Calendar" : current)
                    .frame(minHeight: DS.Mail.controlTarget, alignment: .leading)
                    .accessibilityLabel("Calendar")
                    .accessibilityValue(Text(verbatim: current))
            }
            .accessibilityIdentifier("mail.day.calendar")
        } else if let source = sources.first {
            CalendarSettingsName(name: source.displayTitle).font(.subheadline).foregroundStyle(.secondary)
        }
        if let selected, sources.contains(where: { $0.id == selected }) {
            let query = MailBusyQuery(account: invitation.conversation.account, calendars: [selected],
                                      range: window.range, omitting: invitation.event?.infoID)
            MailBusyResults(query: query) { snapshot, message in
                if let snapshot {
                    MailBusyIntervals(busy: snapshot.periods, window: window, allDay: invitation.allDay)
                } else {
                    message
                }
            }
            .onAppear { if calendarID == nil { calendarID = selected } }
        } else {
            MailAvailabilityUnavailable(offline: false, retry: nil)
        }
    }
}

private struct MailBusyIntervals: View {
    let busy: [DateInterval]
    let window: InvitationWindow
    let allDay: Bool

    var body: some View {
        let groups = AvailabilityFinder.splitBusyPeriods(busy, around: window.span)
        let dates = AvailabilityTimeText.spansDays(start: window.range.start, end: window.range.end, allDay: true)
        let zoned = allDay || AvailabilityTimeText.needsZonePerSlot(busy + [window.span], in: .current)
        VStack(alignment: .leading, spacing: DS.Space.m) {
            if groups.conflicts.isEmpty {
                Label("No conflict on this calendar", systemImage: "checkmark.circle")
                    .font(.subheadline.weight(.semibold))
            } else {
                MailAvailabilityTimes(title: groups.conflicts.count == 1 ? "Conflict" : "Conflicts",
                                      symbol: "exclamationmark.triangle",
                                      times: times(groups.conflicts, dates: dates, zoned: zoned))
            }
            if !groups.nearby.isEmpty {
                MailAvailabilityTimes(title: groups.conflicts.isEmpty ? "Busy times" : "Other busy times",
                                      symbol: "lock", times: times(groups.nearby, dates: dates, zoned: zoned),
                                      emphasized: false)
            }
        }
    }

    private func times(_ intervals: [DateInterval], dates: Bool, zoned: Bool) -> [String] {
        intervals.map {
            AvailabilityTimeText.period(start: $0.start, end: $0.end, allDay: $0 == window.range,
                                        day: dates ? .abbreviated : .asNeeded, includeZone: zoned)
        }
    }
}

private struct MailAvailabilityTimes: View {
    let title: String
    let symbol: String
    let times: [String]
    var emphasized = true

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(emphasized ? .semibold : .regular))
                .accessibilityAddTraits(.isHeader)
            ForEach(times.indices, id: \.self) { index in
                Text(verbatim: times[index])
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(emphasized ? Color.primary : DS.Palette.quietText)
        .accessibilityElement(children: times.count == 1 ? .combine : .contain)
    }
}

#endif

import SwiftUI
#if os(macOS)
import AppKit
#endif

struct NewCalendarEventSheet: View {
    @EnvironmentObject private var occurrences: OccurrenceStore
    @Environment(\.dismiss) private var dismiss

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var title = ""
    @State private var eventStart: Date
    @State private var eventEnd: Date
    @State private var isAllDay = false
    @State private var location = ""
    @State private var structuredLocation: CalendarEventLocation?
    @State private var videoCallLink = ""
    @State private var googleMeetRequestID: UUID?
    @State private var notes = ""
    @AppStorage("eventAuthoringAvailability") private var availability: CalendarEventAvailability = .busy
    @AppStorage("eventAuthoringAlertMinutes") private var alertMinutesBefore = 10
    @AppStorage("eventAuthoringSecondAlertMinutes") private var secondaryAlertMinutesBefore = -1
    @AppStorage("eventAuthoringLastCalendarID") private var lastCalendarID = ""
    @State private var recurrence: EventRecurrence = .none
    @State private var calendars: [CalendarSourceInfo] = []
    @State private var templates: [CalendarEventTemplate] = []
    @State private var calendarID: String?
    @State private var saving = false
    @State private var errorMessage: String?
    @FocusState private var titleFocused: Bool
    @State private var filling = false
    @State private var beforeFill: FilledFields?
    @State private var filledTitle: String?
    @State private var pendingEnd: Date?
    @State private var guests: [GuestPerson] = []
    @State private var guestQuery = ""
    @State private var people: [GuestPerson] = []
    @State private var askingWhich: [GuestQuestion] = []
    @State private var chosenFor: [String: String] = [:]
    @State private var initialDraft: NewEventDraftSnapshot?
    @State private var confirmingDiscard = false

    private struct FilledFields {
        var title: String
        var start: Date
        var end: Date
        var isAllDay: Bool
        var location: String
        var structuredLocation: CalendarEventLocation?
        var recurrence: EventRecurrence
        var guests: [GuestPerson]
        var askingWhich: [GuestQuestion]
    }

    struct GuestQuestion: Identifiable, Equatable {
        var name: String
        var options: [GuestPerson]
        var id: String { name }
    }

    init(initialStart: Date = Date().addingTimeInterval(3_600), initialDurationMinutes: Int? = nil,
         initialTitle: String = "", initialPhrase: String? = nil) {
        let remembered = UserDefaults.standard.integer(forKey: "eventAuthoringDurationMinutes")
        let duration = TimeInterval(max(15, initialDurationMinutes ?? (remembered > 0 ? remembered : 60)) * 60)
        let parsed = initialPhrase.map { EventPhrase.parse($0, defaultDuration: duration) }
        let start = parsed?.start ?? FiveMinuteGrid.snapped(initialStart)
        let end = parsed?.isAllDay == true ? start : parsed?.end ?? start.addingTimeInterval(duration)
        let resolvedTitle = parsed.flatMap { $0.title.isEmpty ? nil : $0.title } ?? initialPhrase ?? initialTitle
        _title = State(initialValue: resolvedTitle)
        _eventStart = State(initialValue: start)
        _eventEnd = State(initialValue: end)
        if let parsed {
            _isAllDay = State(initialValue: parsed.isAllDay)
            _recurrence = State(initialValue: parsed.recurrence ?? .none)
            _location = State(initialValue: parsed.location ?? "")
            _guests = State(initialValue: parsed.guests.compactMap { $0.contains("@") ? GuestPerson(email: $0) : nil })
            _filledTitle = State(initialValue: resolvedTitle)
        }
    }

    init(availableStart: Date, availableMinutes: Int) {
        self.init(initialStart: availableStart, initialDurationMinutes: availableMinutes)
        _eventStart = State(initialValue: availableStart)
        _eventEnd = State(initialValue: availableStart.addingTimeInterval(TimeInterval(availableMinutes * 60)))
    }

    init(assistantDraft: AssistantAction, words: String? = nil, embedded: Bool = false, onSave: @escaping () -> Void) {
        let start = assistantDraft.start.flatMap { try? Date($0, strategy: .iso8601) } ?? Date()
        let end = assistantDraft.end.flatMap { try? Date($0, strategy: .iso8601) } ?? start.addingTimeInterval(3600)
        self.init(initialStart: start, initialDurationMinutes: Int(end.timeIntervalSince(start) / 60), initialTitle: assistantDraft.title)
        _eventStart = State(initialValue: start)
        _eventEnd = State(initialValue: assistantDraft.isAllDay == true ? start : end)
        _isAllDay = State(initialValue: assistantDraft.isAllDay ?? false)
        if let calID = assistantDraft.calendarID {
            _calendarID = State(initialValue: calID)
        }
        if let rrule = assistantDraft.recurrenceRule {
            let prefixed = rrule.uppercased().hasPrefix("RRULE:") ? rrule : "RRULE:\(rrule)"
            _recurrence = State(initialValue: EventRepeat.parse([prefixed], start: start))
        }
        if let draftGuests = assistantDraft.guests, !draftGuests.isEmpty {
            _guests = State(initialValue: draftGuests.map { GuestPerson(email: $0) })
        }
        let heard = words.flatMap { EventPhrase.parse($0).location }
        let given = assistantDraft.location?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        _location = State(initialValue: given.isEmpty ? (heard ?? "") : given)
        _notes = State(initialValue: assistantDraft.notes ?? "")
        _filledTitle = State(initialValue: assistantDraft.title)
        assistantOperationID = UUID(uuidString: assistantDraft.id)
        onAssistantSave = onSave
        self.embedded = embedded
    }

    private var embedded = false
    @Environment(\.workspaceChrome) private var workspaceChrome
    private var assistantOperationID: UUID?
    private var onAssistantSave: (() -> Void)?

    private var cleanTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var normalizedStart: Date {
        guard isAllDay else { return eventStart }
        return Calendar.current.startOfDay(for: eventStart)
    }

    private var normalizedEnd: Date {
        guard isAllDay else { return eventEnd }
        let calendar = Calendar.current
        let inclusiveEndDay = calendar.startOfDay(for: max(eventStart, eventEnd))
        return calendar.date(byAdding: .day, value: 1, to: inclusiveEndDay) ?? inclusiveEndDay
    }

    private var cleanVideoCallURL: URL? {
        let value = videoCallLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let candidate = value.contains("://") ? value : "https://\(value)"
        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme,
              ["http", "https"].contains(scheme.lowercased()),
              components.host?.isEmpty == false else { return nil }
        return components.url
    }

    private var videoCallLinkIsValid: Bool {
        guard googleMeetRequestID == nil || (selectedCalendar?.supportsGoogleMeet == true && videoCallLink.isEmpty) else { return false }
        return videoCallLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || cleanVideoCallURL != nil
    }

    private var timeRangeIsValid: Bool { normalizedEnd > normalizedStart }

    private var conflicts: [Occurrence] {
        schedulingConflicts(
            in: occurrences,
            from: normalizedStart,
            to: normalizedEnd
        )
    }

    private var input: CalendarEventInput {
        let shift = recurrence.repeatValue?.alignedStart(normalizedStart)
            .map { $0.timeIntervalSince(normalizedStart) } ?? 0
        return CalendarEventInput(
            title: cleanTitle,
            start: normalizedStart.addingTimeInterval(shift),
            end: normalizedEnd.addingTimeInterval(shift),
            isAllDay: isAllDay,
            location: location,
            notes: notes,
            url: cleanVideoCallURL,
            availability: availability,
            alertMinutesBefore: alertMinutesBefore < 0 ? nil : alertMinutesBefore,
            structuredLocation: structuredLocation,
            secondaryAlertMinutesBefore: secondaryAlertMinutesBefore < 0
                ? nil : secondaryAlertMinutesBefore,
            recurrenceRules: {
                switch recurrence {
                case .none: return nil
                case .rule(let rule): return [rule.rule(isAllDay: isAllDay)]
                case .unsupported(let lines):
                    let raw = lines.filter { $0.uppercased().hasPrefix("RRULE:") }
                    return raw.isEmpty ? nil : raw
                }
            }(),
            attendees: guests.isEmpty ? nil : guests.map(\.email), assistantOperationID: assistantOperationID, googleMeetRequestID: googleMeetRequestID)
    }

    private var selectedCalendar: CalendarSourceInfo? {
        calendars.first { $0.id == calendarID }
    }

    private var currentDraft: NewEventDraftSnapshot {
        NewEventDraftSnapshot(
            title: title,
            start: eventStart,
            end: eventEnd,
            isAllDay: isAllDay,
            location: location,
            structuredLocation: structuredLocation,
            videoCallLink: videoCallLink,
            hasGoogleMeet: googleMeetRequestID != nil,
            notes: notes,
            calendarID: calendarID,
            recurrence: recurrence,
            alertMinutesBefore: alertMinutesBefore,
            secondaryAlertMinutesBefore: secondaryAlertMinutesBefore,
            availability: availability,
            guestEmails: guests.map(\.email),
            guestQuery: guestQuery
        )
    }

    private var hasUnsavedChanges: Bool {
        guard let initialDraft else { return false }
        return currentDraft.hasUnsavedChanges(comparedTo: initialDraft)
    }

    private var canSave: Bool {
        NewEventSaveEligibility(
            title: title,
            timeRangeIsValid: timeRangeIsValid,
            videoCallLinkIsValid: videoCallLinkIsValid,
            isSaving: saving,
            isFilling: filling,
            calendarID: calendarID
        ).canSave
    }

    private func requestCancel() {
        if hasUnsavedChanges {
            confirmingDiscard = true
        } else {
            dismiss()
        }
    }

    private func captureInitialDraftIfNeeded() {
        if initialDraft == nil {
            initialDraft = currentDraft
        }
    }

    private func syncDefaultCalendarSelection() {
        calendars = occurrences.writableEventCalendars
        if calendarID == nil || !calendars.contains(where: { $0.id == calendarID }) {
            let matchesInitial = calendarID == initialDraft?.calendarID
            let resolved = calendars.first(where: { $0.id == lastCalendarID })?.id
                ?? calendars.first(where: \.isDefault)?.id
                ?? calendars.first?.id
            calendarID = resolved
            if matchesInitial {
                initialDraft?.calendarID = resolved
            }
        }
    }

    private var matchingTemplates: [CalendarEventTemplate] {
        let query = cleanTitle
        guard query.count >= 2 else { return [] }
        return Array(templates.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                && $0.title.caseInsensitiveCompare(query) != .orderedSame
        }.prefix(3))
    }

    var body: some View {
        Group {
            if embedded {
                VStack(alignment: .leading, spacing: 20) {
                    InlineEditorSections { primaryFields; embeddedWhere }
                    DisclosureGroup {
                        InlineEditorSections { detailFields }.padding(.top, 12)
                    } label: {
                        Text("More details").accessibilityIdentifier("assistant.workspace.eventDetails")
                    }
                    if workspaceChrome != .sheetToolbar {
                        Button(saveTitle) { save() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!canSave)
                            .accessibilityIdentifier("event.save")
                    }
                }
                .toolbar {
                    if workspaceChrome == .sheetToolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(saveTitle) { save() }
                                .sheetConfirm()
                                .disabled(!canSave)
                                .accessibilityIdentifier("event.save")
                        }
                    }
                }
            } else {
                NavigationStack {
                    eventForm
                        .navigationTitle("New event")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            SheetCancel { requestCancel() }
                            ToolbarItem(placement: .confirmationAction) {
                                Button(saveTitle) { save() }
                                    .sheetConfirm()
                                    .disabled(!canSave)
                                    .keyboardShortcut(.return, modifiers: .command)
                                    .accessibilityIdentifier("event.save")
                            }
                        }
                        .interactiveDismissDisabled(saving || hasUnsavedChanges)
                        .discardUnsavedChangesDialog(isPresented: $confirmingDiscard) { dismiss() }
                }
                #if os(macOS)
                .frame(width: 620, height: 680)
                #else
                .presentationDetents([.large])
                #endif
            }
        }
        .alert("Couldn’t create event", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .onChange(of: eventStart) { oldStart, newStart in
            if let pendingEnd {
                eventEnd = pendingEnd
                self.pendingEnd = nil
                return
            }
            guard !isAllDay else { return }
            let oldDuration = max(15 * 60, eventEnd.timeIntervalSince(oldStart))
            eventEnd = newStart.addingTimeInterval(oldDuration)
        }
        .onChange(of: isAllDay) {
            if isAllDay {
                eventEnd = eventStart
            } else if eventEnd <= eventStart {
                eventEnd = eventStart.addingTimeInterval(3_600)
            }
        }

        .onAppear {
            captureInitialDraftIfNeeded()
        }
        .task {
            captureInitialDraftIfNeeded()
            syncDefaultCalendarSelection()
            await GoogleCalendarService.shared.restoreIfNeeded()
            syncDefaultCalendarSelection()
            if !embedded { titleFocused = true }
            templates = await occurrences.eventAuthoringTemplates()
            people = await GuestSources.people()
            if !guests.isEmpty {
                let byEmail = Dictionary(uniqueKeysWithValues: people.map { ($0.email.lowercased(), $0) })
                guests = guests.map { byEmail[$0.email.lowercased()] ?? $0 }
            }
            #if DEBUG
            if CommandLine.arguments.contains("--new-calendar-event-fill"), phraseDraft != nil { await fillIn() }
            #endif
        }
    }

    private var phraseDraft: EventPhrase.Draft? {
        guard cleanTitle.count >= 4, cleanTitle != filledTitle else { return nil }
        let draft = EventPhrase.parse(cleanTitle, defaultDuration: max(15 * 60, eventEnd.timeIntervalSince(eventStart)))
        return draft.saysMore ? draft : nil
    }

    @ViewBuilder private var phraseRow: some View {
        if let draft = phraseDraft {
            Button { Task { await fillIn() } } label: {
                HStack(spacing: DS.Space.m) {
                    BananaAIIcon(placement: filling ? .bottom : .leading, size: DS.Row.iconTile)
                    VStack(alignment: .leading, spacing: DS.Space.hair) {
                        Text(EventPhrase.preview(draft)).font(.subheadline).foregroundStyle(.primary)
                        if !draft.title.isEmpty {
                            Text("\u{201C}\(draft.title)\u{201D}").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: DS.Space.s)
                    if filling {
                        HStack(spacing: DS.Space.xs) {
                            ProgressView().controlSize(.small)
                            Text("Reading\u{2026}").font(.subheadline).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Fill in").font(.subheadline.weight(.semibold)).foregroundStyle(DS.Palette.accent)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(filling)
            .accessibilityIdentifier("event.fillIn")
        } else if beforeFill != nil {
            HStack {
                Label {
                    Text("Filled in from your words")
                } icon: {
                    BananaAIIcon(placement: .leading, size: 18)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                Button("Undo", action: undoFill)
                    .buttonStyle(.inline)
                    .accessibilityIdentifier("event.fillIn.undo")
            }
        }
    }

    @MainActor private func fillIn() async {
        guard !filling else { return }
        filling = true
        defer { filling = false }
        let length = max(15 * 60, eventEnd.timeIntervalSince(eventStart))
        let draft = await EventPhrase.read(cleanTitle, defaultDuration: length)
        beforeFill = FilledFields(title: title, start: eventStart, end: eventEnd, isAllDay: isAllDay, location: location,
                                  structuredLocation: structuredLocation, recurrence: recurrence, guests: guests,
                                  askingWhich: askingWhich)
        if !draft.title.isEmpty { title = draft.title }
        if let start = draft.start {
            isAllDay = draft.isAllDay
            setTimes(start, draft.isAllDay ? start : (draft.end ?? start.addingTimeInterval(length)))
        }
        if let place = draft.location {
            location = place
            structuredLocation = nil
        }
        if let repeating = draft.recurrence { recurrence = repeating }
        filledTitle = cleanTitle
        await addGuests(named: draft.guests)
    }

    @MainActor private func addGuests(named names: [String]) async {
        guard !names.isEmpty else { return }
        if names.contains(where: { !$0.contains("@") }) {
            let had = GuestSources.contactsAllowed
            let allowed = await GuestSources.requestContactsIfNeeded()
            if people.isEmpty || (allowed && !had) { people = await GuestSources.people() }
        }
        for name in names {
            let picks = GuestPicks.picks(for: name)
            if let person = GuestDirectory.best(name, in: people, picks: picks) {
                addGuest(person, for: name)
            } else {
                askingWhich.removeAll { $0.name == name }
                askingWhich.append(GuestQuestion(name: name,
                                                 options: Array(GuestDirectory.matches(name, in: people, picks: picks).prefix(4))))
            }
        }
    }

    private func addGuest(_ person: GuestPerson, for name: String?) {
        if !guests.contains(where: { $0.email == person.email }) { guests.append(person) }
        if let name, !name.contains("@") { chosenFor[person.email] = name }
        askingWhich.removeAll { $0.name == name }
    }

    private var saveTitle: String { guests.isEmpty ? "Save" : "Save & Invite" }
    @State private var connectingCalendar = false

    private func connectCalendar() async {
        connectingCalendar = true
        await SmartScheduleStore.shared.requestCalendarAccess()
        await GoogleCalendarService.shared.restoreIfNeeded()
        syncDefaultCalendarSelection()
        connectingCalendar = false
    }

    private var guestSuggestions: [GuestPerson] {
        let query = guestQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let chosen = Set(guests.map(\.email))
        return Array(GuestDirectory.matches(query, in: people, picks: GuestPicks.picks(for: query))
            .filter { !chosen.contains($0.email) }.prefix(4))
    }

    private var guestsSection: some View {
        Section {
            ForEach(guests) { person in
                HStack(spacing: DS.Space.m) {
                    GuestAvatar(person: person)
                    VStack(alignment: .leading, spacing: DS.Space.hair) {
                        Text(person.displayName)
                        if person.name != nil {
                            Text(person.email).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button { guests.removeAll { $0.email == person.email }; chosenFor[person.email] = nil } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .iconButton()
                    .accessibilityLabel("Remove \(person.displayName)")
                }
                .accessibilityIdentifier("event.guest")
            }
            ForEach(askingWhich) { question in
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Text(question.options.isEmpty
                         ? "No one called \u{201C}\(question.name)\u{201D} in your calendars or contacts \u{2014} add them by email below."
                         : "Which \(question.name)?")
                        .font(.subheadline)
                    ForEach(question.options) { person in
                        Button { addGuest(person, for: question.name) } label: {
                            HStack(spacing: DS.Space.s) {
                                GuestAvatar(person: person)
                                VStack(alignment: .leading, spacing: DS.Space.hair) {
                                    Text(person.displayName).foregroundStyle(.primary)
                                    Text(person.email).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("event.guest.option")
                    }
                }
            }
            TextField("Guest", text: $guestQuery, prompt: Text("Add a guest \u{2014} name or email"))
                .labelsHidden()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
                #endif
                .autocorrectionDisabled()
                .onSubmit(addTypedGuest)
                .onChange(of: guestQuery) { _, query in
                    guard !query.isEmpty, people.isEmpty || !GuestSources.contactsAllowed else { return }
                    Task {
                        _ = await GuestSources.requestContactsIfNeeded()
                        people = await GuestSources.people()
                    }
                }
                .accessibilityIdentifier("event.guestField")
            if !guestQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Guest not added yet. Choose a suggestion or submit an email address.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("event.guestPending")
            }
            ForEach(guestSuggestions) { person in
                Button {
                    addGuest(person, for: guestQuery)
                    guestQuery = ""
                } label: {
                    HStack(spacing: DS.Space.s) {
                        GuestAvatar(person: person)
                        VStack(alignment: .leading, spacing: DS.Space.hair) {
                            Text(person.displayName).foregroundStyle(.primary)
                            Text(person.isFavorite ? "\(person.email) \u{00B7} you meet often" : person.email)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("event.guest.suggestion")
            }
        } header: {
            Text("Guests")
        }
    }

    private func addTypedGuest() {
        let query = guestQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        if let person = guestSuggestions.first ?? GuestDirectory.best(query, in: people) {
            addGuest(person, for: query)
            guestQuery = ""
        }
    }

    private func setTimes(_ start: Date, _ end: Date) {
        if start != eventStart { pendingEnd = end }
        eventStart = start
        eventEnd = end
    }

    private func undoFill() {
        guard let before = beforeFill else { return }
        title = before.title
        isAllDay = before.isAllDay
        setTimes(before.start, before.end)
        location = before.location
        structuredLocation = before.structuredLocation
        recurrence = before.recurrence
        guests = before.guests
        askingWhich = before.askingWhich
        beforeFill = nil
        filledTitle = nil
    }

    private var eventForm: some View {
        Form {
            primaryFields
            detailFields
            saveNotice
        }
        .editingFormStyle()
    }

    @ViewBuilder private var primaryFields: some View {
        Section {
            TextField("Event title", text: $title, prompt: Text(embedded ? "What’s happening?" : "Lunch with Sam Fri 1pm"))
                .labelsHidden()
                .focused($titleFocused)
                .submitLabel(.done)
                .onSubmit {
                    if embedded { titleFocused = false }
                    else if phraseDraft != nil { Task { await fillIn() } }
                }
                .accessibilityIdentifier("event.title")
                .onChange(of: titleFocused) { _, focused in
                    if !focused, !embedded, !filling, phraseDraft != nil { Task { await fillIn() } }
                }
            if !embedded {
                phraseRow
                ForEach(matchingTemplates) { template in
                    Button {
                        apply(template)
                    } label: {
                        HStack(spacing: DS.Space.m) {
                            IconTile(systemImage: "clock.arrow.circlepath", tint: DS.Palette.accent, style: .soft)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(template.title).foregroundStyle(.primary)
                                Text(templateSubtitle(template))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            if embedded && !calendars.isEmpty {
                Picker("Calendar", selection: $calendarID) {
                    Text("Choose calendar").tag(String?.none)
                    ForEach(calendars) { calendar in
                        Text("\(calendar.title) · \(calendar.sourceTitle)").tag(Optional(calendar.id))
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("event.calendar.destination")
            } else if let selectedCalendar {
                NavigationLink {
                    CalendarDestinationPicker(
                        calendars: calendars,
                        selection: $calendarID
                    )
                } label: {
                    HStack {
                        Text("Calendar")
                        Spacer()
                        Circle()
                            .fill(calendarTint(SmartScheduleStore.shared.shownColor(selectedCalendar.id, google: selectedCalendar.colorHex)))
                            .frame(width: 10, height: 10)
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(selectedCalendar.title)
                                .foregroundStyle(.primary)
                            Text(selectedCalendar.sourceTitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("event.calendar.destination")
            } else if calendars.isEmpty {
                LabeledContent("Calendar") {
                    Button {
                        Task { await connectCalendar() }
                    } label: {
                        if connectingCalendar { ProgressView().controlSize(.small) } else { Text("Connect Google") }
                    }
                    .disabled(connectingCalendar)
                }
                .accessibilityIdentifier("event.calendar.connect")
            }
        } header: {
            if !embedded { Text("Event") }
        }

        Section("When") {
            Toggle("All-day", isOn: $isAllDay)
            if isAllDay {
                DatePicker("Starts", selection: $eventStart, displayedComponents: .date)
                DatePicker("Ends", selection: $eventEnd, displayedComponents: .date)
            } else {
                momentField("Starts", selection: $eventStart)
                momentField("Ends", selection: $eventEnd)
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Text("Quick duration").fixedSize(horizontal: false, vertical: true)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: DS.Space.s) { durationButtons }
                        VStack(alignment: .leading, spacing: DS.Space.s) { durationButtons }
                    }
                }
            }
            if !timeRangeIsValid {
                Text("The event must end after it starts.")
                    .font(.footnote)
                    .foregroundStyle(DS.Palette.danger)
            }
        }

        if !conflicts.isEmpty {
            AuthoringConflictSection(conflicts: conflicts)
        }

    }

    @ViewBuilder private var embeddedWhere: some View { whereSection }

    @ViewBuilder private var whereSection: some View {
        Section("Where") {
            EventLocationField(location: $location, structuredLocation: $structuredLocation,
                               searchesGivenText: embedded, onLink: { videoCallLink = $0; googleMeetRequestID = nil })
            if googleMeetRequestID != nil {
                HStack {
                    Label("Google Meet", systemImage: "video.fill")
                    Spacer()
                    Button("Remove", systemImage: "xmark.circle") { googleMeetRequestID = nil }
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("Remove Google Meet")
                }
                .accessibilityIdentifier("event.googleMeet.selected")
                if selectedCalendar?.supportsGoogleMeet != true {
                    Text("Choose a Google calendar that supports Meet, or remove Google Meet.")
                        .foregroundStyle(DS.Palette.danger)
                }
            } else if selectedCalendar?.supportsGoogleMeet == true && videoCallLink.isEmpty {
                Button("Add Google Meet", systemImage: "video.badge.plus") { googleMeetRequestID = UUID() }
                    .accessibilityIdentifier("event.googleMeet.add")
            }
            if !videoCallLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(spacing: DS.Space.m) {
                    Label(cleanVideoCallURL?.host ?? videoCallLink, systemImage: "video.fill")
                        .lineLimit(1)
                    Spacer(minLength: DS.Space.s)
                    Button { videoCallLink = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove video call")
                }
                .accessibilityIdentifier("event.videoLink")
            }
            if !videoCallLinkIsValid && googleMeetRequestID == nil {
                Text("Enter a valid web address, such as meet.google.com/…")
                    .font(.footnote)
                    .foregroundStyle(DS.Palette.danger)
            }
        }
    }

    @ViewBuilder private var detailFields: some View {
        if !embedded { whereSection }

        guestsSection

        Section {
            EventSchedulingPicker(title: "Show as", selection: $availability, choices: CalendarEventAvailability.allCases) {
                Text($0.title)
            }
            .accessibilityIdentifier("event.availability")
            if dynamicTypeSize.isAccessibilitySize {
                alertPickers.pickerStyle(.inline)
            } else {
                alertPickers
            }
            RepeatPicker(recurrence: $recurrence, start: normalizedStart, isAllDay: isAllDay)
        } header: {
            Text("Scheduling")
        } footer: {
            Text("“Show as” and alert choices become defaults for new events, even if you cancel.")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("event.rememberedChoices")
        }

        Section("Notes") {
            NotesField(title: "Notes", text: $notes, hasSectionTitle: true)
                .accessibilityIdentifier("event.notes")
        }

    }

    @ViewBuilder private var saveNotice: some View {
        if let notice = NewEventCalendarNotice.message(
            isAssistantDraft: onAssistantSave != nil,
            hasWritableCalendars: !calendars.isEmpty,
            calendarID: calendarID
        ) {
            Section {
                Text(notice)
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func momentField(_ title: String, selection: Binding<Date>) -> some View {
        #if os(iOS)
        if embedded {
            DatePicker(title, selection: FiveMinuteGrid.binding(selection),
                       displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.compact)
        } else {
            MomentField(title, selection: selection)
        }
        #else
        MomentField(title, selection: selection)
        #endif
    }

    @ViewBuilder private var alertPickers: some View {
        let alerts = EventAlertPresentation(first: alertMinutesBefore, second: secondaryAlertMinutesBefore)
        EventSchedulingPicker(title: "Alert", selection: $alertMinutesBefore, choices: EventAlertPresentation.newFirstChoices) {
            Text(EventAlertPresentation.title(for: $0, empty: alerts.emptyFirstChoice))
        }
        .accessibilityIdentifier("event.alert")
        EventSchedulingPicker(title: "Second alert", selection: $secondaryAlertMinutesBefore,
                              choices: EventAlertPresentation.secondChoices) {
            Text(EventAlertPresentation.title(for: $0))
        }
        .accessibilityIdentifier("event.secondAlert")
        if let notice = alerts.notice {
            Text(notice)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(alerts.hasMatchingTimes ? "event.matchingAlerts" : "event.secondAlertOnly")
        }
    }

    private var durationButtons: some View {
        ForEach([30, 45, 60, 120], id: \.self) { minutes in
            Button {
                eventEnd = eventStart.addingTimeInterval(TimeInterval(minutes * 60))
            } label: {
                Text(durationLabel(minutes))
                    .frame(minWidth: DS.Row.minHeight, minHeight: DS.Row.minHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.inline)
            .accessibilityIdentifier("event.duration.\(minutes)")
        }
    }

    private func durationLabel(_ minutes: Int) -> String {
        DS.duration(minutes: Double(minutes))
    }

    private func templateSubtitle(_ template: CalendarEventTemplate) -> String {
        var parts = [durationLabel(template.durationMinutes)]
        if let location = template.location, !location.isEmpty { parts.append(location) }
        if template.useCount > 1 { parts.append("used \(template.useCount)×") }
        return parts.joined(separator: " · ")
    }

    private func apply(_ template: CalendarEventTemplate) {
        title = template.title
        eventEnd = eventStart.addingTimeInterval(TimeInterval(template.durationMinutes * 60))
        location = template.location ?? ""
        structuredLocation = template.structuredLocation
        if calendars.contains(where: { $0.id == template.calendarID }) {
            calendarID = template.calendarID
        }
    }

    private func save() {
        guard canSave else { return }
        saving = true
        do {
            try occurrences.createCalendarEventOptimistically(input: input, calendarID: calendarID)
        } catch {
            saving = false
            errorMessage = error.localizedDescription
            return
        }
        onAssistantSave?()
        for (email, name) in chosenFor where guests.contains(where: { $0.email == email }) {
            GuestPicks.record(name: name, email: email)
        }
        Task {
            do {
                if let calendarID {
                    lastCalendarID = calendarID
                }
                if !isAllDay {
                    UserDefaults.standard.set(
                        max(15, Int(eventEnd.timeIntervalSince(eventStart) / 60)),
                        forKey: "eventAuthoringDurationMinutes"
                    )
                }
                if !embedded { dismiss() }
            }
        }
    }

}

struct CalendarDestinationPicker: View {
    let calendars: [CalendarSourceInfo]
    @Binding var selection: String?
    @Environment(\.dismiss) private var dismiss

    private struct Account: Identifiable {
        let id: String
        let title: String
        let calendars: [CalendarSourceInfo]
    }

    private var accounts: [Account] {
        Dictionary(grouping: calendars, by: \.sourceID)
            .map { sourceID, calendars in
                let sourceTitle = calendars.first?.sourceTitle ?? ""
                return Account(
                    id: sourceID,
                    title: sourceTitle.isEmpty ? "On My Device" : sourceTitle,
                    calendars: calendars.sorted {
                        $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                    }
                )
            }
            .sorted {
                if $0.title != $1.title {
                    return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                }
                return $0.id < $1.id
            }
    }

    var body: some View {
        List {
            ForEach(accounts) { account in
                Section(account.title) {
                    ForEach(account.calendars) { calendar in
                        Button {
                            selection = calendar.id
                            dismiss()
                        } label: {
                            HStack(spacing: DS.Space.m) {
                                Circle()
                                    .fill(calendarTint(SmartScheduleStore.shared.shownColor(calendar.id, google: calendar.colorHex)))
                                    .frame(width: 12, height: 12)
                                Text(calendar.title)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if selection == calendar.id {
                                    Image(systemName: "checkmark")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(DS.Palette.accent)
                                }
                            }
                        }
                        .accessibilityLabel("\(calendar.title), \(account.title)")
                    }
                }
            }

            Section {
                Text("Manage Apple accounts in Calendar settings and direct Google accounts in Banana settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Calendar")
        .navigationBarTitleDisplayMode(.inline)
    }
}

func calendarTint(_ hex: String?) -> Color {
    CalendarColor.color(hex: hex) ?? Color.secondary
}

@MainActor
func schedulingConflicts(
    in store: OccurrenceStore,
    from start: Date,
    to end: Date,
    calendar cal: Calendar = .current
) -> [Occurrence] {
    guard end > start else { return [] }
    var candidates = store.occurrences(on: start)
    let endDay = cal.startOfDay(for: end)
    if endDay != cal.startOfDay(for: start) {
        candidates += store.occurrences(on: end)
    }
    return schedulingConflicts(in: candidates, from: start, to: end)
}

func schedulingConflicts(
    in occurrences: [Occurrence],
    from start: Date,
    to end: Date
) -> [Occurrence] {
    guard end > start else { return [] }
    return occurrences.filter { occurrence in
        guard occurrence.hasScheduledTime || occurrence.blocksWholeDay,
              !occurrence.skipped,
              !occurrence.completed else { return false }
        let blocksTime: Bool
        switch occurrence.behavior {
        case .event:
            blocksTime = true
        case .allDay:
            blocksTime = occurrence.blocksWholeDay
        case .block:
            blocksTime = occurrence.writePolicy == .busy
        case .task:
            blocksTime = !occurrence.overdue
        case .cue:
            blocksTime = occurrence.schedule.moveable
        case .alarm:
            blocksTime = false
        }
        let occurrenceEnd: Date
        if occurrence.behavior == .cue,
           let duration = occurrence.schedule.constraints?.duration {
            occurrenceEnd = occurrence.start.addingTimeInterval(duration)
        } else {
            occurrenceEnd = occurrence.resolvedEnd
        }
        return blocksTime && occurrence.start < end && occurrenceEnd > start
    }
    .sorted { $0.start < $1.start }
}

struct AuthoringConflictSection: View {
    let conflicts: [Occurrence]

    var body: some View {
        Section {
            Label(
                "Conflicts with \(conflicts.count) \(conflicts.count == 1 ? "item" : "items")",
                systemImage: "exclamationmark.triangle.fill"
            )
            .foregroundStyle(DS.Palette.warning)
            ForEach(Array(conflicts.prefix(3))) { conflict in
                HStack {
                    Text(conflict.title).lineLimit(1)
                        .accessibilityIdentifier("conflict.item.\(conflict.id)")
                    Spacer(minLength: 8)
                    Text(conflict.start, format: .dateTime.hour().minute())
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .font(.footnote)
            }
            if conflicts.count > 3 {
                Text("And \(conflicts.count - 3) more")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
struct GuestAvatar: View {
    let person: GuestPerson

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Circle()
                .fill(Color.primary.opacity(DS.Tint.soft))
                .frame(width: 30, height: 30)
                .overlay { Text(String(person.displayName.prefix(1)).uppercased()).font(.footnote.weight(.semibold)) }
            if person.isFavorite {
                Image(systemName: "star.fill")
                    .font(DS.Typeface.small(.bold))
                    .foregroundStyle(DS.Palette.accent)
                    .offset(x: 2, y: 2)
                    .accessibilityLabel("You meet often")
            }
        }
    }
}

import SwiftUI
#if os(macOS)
import AppKit
#endif

struct NewCalendarEventSheet: View {
    @EnvironmentObject private var occurrences: OccurrenceStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var title = ""
    @State private var eventStart: Date
    @State private var eventEnd: Date
    @State private var startVisible = true
    @State private var endVisible = true
    @State private var isAllDay = false
    @State private var location = ""
    @State private var structuredLocation: CalendarEventLocation?
    @State private var videoCallLink = ""
    @State private var googleMeetRequestID: UUID?
    @State private var notes = ""
    @State private var availability: CalendarEventAvailability
    @State private var alertMinutesBefore: Int
    @State private var secondaryAlertMinutesBefore: Int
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

    private static func savedAvailability() -> CalendarEventAvailability {
        guard let raw = UserDefaults.standard.string(forKey: "eventAuthoringAvailability"),
              let parsed = CalendarEventAvailability(rawValue: raw) else { return .busy }
        return parsed
    }

    private static func savedAlertMinutes() -> Int {
        guard UserDefaults.standard.object(forKey: "eventAuthoringAlertMinutes") != nil else { return 10 }
        return UserDefaults.standard.integer(forKey: "eventAuthoringAlertMinutes")
    }

    private static func savedSecondAlertMinutes() -> Int {
        guard UserDefaults.standard.object(forKey: "eventAuthoringSecondAlertMinutes") != nil else { return -1 }
        return UserDefaults.standard.integer(forKey: "eventAuthoringSecondAlertMinutes")
    }

    private let preloadedCalendars: [CalendarSourceInfo]?

    init(initialStart: Date = Date().addingTimeInterval(3_600), initialDurationMinutes: Int? = nil,
         initialTitle: String = "", initialPhrase: String? = nil,
         preloadedCalendars: [CalendarSourceInfo]? = nil) {
        self.preloadedCalendars = preloadedCalendars
        let remembered = UserDefaults.standard.integer(forKey: "eventAuthoringDurationMinutes")
        let duration = TimeInterval(max(15, initialDurationMinutes ?? (remembered > 0 ? remembered : 60)) * 60)
        let parsed = initialPhrase.map { EventPhrase.parse($0, defaultDuration: duration) }
        let start = parsed?.start ?? FiveMinuteGrid.snapped(initialStart)
        let end = parsed?.isAllDay == true ? start : parsed?.end ?? start.addingTimeInterval(duration)
        let resolvedTitle = parsed.flatMap { $0.title.isEmpty ? nil : $0.title } ?? initialPhrase ?? initialTitle
        _title = State(initialValue: resolvedTitle)
        _eventStart = State(initialValue: start)
        _eventEnd = State(initialValue: end)
        _availability = State(initialValue: Self.savedAvailability())
        _alertMinutesBefore = State(initialValue: Self.savedAlertMinutes())
        _secondaryAlertMinutesBefore = State(initialValue: Self.savedSecondAlertMinutes())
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
        calendars = preloadedCalendars ?? occurrences.writableEventCalendars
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
                    InlineEditorSections { primaryFields }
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
                #if os(macOS)
                VStack(spacing: 0) {
                    MacSheetHeader(
                        "New Event",
                        subtitle: !isAllDay && (!startVisible || !endVisible)
                            ? EventTimeEditor.title(start: normalizedStart, end: normalizedEnd)
                            : nil
                    )
                    eventForm
                    MacSheetFooter {
                        Button("Cancel") { requestCancel() }
                            .buttonStyle(.secondary)
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("sheet.cancel")
                        Button(saveTitle) { save() }
                            .buttonStyle(.primary)
                            .disabled(!canSave)
                            .keyboardShortcut(.return, modifiers: .command)
                            .accessibilityIdentifier("event.save")
                    }
                }
                .background(Color(nsColor: .windowBackgroundColor))
                .frame(minWidth: 500, idealWidth: 520, maxWidth: .infinity,
                       minHeight: 560, idealHeight: 790, maxHeight: .infinity)
                .unsavedDraftGuard(hasUnsavedChanges: saving || hasUnsavedChanges, isConfirmingDiscard: $confirmingDiscard) { dismiss() }
                #else
                NavigationStack {
                    eventForm
                        .navigationTitle("New event")
                        .navigationSubtitle(!isAllDay && (!startVisible || !endVisible)
                            ? EventTimeEditor.title(start: normalizedStart, end: normalizedEnd) : "")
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
                        .unsavedDraftGuard(hasUnsavedChanges: saving || hasUnsavedChanges, isConfirmingDiscard: $confirmingDiscard) { dismiss() }
                }
                .presentationDetents([.large])
                .ipadPageSheet()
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
                        PaletteDismissIcon()
                            #if os(iOS)
                            .frame(width: 28, height: DS.Row.controlTarget, alignment: .trailing)
                            .contentShape(Rectangle())
                            #endif
                    }
                    #if os(iOS)
                    .buttonStyle(.plain)
                    #else
                    .iconButton()
                    #endif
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
            EventGuestField(
                query: $guestQuery,
                people: $people,
                excludedEmails: Set(guests.map(\.email))
            ) { person, query in
                addGuest(person, for: query)
            }
        } header: {
            Text("Guests")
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
            #if os(macOS)
            ZStack(alignment: .leading) {
                if title.isEmpty {
                    Text(embedded ? "What’s happening?" : "Lunch with Sam Fri 1pm")
                        .foregroundStyle(DS.Palette.quietText)
                        .allowsHitTesting(false)
                }
                TextField("Event title", text: $title)
                    .labelsHidden()
                    .textFieldStyle(.plain)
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
            }
            #else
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
            #endif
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
            locationRows
        } header: {
            #if os(macOS)
            if !embedded { Text("Event") }
            #endif
        }

        Section("When") {
            Toggle("All-day", isOn: $isAllDay)
            if isAllDay {
                DateField("Starts", selection: $eventStart)
                DateField("Ends", selection: $eventEnd)
            } else {
                momentField("Starts", selection: $eventStart)
                    .onScrollVisibilityChange { startVisible = $0 }
                    #if os(iOS)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    #endif
                momentField("Ends", selection: $eventEnd)
                    .onScrollVisibilityChange { endVisible = $0 }
                    #if os(iOS)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    #endif
                #if os(macOS)
                LabeledContent("Duration") {
                    HStack(spacing: 1) { durationButtons }
                        .padding(2)
                        .background(
                            colorScheme == .dark ? Color.black.opacity(0.24) : Color.primary.opacity(0.07),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 0.5)
                        }
                }
                #else
                LabeledContent("Duration") {
                    HStack(spacing: DS.Space.xs) { durationButtons }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                #endif
            }
            RepeatPicker(recurrence: $recurrence, start: normalizedStart, isAllDay: isAllDay)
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

    @ViewBuilder private var locationRows: some View {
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
            Button {
                googleMeetRequestID = UUID()
            } label: {
                Label("Add Google Meet", systemImage: "video.badge.plus")
                    #if os(macOS)
                    .foregroundStyle(Color(nsColor: .linkColor))
                    #endif
            }
            #if os(macOS)
            .buttonStyle(.plain)
            #endif
            .accessibilityIdentifier("event.googleMeet.add")
        }
        if !videoCallLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            HStack(spacing: DS.Space.m) {
                Label(cleanVideoCallURL?.host ?? videoCallLink, systemImage: "video.fill")
                    .lineLimit(1)
                Spacer(minLength: DS.Space.s)
                Button { videoCallLink = "" } label: { PaletteDismissIcon() }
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

    @ViewBuilder private var calendarRow: some View {
        if embedded && !calendars.isEmpty {
            Picker("Calendar", selection: $calendarID) {
                Text("Choose calendar").tag(String?.none)
                ForEach(calendars) { calendar in
                    Text(calendarMenuLabel(calendar)).tag(Optional(calendar.id))
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("event.calendar.destination")
        } else if let selectedCalendar {
            #if os(macOS)
            Picker("Calendar", selection: $calendarID) {
                ForEach(calendars) { calendar in
                    Text(calendarMenuLabel(calendar)).tag(Optional(calendar.id))
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("event.calendar.destination")
            #else
            NavigationLink {
                CalendarDestinationPicker(
                    calendars: calendars,
                    selection: $calendarID
                )
            } label: {
                HStack {
                    Text("Calendar")
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        HStack(spacing: DS.Space.xs + 2) {
                            Circle()
                                .fill(calendarTint(SmartScheduleStore.shared.shownColor(selectedCalendar.id, google: selectedCalendar.colorHex)))
                                .frame(width: 9, height: 9)
                            Text(selectedCalendar.title)
                                .foregroundStyle(.primary)
                        }
                        if selectedCalendar.sourceTitle != selectedCalendar.title {
                            Text(selectedCalendar.sourceTitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .accessibilityIdentifier("event.calendar.destination")
            #endif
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
    }

    @ViewBuilder private var detailFields: some View {
        guestsSection

        Section("Details") {
            calendarRow
            EventAlertPickers(first: $alertMinutesBefore, second: $secondaryAlertMinutesBefore)
            EventSchedulingPicker(title: "Show as", selection: $availability, choices: CalendarEventAvailability.allCases) {
                Text($0.title)
            }
            .accessibilityIdentifier("event.availability")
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

    private var durationButtons: some View {
        let currentMinutes = Int(round(eventEnd.timeIntervalSince(eventStart) / 60))
        return ForEach([30, 45, 60, 120], id: \.self) { minutes in
            let selected = currentMinutes == minutes
            #if os(macOS)
            Button {
                eventEnd = eventStart.addingTimeInterval(TimeInterval(minutes * 60))
            } label: {
                Text(durationLabel(minutes))
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.primary.opacity(0.72))
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .background(
                        selected
                            ? (colorScheme == .dark ? Color.white.opacity(0.18) : Color(nsColor: .controlBackgroundColor))
                            : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    )
                    .shadow(color: selected ? Color.black.opacity(0.12) : .clear, radius: 1.5, y: 0.5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("event.duration.\(minutes)")
            #else
            Button {
                eventEnd = eventStart.addingTimeInterval(TimeInterval(minutes * 60))
            } label: {
                Text(durationLabel(minutes))
                    .font(.subheadline.weight(selected ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(selected ? DS.FilledControl.action.foreground : Color.primary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 32)
                    .background(
                        selected ? DS.FilledControl.action.background : Color.primary.opacity(DS.Tint.subtle),
                        in: Capsule()
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("event.duration.\(minutes)")
            #endif
        }
    }

    private func calendarMenuLabel(_ calendar: CalendarSourceInfo) -> String {
        let title = calendar.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = calendar.sourceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if source.isEmpty
            || source.caseInsensitiveCompare(title) == .orderedSame
            || source.localizedCaseInsensitiveContains(title)
            || title.localizedCaseInsensitiveContains(source) {
            return title
        }
        return "\(title) \u{00B7} \(source)"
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
                UserDefaults.standard.set(availability.rawValue, forKey: "eventAuthoringAvailability")
                UserDefaults.standard.set(alertMinutesBefore, forKey: "eventAuthoringAlertMinutes")
                UserDefaults.standard.set(secondaryAlertMinutesBefore, forKey: "eventAuthoringSecondAlertMinutes")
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
                        .accessibilityAddTraits(selection == calendar.id ? .isSelected : [])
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

import SwiftUI

struct CalendarEventSheet: Identifiable {
    let id = UUID()
    let googleMeeting: MeetingInfo

    init(googleMeeting: MeetingInfo) {
        self.googleMeeting = googleMeeting
    }
}

struct CalendarEventSheetView: View {
    let sheet: CalendarEventSheet
    var onComplete: (() -> Void)? = nil
    var close: (() -> Void)? = nil
    var editsInPlace = false

    var body: some View {
        #if os(iOS)
        EventDetailView(meeting: sheet.googleMeeting, onChange: onComplete, close: close, editsInPlace: editsInPlace)
        #else
        GoogleCalendarEventView(meeting: sheet.googleMeeting, onComplete: onComplete)
        #endif
    }
}

private struct EventEditOverlap: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.start == rhs.start && lhs.end == rhs.end && lhs.sourceID == rhs.sourceID && lhs.meetingID == rhs.meetingID
    }

    let start: Date
    let end: Date
    let sourceID: String
    let meetingID: String?
    @ObservedObject private var store = OccurrenceStore.shared
    @ObservedObject private var removals = ToastCenter.shared

    @MainActor
    static func hasOverlap(start: Date, end: Date, sourceID: String, meetingID: String?) -> Bool {
        guard start < end else { return false }
        let originals = Set([sourceID, meetingID].compactMap { $0 })
        let key = GoogleCalendarIDs.rawEventRoute(from: sourceID).map {
            GoogleBusyBlocks.sourceKey(calendarID: $0.calendarID, eventID: $0.eventID)
        }
        let candidates = OccurrenceStore.shared.planningWindow(from: start, to: end)
        let visible = PendingRemovals.visible(candidates, id: { $0.meeting?.eventID }, start: \.start,
                                              hiding: ToastCenter.shared.hiddenIDs)
        return visible.contains { item in
            EventTimeEditor.overlaps(start: start, end: end, busy: item.planBusyInterval,
                eventID: item.meeting?.eventID, copies: item.meeting?.copySources ?? [],
                editing: originals, sourceKey: key)
        }
    }

    private var overlaps: Bool {
        Self.hasOverlap(start: start, end: end, sourceID: sourceID, meetingID: meetingID)
    }

    var body: some View {
        if overlaps {
            Label("Overlaps another busy item in Plan", systemImage: "exclamationmark.triangle")
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("eventEditor.overlap")
        }
    }
}

struct GoogleCalendarEventView: View {
    let meeting: MeetingInfo
    var onComplete: (() -> Void)? = nil
    var preloaded: GoogleCalendarEvent? = nil
    var preloadedCalendars: [CalendarSourceInfo]? = nil
    var editingInsideDetails: Binding<Bool>? = nil

    @Environment(\.planEditPreview) private var preview
    @State private var editorID = UUID()
    @State private var sheetHeight: CGFloat = 0
    @State private var titleVisible = true

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var smart: SmartScheduleStore
    @StateObject private var google = GoogleCalendarService.shared
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSize
    #endif
    @State private var expanded = false
    @State private var startVisible = true
    @State private var endVisible = true
    @FocusState private var editingTitle: Bool
    @State private var source: GoogleCalendarEvent?
    @State private var shown: GoogleCalendarEvent?
    @State private var savingElsewhere = false
    @State private var title = ""
    @State private var start = Date()
    @State private var displayedEnd = Date().addingTimeInterval(3_600)
    @State private var isAllDay = false
    @State private var location = ""
    @State private var structuredLocation: CalendarEventLocation?
    @State private var notes = ""
    @State private var availability: CalendarEventAvailability = .busy
    @State private var destinationCalendarInfoID = ""
    @State private var firstAlert = -2
    @State private var secondAlert = -1
    @State private var recurrence: EventRecurrence = .none
    @State private var loading = true
    @State private var loadErrorMessage: String?
    @State private var editorAlert: EventEditorAlert?
    @State private var question: GoogleEventEditQuestion?
    @State private var deleteConfirmation: EventDeleteConfirmation?
    @State private var initialDraft: EventEditDraftSnapshot?
    @State private var confirmingDiscard = false
    @State private var addedGuests: [GuestPerson] = []
    @State private var removedGuests: Set<String> = []
    @State private var guestQuery = ""
    @State private var people: [GuestPerson] = []

    private var currentDraft: EventEditDraftSnapshot {
        EventEditDraftSnapshot(
            title: title,
            start: start,
            end: displayedEnd,
            isAllDay: isAllDay,
            location: location,
            structuredLocation: structuredLocation,
            notes: notes,
            availability: availability,
            destinationCalendarInfoID: destinationCalendarInfoID,
            firstAlert: firstAlert,
            secondAlert: secondAlert,
            recurrence: recurrence,
            addedGuestEmails: addedGuests.map(\.email),
            removedGuests: removedGuests,
            guestQuery: guestQuery
        )
    }

    private var hasUnsavedChanges: Bool {
        guard source != nil, let initialDraft else { return false }
        return currentDraft.hasUnsavedChanges(comparedTo: initialDraft)
    }

    private var cleanTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var normalizedStart: Date {
        isAllDay ? Calendar.current.startOfDay(for: start) : start
    }

    private var normalizedEnd: Date {
        guard isAllDay else { return displayedEnd }
        let lastDay = Calendar.current.startOfDay(for: max(start, displayedEnd))
        return Calendar.current.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
    }

    private var canEdit: Bool { source?.canEdit == true }

    private var canSave: Bool {
        guard let source else { return false }
        return EventTimeEditor.canSave(editable: source.canEdit, personalChanges: source.canEditPersonal,
            calendarAvailable: calendarAvailable, title: title, start: normalizedStart, end: normalizedEnd)
    }

    private var calendarAvailable: Bool {
        calendarChoices.contains { $0.id == destinationCalendarInfoID }
    }

    private var compact: Bool {
        #if os(iOS)
        if verticalSize == .compact { return false }
        #endif
        return EventTimeEditor.compact(
            editable: loading || canEdit,
            calendarAvailable: loading || calendarAvailable,
            allDay: loading ? meeting.isAllDay : isAllDay,
            recurring: source?.isRecurring ?? meeting.isRecurring,
            guests: (source?.otherGuestCount ?? meeting.attendees.count) + addedGuests.count,
            needsRoom: typeSize >= .xxLarge,
            expanded: expanded
        )
    }

    private var proposedSlot: CalendarEditSlot? {
        guard preview != nil, !loading, canEdit, !isAllDay, let id = meeting.eventID,
              normalizedStart < normalizedEnd else { return nil }
        return CalendarEditSlot(eventID: id, start: normalizedStart, end: normalizedEnd,
                                coverHeight: editingInsideDetails != nil && compact ? sheetHeight : 0)
    }

    private var slotSubtitle: String {
        guard source != nil, !loading, !isAllDay, !startVisible || !endVisible else { return "" }
        return EventTimeEditor.title(start: normalizedStart, end: normalizedEnd)
    }

    private var calendarChoices: [CalendarSourceInfo] {
        if let preloadedCalendars { return preloadedCalendars }
        let writable = smart.writableEventCalendars
        if writable.isEmpty, preloaded != nil, let source {
            return [CalendarSourceInfo(id: source.calendarInfoID, title: source.calendarTitle,
                                       colorHex: source.calendarColorHex, sourceID: "preview",
                                       sourceTitle: "Google", isDefault: true, provider: .google)]
        }
        return writable
    }

    private var organizerName: String? {
        source?.attendees.first(where: \.isOrganizer).map { $0.displayName ?? $0.email }
    }

    static func repeatWord(_ preset: EventRepeatPreset) -> String {
        switch preset {
        case .never: return "Never"
        case .daily: return "Daily"
        case .weekdays: return "Weekdays"
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        case .yearly: return "Yearly"
        case .custom: return "Custom"
        }
    }

    var body: some View {
        Group {
            #if os(macOS)
            VStack(spacing: 0) {
                MacSheetHeader(
                    titleVisible || cleanTitle.isEmpty ? "Edit Event" : cleanTitle,
                    subtitle: slotSubtitle.isEmpty ? nil : slotSubtitle
                )
                Group {
                    if loading {
                        ProgressView("Loading event…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if source != nil {
                        eventForm
                    } else {
                        ContentUnavailableView {
                            Label("Event unavailable", systemImage: "calendar.badge.exclamationmark")
                        } description: {
                            Text(loadErrorMessage ?? "This Google Calendar event is no longer available.")
                        } actions: {
                            Button("Try again") { Task { await load() } }
                                .buttonStyle(.secondary)
                        }
                    }
                }
                MacSheetFooter {
                    if canEdit, !loading, source != nil {
                        Button("Delete", role: .destructive) { requestDelete() }
                            .buttonStyle(.secondary)
                    }
                } trailing: {
                    Button("Cancel") { requestCancel() }
                        .buttonStyle(.secondary)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("sheet.cancel")
                    Button(addedGuests.isEmpty ? "Save" : "Save & Invite") { requestSave() }
                        .buttonStyle(.primary)
                        .disabled(!canSave)
                        .keyboardShortcut(.return, modifiers: .command)
                        .accessibilityIdentifier("eventEditor.save")
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .frame(minWidth: compact ? 460 : 500, idealWidth: compact ? 480 : 520, maxWidth: .infinity,
                   minHeight: compact ? 320 : 560, idealHeight: compact ? 360 : 790, maxHeight: .infinity)
            #else
            NavigationStack {
                Group {
                    if loading {
                        ProgressView("Loading event…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if source != nil {
                        eventForm
                    } else {
                        ContentUnavailableView {
                            Label("Event unavailable", systemImage: "calendar.badge.exclamationmark")
                        } description: {
                            Text(loadErrorMessage ?? "This Google Calendar event is no longer available.")
                        } actions: {
                            Button("Try again") { Task { await load() } }
                                .buttonStyle(.secondary)
                        }
                    }
                }
                .navigationTitle(titleVisible || cleanTitle.isEmpty ? "Edit event" : cleanTitle)
                .navigationSubtitle(slotSubtitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    SheetCancel { requestCancel() }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(addedGuests.isEmpty ? "Save" : "Save & Invite") { requestSave() }
                            .sheetConfirm()
                            .disabled(!canSave)
                            .keyboardShortcut(.return, modifiers: .command)
                            .accessibilityIdentifier("eventEditor.save")
                    }
                }
            }
            .ipadPageSheet()
            .presentationDetents(compact ? [.medium, .large] : [.large], selection: Binding(
                get: { compact ? .medium : .large },
                set: { if $0 == .large && compact { expanded = true } }
            ))
            .presentationDragIndicator(compact ? .visible : .automatic)
            .onGeometryChange(for: CGFloat.self) { geometry in
                (geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom).rounded()
            } action: { height in
                if editingInsideDetails != nil { sheetHeight = height }
            }
            .onChange(of: editingTitle) { _, editing in
                if editing { expanded = true }
            }
            #endif
        }
        .task(id: meeting.eventID) { await load() }
        .onChange(of: proposedSlot, initial: true) { _, slot in preview?.show(slot, from: editorID) }
        .onDisappear { preview?.show(nil, from: editorID) }
        .onChange(of: compact) { _, quick in
            if !quick, !loading, source != nil { expanded = true }
        }
        .unsavedDraftGuard(hasUnsavedChanges: hasUnsavedChanges, isConfirmingDiscard: $confirmingDiscard) { returnToDetails() }
        .confirmationDialog(
            questionTitle,
            isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }),
            titleVisibility: .visible
        ) {
            if question == .endSeries {
                Button("End the series after this event") { save(scope: .occurrence) }
            } else {
                Button("This event") { save(scope: .occurrence) }
                if question == .thisFollowingOrAll {
                    Button("This and following events") { save(scope: .thisAndFollowing) }
                }
                Button("All events") { save(scope: .series) }
            }
            Button("Cancel", role: .cancel) { question = nil }
        } message: {
            if question == .endSeries {
                Text("This event and the ones before it stay; the ones after it are removed.")
            }
        }
        .confirmationDialog(
            deleteConfirmation?.title ?? "",
            isPresented: Binding(get: { deleteConfirmation != nil }, set: { if !$0 { deleteConfirmation = nil } }),
            titleVisibility: .visible
        ) {
            if deleteConfirmation == .recurring {
                Button("Delete this event only", role: .destructive) { performDelete(scope: .occurrence) }
                Button("Delete this and following", role: .destructive) { performDelete(scope: .thisAndFollowing) }
                Button("Delete entire series", role: .destructive) { performDelete(scope: .series) }
            } else if deleteConfirmation == .single {
                Button("Delete event", role: .destructive) { performDelete(scope: .occurrence) }
            }
            Button("Cancel", role: .cancel) { deleteConfirmation = nil }
        }
        .alert(editorAlert?.title ?? "", isPresented: Binding(
            get: { editorAlert != nil },
            set: { if !$0 { editorAlert = nil } }
        )) {
            Button("OK", role: .cancel) { editorAlert = nil }
        } message: {
            Text(editorAlert?.message ?? "")
        }
    }

    private var questionTitle: String {
        question == .endSeries ? "Stop repeating?" : "Change repeating event?"
    }

    private var eventForm: some View {
        ScrollViewReader { proxy in
        Form {
            if let source, source.isAllDay, source.availability == .free, source.canEditPersonal {
                Section {
                    Button {
                        AllDayBlocking.set(meeting, busy: true)
                        onComplete?()
                        dismiss()
                    } label: {
                        Label("Block this day", systemImage: "calendar.badge.clock")
                    }
                    .accessibilityIdentifier("event.blockDay")
                } footer: {
                    Text("It shows as Free, so it blocks nothing \u{2014} Calendly can book you that day. Blocking marks you Busy on your copy only: here, in Calendly, and on your other calendars.")
                }
            }
            Section {
                HStack {
                    #if os(macOS)
                    ZStack(alignment: .leading) {
                        if title.isEmpty {
                            Text("What’s happening?")
                                .foregroundStyle(DS.Palette.quietText)
                                .allowsHitTesting(false)
                        }
                        TextField("Event title", text: $title)
                            .labelsHidden()
                            .textFieldStyle(.plain)
                            .focused($editingTitle)
                            .accessibilityLabel("Event title")
                            .accessibilityIdentifier("eventEditor.title")
                            .onScrollVisibilityChange { titleVisible = $0 }
                            .disabled(!canEdit)
                    }
                    #else
                    TextField("Event title", text: $title, prompt: Text("What’s happening?"))
                        .labelsHidden()
                        .focused($editingTitle)
                        .accessibilityLabel("Event title")
                        .accessibilityIdentifier("eventEditor.title")
                        .onScrollVisibilityChange { titleVisible = $0 }
                        .disabled(!canEdit)
                    #endif
                    if savingElsewhere {
                        EventSyncBadge(state: .syncing)
                    }
                }
                if !compact {
                    EventLocationField(location: $location, structuredLocation: $structuredLocation)
                        .disabled(!canEdit)
                    if let joinURL = meeting.joinURL {
                        Link(destination: joinURL) {
                            Label(
                                meeting.platform.map { "Join \($0.label)" } ?? "Join meeting",
                                systemImage: "video.fill"
                            )
                        }
                    }
                }
            } header: {
                #if os(macOS)
                if !compact { Text("Event") }
                #endif
            }

            Section {
                if !compact {
                    Toggle("All-day", isOn: $isAllDay)
                        .disabled(!canEdit)
                }
                if isAllDay {
                    DateField("Starts", selection: $start)
                        .disabled(!canEdit)
                        #if os(iOS)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        #endif
                    DateField("Ends", selection: $displayedEnd)
                        .disabled(!canEdit)
                        #if os(iOS)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        #endif
                } else {
                    MomentField("Starts", selection: $start)
                        .disabled(!canEdit)
                        .accessibilityIdentifier("eventEditor.starts")
                        .onScrollVisibilityChange { startVisible = $0 }
                        #if os(iOS)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        #endif
                    MomentField("Ends", selection: $displayedEnd)
                        .disabled(!canEdit)
                        .accessibilityIdentifier("eventEditor.ends")
                        .onScrollVisibilityChange { endVisible = $0 }
                        #if os(iOS)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        #endif
                    if !compact && canEdit {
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
                }
                if !compact {
                    if canEdit {
                        RepeatPicker(recurrence: $recurrence, start: start, isAllDay: isAllDay, identifier: "eventEditor")
                    } else {
                        LabeledContent("Repeat", value: Self.repeatWord(EventRepeat.preset(of: recurrence)))
                    }
                }
                if normalizedEnd <= normalizedStart {
                    Text("The event must end after it starts.")
                        .font(.footnote)
                        .foregroundStyle(DS.Palette.danger)
                } else if !isAllDay, let source, canEdit {
                    if let zone = source.timeZoneID.flatMap(TimeZone.init(identifier:)),
                       let sourceTime = AvailabilityTimeText.sourceTime(start: normalizedStart, end: normalizedEnd, in: zone) {
                        LabeledContent("Event time zone", value: sourceTime)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("eventEditor.sourceZone")
                    }
                    if EventEditOverlap.hasOverlap(start: normalizedStart, end: normalizedEnd,
                                                   sourceID: source.id, meetingID: meeting.eventID) {
                        EventEditOverlap(start: normalizedStart, end: normalizedEnd,
                                         sourceID: source.id, meetingID: meeting.eventID).equatable()
                    }
                }
                if compact {
                    Button { expanded = true } label: {
                        HStack {
                            Text("More options")
                            Spacer()
                            Image(systemName: "chevron.down").accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .accessibilityHint("Show location, all-day, repeat, guests, calendar, alerts and other details")
                    .accessibilityIdentifier("eventEditor.more")
                }
            } header: {
                if !compact { Text("When") }
            } footer: {
                if !compact, canEdit, source?.isRecurring == true,
                   let initial = initialDraft, recurrence != initial.recurrence {
                    Text("A change to Repeat applies to every event in the series.")
                }
            }
            if !compact { eventOptions }
        }
        .editingFormStyle()
        .onChange(of: start) { oldStart, newStart in
            guard !isAllDay else { return }
            displayedEnd = newStart.addingTimeInterval(max(15 * 60, displayedEnd.timeIntervalSince(oldStart)))
        }
        .onChange(of: isAllDay) {
            if isAllDay {
                displayedEnd = start
            } else if displayedEnd <= start {
                displayedEnd = start.addingTimeInterval(3_600)
            }
        }
        #if DEBUG && os(iOS)
        .task {
            if ProcessInfo.processInfo.arguments.contains("--event-editor-guests") {
                try? await Task.sleep(for: .milliseconds(350))
                proxy.scrollTo("eventEditor.guestsField", anchor: .center)
            }
        }
        #endif
        }
    }

    private var durationButtons: some View {
        let currentMinutes = Int(round(displayedEnd.timeIntervalSince(start) / 60))
        return ForEach([30, 45, 60, 120], id: \.self) { minutes in
            let selected = currentMinutes == minutes
            #if os(macOS)
            Button {
                displayedEnd = start.addingTimeInterval(TimeInterval(minutes * 60))
            } label: {
                Text(DS.duration(minutes: Double(minutes)))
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
            #else
            Button {
                displayedEnd = start.addingTimeInterval(TimeInterval(minutes * 60))
            } label: {
                Text(DS.duration(minutes: Double(minutes)))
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
            #endif
        }
    }

    @ViewBuilder private var eventCalendar: some View {
        if let source, source.access == .personalOnly {
            #if os(macOS) && BANANA_UNRELEASED
            if let organizer = source.attendees.first(where: \.isOrganizer) {
                LabeledContent("Organiser") {
                    EntityNameButton(reference: .guest(email: organizer.email, name: organizer.displayName, organizer: true, response: organizer.responseStatus)) {
                        Text(organizer.displayName ?? organizer.email)
                    }
                }
            } else { LabeledContent("Organiser", value: organizerName ?? "Someone else") }
            #else
            LabeledContent("Organiser", value: organizerName ?? "Someone else")
            #endif
        }
        if let source, source.canEdit {
            #if os(iOS)
            NavigationLink {
                CalendarDestinationPicker(calendars: calendarChoices, selection: Binding(
                    get: { destinationCalendarInfoID },
                    set: { if let id = $0 { destinationCalendarInfoID = id } }
                ))
            } label: {
                LabeledContent("Calendar") {
                    if let current = calendarChoices.first(where: { $0.id == destinationCalendarInfoID }) {
                        VStack(alignment: .trailing, spacing: DS.Space.hair) {
                            Text(current.title).foregroundStyle(.primary)
                            if !current.sourceTitle.isEmpty && current.sourceTitle != current.title {
                                Text(current.sourceTitle).font(.caption)
                            }
                        }
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Unavailable")
                    }
                }
            }
            .disabled(calendarChoices.isEmpty)
            .accessibilityIdentifier("eventEditor.calendar")
            #else
            Picker("Calendar", selection: $destinationCalendarInfoID) {
                if !calendarAvailable { Text("Unavailable").tag(destinationCalendarInfoID) }
                ForEach(calendarChoices) { calendar in
                    Text(destinationLabel(calendar)).tag(calendar.id)
                }
            }
            .accessibilityIdentifier("eventEditor.calendar")
            #endif
            if !calendarAvailable {
                Label(calendarChoices.isEmpty ? "No writable calendar is available." : "Choose an available calendar to save.",
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(DS.Palette.danger)
                    .accessibilityIdentifier("eventEditor.unavailable")
            }
        } else if let source {
            LabeledContent("Calendar") {
                HStack(spacing: 7) {
                    Circle()
                        .fill(calendarTint(smart.shownColor(source.calendarInfoID, google: source.calendarColorHex)))
                        .frame(width: 10, height: 10)
                    Text(readOnlyDestinationLabel(source))
                }
            }
        }
    }

    @ViewBuilder private var eventOptions: some View {
        GettingThereView(meeting: meeting, style: .form)

        if let source, canEdit || !source.attendees.isEmpty {
            guestsSection(source)
        }

        Section("Details") {
            eventCalendar
            EventAlertPickers(first: $firstAlert, second: $secondAlert, identifier: "eventEditor", mode: .edit)
                .disabled(source?.canEditPersonal != true)
            EventSchedulingPicker(title: "Show as", selection: $availability, choices: [.busy, .free]) {
                Text($0.title)
            }
            .accessibilityIdentifier("eventEditor.availability")
            .disabled(source?.canEditPersonal != true)
        }

        Section("Notes") {
            NotesField(title: "Notes", text: $notes, hasSectionTitle: true)
                .disabled(!canEdit)
        }

        if source?.access == .readOnly {
            Section {
                Label(
                    "This event can’t be changed from here: its calendar is read-only for you, or Google manages it.",
                    systemImage: "lock"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }

        if let link = source?.htmlLink {
            Section {
                Link(destination: link) {
                    Label("Open in Google Calendar", systemImage: "arrow.up.forward.app")
                }
            }
        }

        #if !os(macOS)
        if canEdit {
            Section {
                Button("Delete event", role: .destructive) { requestDelete() }
            }
        }
        #endif

        if let source, source.isAllDay {
            Section {
                Button {
                    AllDayHiding.hide(meeting)
                    onComplete?()
                    dismiss()
                } label: {
                    Label("Hide in Banana", systemImage: "eye.slash")
                }
                .accessibilityIdentifier("event.hideAllDay")
            } footer: {
                Text(source.access == .readOnly
                     ? "Birthdays come from Google Contacts, and Google doesn\u{2019}t let apps delete them. Hiding keeps this one off Banana every year; Settings \u{203A} All-day events lists what\u{2019}s hidden."
                     : "Keeps it off Banana every year without changing Google. Settings \u{203A} All-day events lists what\u{2019}s hidden.")
            }
        }
    }

    private func guestsSection(_ source: GoogleCalendarEvent) -> some View {
        Section {
            ForEach(source.attendees) { attendee in
                let removed = removedGuests.contains(attendee.email.lowercased())
                let person = GuestPerson(email: attendee.email, name: attendee.displayName)
                let statusText: String? = removed
                    ? "Removed on save"
                    : (attendee.isOrganizer ? "Organizer" : attendee.responseStatus.map(responseLabel))
                let detailLine: String? = {
                    var parts: [String] = []
                    if attendee.displayName != nil { parts.append(attendee.email) }
                    if let statusText, !statusText.isEmpty { parts.append(statusText) }
                    return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
                }()
                HStack(spacing: DS.Space.m) {
                    GuestAvatar(person: person)
                    VStack(alignment: .leading, spacing: DS.Space.hair) {
                        #if os(macOS) && BANANA_UNRELEASED
                        EntityNameButton(reference: .guest(email: attendee.email, name: attendee.displayName, organizer: attendee.isOrganizer, response: attendee.responseStatus)) {
                            Text(attendee.displayName ?? attendee.email)
                                .strikethrough(removed)
                                .foregroundStyle(removed ? .secondary : .primary)
                        }
                        #else
                        Text(attendee.displayName ?? attendee.email)
                            .strikethrough(removed)
                            .foregroundStyle(removed ? .secondary : .primary)
                        #endif
                        if let detailLine {
                            Text(detailLine)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    HStack(spacing: DS.Space.s) {
                        if !removed, let status = attendee.responseStatus {
                            EventAttendeeStatusIcon(status: status)
                                .font(.subheadline)
                        }
                        if canEdit, !attendee.isOrganizer, !attendee.isCurrentUser {
                            Button {
                                let email = attendee.email.lowercased()
                                if removed { removedGuests.remove(email) } else { removedGuests.insert(email) }
                            } label: {
                                Group {
                                    if removed {
                                        Image(systemName: "arrow.uturn.backward.circle")
                                            .foregroundStyle(.secondary)
                                    } else {
                                        PaletteDismissIcon()
                                    }
                                }
                                #if os(iOS)
                                .frame(width: 18, height: 32, alignment: .trailing)
                                .contentShape(Rectangle())
                                #endif
                            }
                            #if os(iOS)
                            .buttonStyle(.plain)
                            #else
                            .iconButton()
                            #endif
                            .tint(.secondary)
                            .accessibilityLabel(removed ? "Keep \(attendee.displayName ?? attendee.email)"
                                                        : "Remove \(attendee.displayName ?? attendee.email)")
                        } else if canEdit {
                            Color.clear
                                #if os(iOS)
                                .frame(width: 18, height: 32)
                                #else
                                .frame(width: DS.Row.controlTarget, height: DS.Row.controlTarget)
                                #endif
                                .accessibilityHidden(true)
                        }
                    }
                }
                #if os(iOS)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                #endif
                .accessibilityIdentifier("eventEditor.guest")
            }
            ForEach(addedGuests) { person in
                HStack(spacing: DS.Space.m) {
                    GuestAvatar(person: person)
                    VStack(alignment: .leading, spacing: DS.Space.hair) {
                        Text(person.displayName)
                        Text(person.name == nil ? "Invited when you save" : "\(person.email) \u{00B7} invited when you save")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { addedGuests.removeAll { $0.email == person.email } } label: {
                        PaletteDismissIcon()
                            #if os(iOS)
                            .frame(width: 18, height: 32, alignment: .trailing)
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
                #if os(iOS)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                #endif
                .accessibilityIdentifier("eventEditor.guest.added")
            }
            if canEdit {
                EventGuestField(
                    query: $guestQuery,
                    people: $people,
                    excludedEmails: excludedGuestEmails,
                    identifier: "eventEditor",
                    validateAddress: GoogleGuestPatch.isAddress
                ) { person, _ in
                    addGuest(person)
                }
                .id("eventEditor.guestsField")
            }
        } header: {
            Text(source.attendees.isEmpty ? "Guests" : "Guests \u{00B7} \(source.attendees.count)")
        } footer: {
            if let note = guestsFooter(source) {
                Text(note)
            }
        }
    }

    private func guestsFooter(_ source: GoogleCalendarEvent) -> String? {
        guard canEdit else { return nil }
        if !addedGuests.isEmpty || !removedGuests.isEmpty {
            var parts: [String] = []
            if !addedGuests.isEmpty { parts.append("emails an invitation to each guest you add") }
            if !removedGuests.isEmpty { parts.append("tells anyone you take off") }
            return "Saving " + parts.joined(separator: " and ") + "."
        }
        return nil
    }

    private var excludedGuestEmails: Set<String> {
        Set((source?.attendees.map { $0.email.lowercased() } ?? []) + addedGuests.map(\.email))
            .subtracting(removedGuests)
    }

    private func addGuest(_ person: GuestPerson) {
        if removedGuests.remove(person.email) != nil { return }
        guard source?.attendees.contains(where: { $0.email.lowercased() == person.email }) != true,
              !addedGuests.contains(where: { $0.email == person.email }) else { return }
        addedGuests.append(person)
    }

    private var guestChange: GoogleGuestChange {
        guard canEdit else { return GoogleGuestChange() }
        return GoogleGuestChange(adding: addedGuests.map(\.email), removing: removedGuests.sorted())
    }

    private func load() async {
        loading = true
        loadErrorMessage = nil
        editorAlert = nil
        initialDraft = nil
        do {
            let loaded: GoogleCalendarEvent
            if let preloaded { loaded = preloaded } else { loaded = try await google.event(for: meeting) }
            source = loaded
            let pending = meeting.eventID.flatMap { OccurrenceStore.shared.pendingEdits.edits[$0] }
            savingElsewhere = pending?.isPending == true
            var event = loaded
            if let pending {
                let fields = pending.applied(to: loaded.currentFields)
                event.title = fields.title
                event.start = fields.start
                event.end = fields.end
                event.location = fields.location
            }
            shown = event
            title = event.title
            start = event.start
            displayedEnd = event.isAllDay
                ? (Calendar.current.date(byAdding: .day, value: -1, to: event.end) ?? event.end)
                : event.end
            isAllDay = event.isAllDay
            location = event.location
            structuredLocation = nil
            notes = event.notes
            availability = event.availability
            destinationCalendarInfoID = event.calendarInfoID
            recurrence = event.recurrence
            addedGuests = []
            removedGuests = []
            guestQuery = ""
            switch event.reminders {
            case .calendarDefault:
                firstAlert = -2
                secondAlert = -1
            case .none:
                firstAlert = -1
                secondAlert = -1
            case .custom(let minutes):
                firstAlert = minutes.first ?? -1
                secondAlert = minutes.dropFirst().first ?? -1
            }
            initialDraft = currentDraft
        } catch {
            source = nil
            shown = nil
            initialDraft = nil
            loadErrorMessage = error.localizedDescription
        }
        loading = false
    }

    private var edited: GoogleCalendarEvent? {
        guard var event = source else { return nil }
        if event.canEdit {
            event.title = cleanTitle
            event.start = normalizedStart
            event.end = normalizedEnd
            event.isAllDay = isAllDay
            event.location = location
            event.notes = notes
        }
        event.availability = availability
        if firstAlert == -2 {
            event.reminders = .calendarDefault
        } else {
            let minutes = [firstAlert, secondAlert].filter { $0 >= 0 }
            event.reminders = minutes.isEmpty ? .none : .custom(minutes)
        }
        return event
    }

    private var repeatChanged: Bool {
        guard let source, canEdit else { return false }
        return recurrence != source.recurrence
    }

    private var fieldsChanged: Bool {
        guard let source, let shown, let edited else { return false }
        return edited.patchFields != shown.patchFields || destinationCalendarInfoID != source.calendarInfoID
    }

    private func requestSave() {
        guard canSave, let source else { return }
        let asked: GoogleEventEditQuestion
        if source.canEdit {
            asked = GoogleEventEditScope.question(
                isRecurring: source.isRecurring, repeatChanged: repeatChanged,
                repeatTurnedOff: repeatChanged && recurrence == .none,
                otherGuestCount: source.otherGuestCount + addedGuests.count + removedGuests.count,
                usesCount: source.recurrenceRules.contains { $0.uppercased().contains("COUNT=") })
        } else {
            asked = source.isRecurring ? .thisOrAll : .none
        }
        guard repeatChanged || fieldsChanged || !guestChange.isEmpty else {
            returnToDetails()
            return
        }
        if asked == .none {
            save(scope: source.isRecurring && repeatChanged ? .series : .occurrence)
        } else {
            question = asked
        }
    }

    private func save(scope: GoogleCalendarEventScope) {
        let asked = question
        question = nil
        guard canSave, let source, var edited else { return }
        var change = GoogleRecurrenceChange.unchanged
        var message = "Saved \u{201C}\(edited.title)\u{201D}"
        if asked == .endSeries {
            change = .endAfterOccurrence
            message = "\u{201C}\(edited.title)\u{201D} ends after this one"
        } else if repeatChanged, case .rule(let rule) = recurrence {
            change = .setRule(rule.rule(isAllDay: edited.isAllDay))
            if !source.isRecurring, let aligned = rule.alignedStart(edited.start) {
                let length = edited.end.timeIntervalSince(edited.start)
                edited.start = aligned
                edited.end = aligned.addingTimeInterval(length)
            }
            let summary = rule.summary(start: edited.start)
            message = "\u{201C}\(edited.title)\u{201D} now repeats " + summary.prefix(1).lowercased() + summary.dropFirst()
        } else if scope == .thisAndFollowing {
            message = "Saved \u{201C}\(edited.title)\u{201D} from this one on"
        }
        let guests = guestChange
        let removedNames = source.attendees
            .filter { removedGuests.contains($0.email.lowercased()) }
            .map { $0.displayName ?? $0.email }
        message += GoogleGuestChange.savedSuffix(invited: addedGuests.map(\.displayName), removed: removedNames)
        do {
            try smart.saveEventEdit(.init(
                original: source, edited: edited,
                destinationCalendarID: canEdit ? destinationCalendarInfoID : source.calendarInfoID,
                scope: scope, recurrence: change,
                fieldsChanged: edited.patchFields != source.patchFields || destinationCalendarInfoID != source.calendarInfoID,
                guests: guests,
                message: message))
        } catch {
            editorAlert = EventEditorAlert.saveFailure(detail: error.localizedDescription)
            return
        }
        onComplete?()
        dismiss()
    }

    private func returnToDetails() {
        if let editingInsideDetails { editingInsideDetails.wrappedValue = false }
        else { dismiss() }
    }

    private func requestCancel() {
        if hasUnsavedChanges {
            confirmingDiscard = true
        } else {
            returnToDetails()
        }
    }

    private func requestDelete() {
        guard let source else { return }
        deleteConfirmation = EventDeleteConfirmation.forEvent(isRecurring: source.isRecurring)
    }

    private func performDelete(scope: GoogleCalendarEventScope) {
        deleteConfirmation = nil
        guard let source else { return }
        let span: CalendarEditSpan
        switch scope {
        case .occurrence: span = .thisEvent
        case .thisAndFollowing: span = .futureEvents
        case .series: span = .allEvents
        }
        guard CalendarChanges.shared.delete(eventID: source.id, title: source.title, start: source.start,
                                            span: span) != nil else {
            editorAlert = EventEditorAlert.deleteFailure()
            return
        }
        onComplete?()
        dismiss()
    }

    private func responseLabel(_ status: String) -> String {
        switch status {
        case "accepted": return "Accepted"
        case "declined": return "Declined"
        case "tentative": return "Maybe"
        case "needsAction": return "Awaiting response"
        default: return status.capitalized
        }
    }

    private func destinationLabel(_ calendar: CalendarSourceInfo) -> String {
        let account = calendar.sourceTitle.isEmpty ? "Google" : calendar.sourceTitle
        return "\(calendar.title) \u{00B7} \(account)"
    }

    private func readOnlyDestinationLabel(_ event: GoogleCalendarEvent) -> String {
        guard let calendar = google.allCalendarInfos.first(where: { $0.id == event.calendarInfoID })
        else { return event.calendarTitle }
        return destinationLabel(calendar)
    }
}

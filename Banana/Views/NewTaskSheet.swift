import SwiftUI
#if os(macOS)
import AppKit
#endif

struct NewTaskSheet: View {
    @EnvironmentObject private var occurrences: OccurrenceStore
    @EnvironmentObject private var smart: SmartScheduleStore
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var hasTime = true
    @State private var day: Date
    @State private var time: Date
    @State private var duration = TaskDurationDraft(defaultMinutes: TaskDurationStore.defaultMinutes)
    @State private var notes = ""
    @State private var priority = 0
    @State private var recurrence: CalendarItemRecurrence = .never
    @State private var anchor: TimingAnchor?
    @State private var recurrenceHasEnd = false
    @State private var recurrenceEnd = Date()
    @State private var lists: [RemindersService.ReminderListInfo] = []
    @State private var listID: String?
    @AppStorage("taskAuthoringLastListID") private var lastListID = ""
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var loading = false
    @State private var initialTitle = ""
    @State private var initialNotes = ""
    @State private var confirmingDiscard = false
    @FocusState private var titleFocused: Bool
    private let reminderID: String?
    private var editingOccurrenceID: AppItemID?
    @State private var couldNotOpen = false
    private var isPreviewSample: Bool {
        #if DEBUG
        reminderID?.hasPrefix("preview-") == true
        #else
        false
        #endif
    }
    private let tick: (done: Bool, toggle: () -> Void)?
    struct Missed {
        var note: String?
        var markMissed: (() -> Void)?

        @MainActor init?(_ occurrence: Occurrence) {
            guard !occurrence.completed, occurrence.missed != nil || occurrence.canBeMarkedMissed else { return nil }
            note = occurrence.missed?.text
            markMissed = occurrence.canBeMarkedMissed
                ? { Task { await OccurrenceStore.shared.markMissed(occurrence) } } : nil
        }
    }
    private let missed: Missed?

    private var embedded = false
    private var onAssistantSave: (() -> Void)? = nil
    @Environment(\.workspaceChrome) private var workspaceChrome

    init(reminderID: String? = nil, editingOccurrenceID: AppItemID? = nil, initialDue: Date? = nil, title: String? = nil,
         tick: (done: Bool, toggle: () -> Void)? = nil, missed: Missed? = nil) {
        self.reminderID = reminderID
        self.editingOccurrenceID = editingOccurrenceID
        self.tick = tick
        self.missed = missed
        if let title { _title = State(initialValue: title) }
        let initial = FiveMinuteGrid.snapped(
            initialDue ?? Date().addingTimeInterval(3_600))
        _day = State(initialValue: initial)
        _time = State(initialValue: initial)
    }

    init(assistantDraft: AssistantAction, embedded: Bool = false, onSave: @escaping () -> Void) {
        let parsedDate = assistantDraft.start.flatMap { try? Date($0, strategy: .iso8601) }
        let fallback = FiveMinuteGrid.snapped(Date().addingTimeInterval(3_600))
        self.reminderID = nil
        self.tick = nil
        self.missed = nil
        self.embedded = embedded
        self.onAssistantSave = onSave
        _title = State(initialValue: assistantDraft.title)
        _notes = State(initialValue: assistantDraft.notes ?? "")
        _priority = State(initialValue: assistantDraft.priority ?? 0)
        _hasTime = State(initialValue: assistantDraft.hasTime ?? (assistantDraft.start != nil))
        _day = State(initialValue: parsedDate ?? Date())
        _time = State(initialValue: parsedDate.map { FiveMinuteGrid.snapped($0) } ?? fallback)
    }

    private var cleanTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var due: Date {
        let calendar = Calendar.current
        guard hasTime else { return calendar.startOfDay(for: day) }
        let clock = calendar.dateComponents([.hour, .minute], from: time)
        let exact = calendar.date(
            bySettingHour: clock.hour ?? 9,
            minute: clock.minute ?? 0,
            second: 0,
            of: day
        ) ?? day
        return FiveMinuteGrid.snapped(exact)
    }

    private var selectedList: RemindersService.ReminderListInfo? {
        lists.first { $0.id == listID }
    }

    private var conflicts: [Occurrence] {
        guard hasTime else { return [] }
        return schedulingConflicts(
            in: occurrences,
            from: due,
            to: due.addingTimeInterval(TimeInterval(duration.minutes * 60))
        ).filter { $0.id != editingOccurrenceID }
    }

    private var hasUnsavedChanges: Bool {
        title != initialTitle || notes != initialNotes || priority != 0 || recurrence != .never
    }

    private func requestCancel() {
        if hasUnsavedChanges {
            confirmingDiscard = true
        } else {
            dismiss()
        }
    }

    var body: some View {
        Group {
            if embedded {
                VStack(alignment: .leading, spacing: 20) {
                    InlineEditorSections { taskSections }
                    if workspaceChrome != .sheetToolbar {
                        Button("Save reminder") { save() }
                            .buttonStyle(.borderedProminent)
                            .disabled(cleanTitle.isEmpty || saving || loading)
                            .accessibilityIdentifier("task.save")
                    }
                }
                .toolbar {
                    if workspaceChrome == .sheetToolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { save() }
                                .sheetConfirm()
                                .disabled(cleanTitle.isEmpty || saving || loading)
                                .accessibilityIdentifier("task.save")
                        }
                    }
                }
            } else {
                #if os(macOS)
                VStack(spacing: 0) {
                    MacSheetHeader(reminderID == nil ? "New Reminder" : "Edit Reminder")
                    Form {
                        taskSections
                    }
                    .editingFormStyle()
                    MacSheetFooter {
                        Button("Cancel") { requestCancel() }
                            .buttonStyle(.secondary)
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("sheet.cancel")
                        Button("Save") { save() }
                            .buttonStyle(.primary)
                            .disabled(cleanTitle.isEmpty || saving || loading)
                            .keyboardShortcut(.return, modifiers: .command)
                            .accessibilityIdentifier("task.save")
                    }
                }
                .background(Color(nsColor: .windowBackgroundColor))
                .frame(minWidth: 460, idealWidth: 480, maxWidth: .infinity,
                       minHeight: 480, idealHeight: 620, maxHeight: .infinity)
                .unsavedDraftGuard(hasUnsavedChanges: saving || hasUnsavedChanges, isConfirmingDiscard: $confirmingDiscard) { dismiss() }
                #else
                NavigationStack {
                    Form {
                        taskSections
                    }
                    .editingFormStyle()
                    .navigationTitle(reminderID == nil ? "New reminder" : "Edit reminder")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        SheetCancel { requestCancel() }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { save() }
                                .sheetConfirm()
                                .disabled(cleanTitle.isEmpty || saving || loading)
                                .keyboardShortcut(.return, modifiers: .command)
                        }
                    }
                    .unsavedDraftGuard(hasUnsavedChanges: saving || hasUnsavedChanges, isConfirmingDiscard: $confirmingDiscard) { dismiss() }
                }
                .ipadPageSheet()
                #endif
            }
        }
        .interactiveDismissDisabled(saving)
        .alert(reminderID == nil ? "Couldn’t create reminder" : (couldNotOpen ? "Couldn’t open reminder" : "Couldn’t save reminder"), isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .task { await loadLists() }
    }

    @ViewBuilder private var taskSections: some View {
        Section {
            #if os(macOS)
            ZStack(alignment: .topLeading) {
                if title.isEmpty {
                    Text("What needs doing?")
                        .foregroundStyle(DS.Palette.quietText)
                        .allowsHitTesting(false)
                }
                TextField("Reminder title", text: $title, axis: .vertical)
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .focused($titleFocused)
                    .accessibilityIdentifier("task.title")
            }
            #else
            TextField("Reminder title", text: $title, prompt: Text("Title"), axis: .vertical)
                .labelsHidden()
                .lineLimit(1...5)
                .focused($titleFocused)
                .accessibilityIdentifier("task.title")
            #endif
        } header: {
            #if os(macOS)
            if !embedded { Text("Reminder") }
            #endif
        }

        if let tick {
            Section {
                Button {
                    dismiss()
                    tick.toggle()
                } label: {
                    Label(tick.done ? "Mark as not done" : "Mark as done",
                          systemImage: tick.done ? "checkmark.circle.fill" : "circle")
                }
                .accessibilityIdentifier("task.tick")
                if let markMissed = missed?.markMissed {
                    Button {
                        dismiss()
                        markMissed()
                    } label: {
                        Label("Missed it", systemImage: "xmark.circle")
                    }
                    .accessibilityIdentifier("task.missed")
                }
            } footer: {
                if let note = missed?.note { Text(note) }
            }
        }

        Section {
            if reminderID == nil {
                DateField("Date", selection: $day, from: Calendar.current.startOfDay(for: Date()))
            } else {
                DateField("Date", selection: $day)
            }
            Toggle("Specific time", isOn: $hasTime)
            if hasTime {
                TimeField("Time", selection: $time)
                Picker(smart.settings.reserveTaskTime ? "Block time" : "Takes", selection: $duration.minutes) {
                    ForEach(TaskDurationStore.options, id: \.self) { minutes in
                        Text("\(minutes) min").tag(minutes)
                    }
                }
                .tint(.secondary)
                .accessibilityIdentifier("task.duration")
            }
            Picker("Repeat", selection: $recurrence) {
                ForEach(CalendarItemRecurrence.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .tint(.secondary)
            .accessibilityIdentifier("task.recurrence")
        } header: {
            Text("When")
        }
        if recurrence != .never {
            Section {
                TimingFields(anchor: $anchor, time: $time, others: anchorChoices, showsOwnTime: false, dateOnly: !hasTime)
            }
        }

        if !conflicts.isEmpty {
            AuthoringConflictSection(conflicts: conflicts)
        }

        Section("Details") {
            if embedded && !lists.isEmpty {
                Picker("List", selection: $listID) {
                    Text("Choose list").tag(String?.none)
                    ForEach(lists) { list in
                        Text("\(list.title) · \(list.sourceTitle)").tag(Optional(list.id))
                    }
                }
                .accessibilityIdentifier("task.list.destination")
            } else if let selectedList {
                #if os(macOS)
                Picker("List", selection: $listID) {
                    ForEach(lists) { list in
                        Text(list.sourceTitle.isEmpty || list.sourceTitle == list.title ? list.title : "\(list.title) · \(list.sourceTitle)")
                            .tag(Optional(list.id))
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("task.list.destination")
                #else
                NavigationLink {
                    ReminderDestinationPicker(lists: lists, selection: $listID)
                } label: {
                    LabeledContent("List") {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(selectedList.title).foregroundStyle(.primary)
                            Text(selectedList.sourceTitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("task.list.destination")
                #endif
            }
            Picker("Priority", selection: $priority) {
                Text("None").tag(0)
                Text("High").tag(1)
                Text("Medium").tag(5)
                Text("Low").tag(9)
            }
            .tint(.secondary)
            .accessibilityIdentifier("task.priority")
        }

        Section("Notes") {
            NotesField(title: "Notes", text: $notes, hasSectionTitle: true)
                .accessibilityIdentifier("task.notes")
        }
    }

    private func loadLists() async {
        lists = occurrences.writableReminderLists
        if let reminderID {
            loading = true
            if let draft = occurrences.editableTask(reminderID) {
                title = draft.title
                notes = draft.notes
                hasTime = draft.hasTime
                day = draft.due
                time = FiveMinuteGrid.snapped(draft.due)
                priority = draft.priority
                recurrence = draft.recurrence
                anchor = ReminderAnchors.shared.anchor(externalID: externalID(of: reminderID), title: draft.title)
                if anchor != nil, let usual = ReminderAnchors.shared.usualMinutes(
                    externalID: externalID(of: reminderID), title: draft.title),
                   let own = Calendar.current.date(bySettingHour: usual / 60, minute: usual % 60, second: 0, of: draft.due) {
                    time = own
                }
                duration.minutes = TaskDurationStore.shared.minutes(for: reminderID)
                listID = lists.first(where: { $0.id == draft.listID })?.id
                    ?? lists.first(where: \.isDefault)?.id
                    ?? lists.first?.id
                initialTitle = draft.title
                initialNotes = draft.notes
            } else if !isPreviewSample {
                couldNotOpen = true
                errorMessage = "This reminder no longer exists."
            }
            loading = false
        } else {
            listID = lists.first(where: { $0.id == lastListID })?.id
                ?? lists.first(where: \.isDefault)?.id
                ?? lists.first?.id
            initialTitle = title
            initialNotes = notes
            if !embedded { titleFocused = true }
        }
    }

    private func save() {
        guard !cleanTitle.isEmpty else { return }
        saving = true
        Task {
            do {
                try await duration.save(isNew: reminderID == nil, hasTime: hasTime) { durationMinutes in
                    if let reminderID {
                        try await occurrences.updateTask(
                            reminderID: reminderID,
                            title: cleanTitle,
                            due: due,
                            hasTime: hasTime,
                            durationMinutes: durationMinutes,
                            listID: listID,
                            notes: notes,
                            priority: priority,
                            recurrence: recurrence
                        )
                    } else {
                        try await occurrences.createTask(
                            title: cleanTitle,
                            due: due,
                            hasTime: hasTime,
                            durationMinutes: durationMinutes,
                            listID: listID,
                            notes: notes,
                            priority: priority,
                            recurrence: recurrence
                        )
                    }
                }
                if let listID { lastListID = listID }
                saveAnchor()
                saving = false
                if let onAssistantSave { onAssistantSave() }
                else { dismiss() }
            } catch {
                errorMessage = error.localizedDescription
                saving = false
            }
        }
    }
}

extension NewTaskSheet {
    var anchorChoices: [TimingAnchor.Moment] {
        var seen = Set<String>()
        let reminders = occurrences.occurrences
            .filter { $0.behavior == .task && $0.reminderID != reminderID && $0.title.lowercased() != cleanTitle.lowercased() }
            .compactMap { occurrence -> TimingAnchor.Moment? in
                guard seen.insert(occurrence.title.lowercased()).inserted else { return nil }
                return .reminder(id: occurrence.reminderExternalID ?? occurrence.title, title: occurrence.title)
            }
        #if BANANA_MODULE_FOOD
        guard FeatureAccessStore.fitnessAllowed else { return reminders }
        return reminders + AnchoredTimingHub.otherMoments(excluding: nil, supplements: WellnessStore.shared.supplements)
        #else
        return reminders
        #endif
    }

    func externalID(of reminderID: String) -> String? {
        occurrences.occurrences.first { $0.reminderID == reminderID }?.reminderExternalID
    }

    func saveAnchor() {
        let rules = ReminderAnchors.shared
        let external = reminderID.flatMap(externalID(of:))
        let had = rules.anchor(externalID: external, title: cleanTitle) != nil
        guard anchor != nil || had else { return }
        let clock = Calendar.current.dateComponents([.hour, .minute], from: time)
        rules.set(recurrence == .never ? nil : anchor, externalID: external, title: cleanTitle,
                  usualMinutes: hasTime ? (clock.hour ?? 20) * 60 + (clock.minute ?? 0) : nil)
    }
}

private struct ReminderDestinationPicker: View {
    let lists: [RemindersService.ReminderListInfo]
    @Binding var selection: String?
    @Environment(\.dismiss) private var dismiss

    private struct Account: Identifiable {
        let id: String
        let title: String
        let lists: [RemindersService.ReminderListInfo]
    }

    private var accounts: [Account] {
        Dictionary(grouping: lists, by: \.sourceID)
            .map { sourceID, lists in
                Account(
                    id: sourceID,
                    title: lists.first?.sourceTitle.isEmpty == false
                        ? lists.first!.sourceTitle : "On My Device",
                    lists: lists.sorted {
                        $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                    }
                )
            }
            .sorted {
                $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
    }

    var body: some View {
        List {
            ForEach(accounts) { account in
                Section(account.title) {
                    ForEach(account.lists) { list in
                        Button {
                            selection = list.id
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "list.bullet")
                                    .foregroundStyle(DS.Palette.accent)
                                Text(list.title).foregroundStyle(.primary)
                                Spacer()
                                if selection == list.id {
                                    Image(systemName: "checkmark")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(DS.Palette.accent)
                                }
                            }
                        }
                        .accessibilityLabel("\(list.title), \(account.title)")
                    }
                }
            }
        }
        .navigationTitle("Reminders list")
        .navigationBarTitleDisplayMode(.inline)
    }
}

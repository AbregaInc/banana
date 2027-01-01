import SwiftUI

enum WorkspaceChrome { case inline, sheetToolbar, answer }

private struct WorkspaceChromeKey: EnvironmentKey { static let defaultValue = WorkspaceChrome.inline }
extension EnvironmentValues {
    var workspaceChrome: WorkspaceChrome {
        get { self[WorkspaceChromeKey.self] }
        set { self[WorkspaceChromeKey.self] = newValue }
    }
}

#if BANANA_AI
struct WorkspaceObjectHeader: View {
    enum Status: Equatable {
        case draft, saving, saved, undoing, saveFailed, submitted, blocked(String), results
        case ready(String), working(String), done(String), failed(String)
        var label: String? {
            switch self {
            case .draft: "Draft"
            case .saving: "Saving"
            case .saved: "Saved"
            case .undoing: "Undoing"
            case .saveFailed: "Save failed"
            case .submitted: "Submitted"
            case .blocked(let reason): reason
            case .results: nil
            case .ready(let text): text
            case .working(let text): text
            case .done(let text): text
            case .failed(let text): text
            }
        }
        var symbol: String {
            switch self {
            case .draft, .ready: "pencil"
            case .saving, .working, .undoing, .submitted: "clock"
            case .saved, .done: "checkmark.circle.fill"
            case .saveFailed, .failed: "exclamationmark.circle"
            case .blocked: "exclamationmark.circle"
            case .results: "magnifyingglass"
            }
        }
        var isDraft: Bool {
            switch self { case .draft, .ready, .blocked: true; default: false }
        }
        var tint: Color {
            switch self {
            case .saved, .done: .green
            case .blocked, .saveFailed, .failed: .orange
            default: .secondary
            }
        }
    }

    let title: String
    let status: Status
    var request: String? = nil
    var dismissID = "assistant.workspace.dismiss"
    let dismiss: () -> Void
    @Environment(\.workspaceChrome) private var chrome

    private var showsTitle: Bool {
        switch chrome {
        case .inline: true
        case .sheetToolbar: !status.isDraft
        case .answer: status.isDraft
        }
    }

    private var showsButton: Bool {
        switch chrome {
        case .inline: true
        case .sheetToolbar: !status.isDraft
        case .answer: status.isDraft
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                if showsTitle { Text(title).font(.title3.weight(.semibold)).lineLimit(2) }
                Spacer()
                if showsButton {
                    Button(status.isDraft ? "Discard" : "Close", role: status.isDraft ? .destructive : nil, action: dismiss)
                        .accessibilityIdentifier(dismissID)
                }
            }
            if let label = status.label {
                Label(label, systemImage: status.symbol)
                    .font(.subheadline)
                    .foregroundStyle(status.tint)
                    .accessibilityIdentifier("assistant.workspace.status")
            }
            if let request, !request.isEmpty {
                Text("“\(request)”").font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

struct AssistantWorkspaceView: View {
    let action: AssistantAction
    var request: String? = nil
    @ObservedObject private var assistant = AssistantStore.shared
    @ObservedObject private var workspaceDrafts = AssistantStore.shared.workspaceDrafts
    #if BANANA_MODULE_FOOD
    @ObservedObject private var wellness = WellnessStore.shared
    #endif
    @ObservedObject private var calendarWrites = OccurrenceStore.shared.pendingWrites
    #if BANANA_MODULE_NOTES
    @ObservedObject private var noteStore = VoiceNoteStore.shared
    #endif
    #if !BANANA_PUBLIC
    @ObservedObject private var mailAccess = FeatureAccessStore.shared
    #endif
    @State private var expandedResult: String?
    #if BANANA_MODULE_FOOD
    @State private var editingSaved: MealEntry?
    #endif
    @State private var confirmingDiscard = false
    @State private var mailDraftSubmitMode: MailDraftSubmitMode?

    private enum MailDraftSubmitMode { case send, openInComposer, saveDraft }
    @Environment(\.workspaceChrome) private var chrome

    private var entry: AssistantWorkspaceDraftState.Entry {
        workspaceDrafts.entry(for: action)
    }

    private func draftBinding<Value: Equatable>(
        _ keyPath: WritableKeyPath<AssistantWorkspaceDraftState.Entry, Value>
    ) -> Binding<Value> {
        Binding(
            get: { workspaceDrafts.entry(for: action)[keyPath: keyPath] },
            set: { newValue in
                workspaceDrafts.update(for: action) { draft in
                    guard draft.canEdit else { return }
                    draft[keyPath: keyPath] = newValue
                }
            }
        )
    }

    private var hasUnsavedEdits: Bool {
        if case .done = status { return false }
        return status != .saved && status != .submitted && entry.isDirty
    }

    private func requestDismiss() {
        if hasUnsavedEdits {
            confirmingDiscard = true
        } else {
            Task { await assistant.dismissWorkspace(actionID: action.id) }
        }
    }

    @ViewBuilder private func actionButtonLabel(_ title: String, inProgress: Bool) -> some View {
        HStack(spacing: 6) {
            if inProgress {
                ProgressView()
                    .controlSize(.small)
            }
            Text(title)
        }
    }

    #if BANANA_MODULE_FOOD
    private var savedMeal: MealEntry? { wellness.meals.first { $0.id == UUID(uuidString: action.id) } }
    #endif
    #if BANANA_MODULE_NOTES
    private var savedNote: VoiceNote? { noteStore.notes.first { $0.id == UUID(uuidString: action.id) } }
    #endif
    private var eventWrite: PendingCalendarWrite? {
        guard let id = UUID(uuidString: action.id) else { return nil }
        return calendarWrites.pending.first { $0.input.assistantOperationID == id }
    }

    private var eventStatus: WorkspaceObjectHeader.Status {
        switch eventWrite?.state {
        case .writing: .saving
        case .awaitingReadBack: .saved
        case .failed: .saveFailed
        case nil:
            if let id = UUID(uuidString: action.id), calendarWrites.hasAssistantReceipt(id) { .saved }
            else { entry.eventSubmitted ? .submitted : .draft }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkspaceObjectHeader(title: title, status: status, request: request, dismiss: requestDismiss)
            switch action.kind {
            #if !BANANA_MODULE_FOOD
            case .meal, .mealUpdate, .takenLog: EmptyView()
            #endif
            #if !BANANA_MODULE_NOTES
            case .note, .noteUpdate: EmptyView()
            #endif
            #if BANANA_MODULE_FOOD
            case .meal:
                if let savedMeal {
                    SavedMealSummary(meal: savedMeal) { open("nutrition", itemID: "meal:\(savedMeal.id)") }
                        edit: { editingSaved = savedMeal }
                } else if let day = action.day.flatMap({ try? AssistantLocalDay.date($0) }), let id = UUID(uuidString: action.id) {
                    FoodTextCaptureView(assistantItems: AssistantWorkspace.mealItems(action), name: action.title, day: day, operationID: id, embedded: true)
                        .environmentObject(wellness)
                        .disabled(assistant.busy)
                }
            case .mealUpdate:
                mealUpdateContent
            case .takenLog:
                takenLogContent
            #endif
            case .event:
                if !eventStatus.isDraft {
                    if let write = eventWrite, write.isFailed {
                        if let problem = write.lastError {
                            Text(problem).foregroundStyle(.secondary)
                        }
                        Button("Retry") { OccurrenceStore.shared.retryPendingWrite(write.id) }
                            .disabled(assistant.busy)
                    }
                    Button("Show in Plan") { open("plan") }
                } else {
                    NewCalendarEventSheet(assistantDraft: action, words: action.sourceRequest, embedded: true) {
                        workspaceDrafts.update(for: action) { $0.eventSubmitted = true }
                        Task { await assistant.markWorkspaceActionsSaved([action.id]) }
                    }
                        .environmentObject(OccurrenceStore.shared)
                        .disabled(assistant.busy)
                }
            case .eventUpdate:
                eventUpdateContent
            case .eventCancel:
                eventCancelContent
            case .eventRsvp:
                eventRsvpContent
            case .mailDraft:
                mailDraftContent
            case .mailTriage:
                mailTriageContent
            case .whatsAppDraft:
                whatsAppDraftContent
            case .whatsAppTriage:
                whatsAppTriageContent
            #if BANANA_MODULE_NOTES
            case .note:
                if let savedNote {
                    Text(savedNote.transcript ?? "").textSelection(.enabled)
                    Button("Show in Notes") { open("notes", itemID: "note:\(savedNote.id)") }
                } else {
                    draftEditor("Note text", text: draftBinding(\.noteText))
                        .accessibilityIdentifier("assistant.workspace.noteText")
                    Button("Save note") {
                        do {
                            guard let id = UUID(uuidString: action.id) else { return }
                            try noteStore.addAssistantNote(id: id, text: entry.noteText)
                            Task { await assistant.markWorkspaceActionsSaved([action.id]) }
                        } catch { assistant.error = error.localizedDescription }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(assistant.busy || entry.noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("assistant.note.save")
                }
            case .noteUpdate:
                noteUpdateContent
            #endif
            case .task:
                if entry.taskSaved {
                    Button("Show in Plan") { open("plan") }
                } else {
                    NewTaskSheet(assistantDraft: action, embedded: true) {
                        workspaceDrafts.update(for: action) { $0.taskSaved = true }
                        Task { await assistant.markWorkspaceActionsSaved([action.id]) }
                    }
                        .environmentObject(OccurrenceStore.shared)
                        .environmentObject(SmartScheduleStore.shared)
                        .disabled(assistant.busy)
                }
            case .taskUpdate:
                taskUpdateContent
            case .alarm:
                alarmContent
            case .routineAction:
                routineActionContent
            case .search:
                if canShowSearchResults { searchResults }
                else { Text("Email access changed. Run the search again.").foregroundStyle(.secondary) }
            case .navigation:
                Button("Open \(action.title)") { open(action.section ?? "plan") }
                    .accessibilityIdentifier("assistant.workspace.openPage")
            }
        }
        .toolbar {
            if chrome == .sheetToolbar && status.isDraft {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Discard", role: .destructive, action: requestDismiss)
                        .accessibilityIdentifier("assistant.workspace.dismiss")
                }
            }
        }
        .confirmationDialog("Discard unsaved edits?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard edits", role: .destructive) {
                Task { await assistant.dismissWorkspace(actionID: action.id) }
            }
            Button("Keep open", role: .cancel) {}
        } message: {
            Text("Closing this draft will discard your changes.")
        }
        #if BANANA_MODULE_FOOD
        .sheet(item: $editingSaved) { meal in
            FoodTextCaptureView(editing: meal).environmentObject(wellness)
        }
        #endif
    }

    private var canAccessMailDraft: Bool {
        #if !BANANA_PUBLIC
        guard mailAccess.emailAvailable else { return false }
        guard let fingerprint = action.mailAccessFingerprint else { return true }
        return fingerprint == AssistantWorkspace.mailAccessFingerprint
        #else
        return false
        #endif
    }

    private var canShowSearchResults: Bool {
        guard action.kind == .search, action.section == AppSection.mail.rawValue else { return true }
        #if !BANANA_PUBLIC
        guard mailAccess.emailAvailable, let fingerprint = action.mailAccessFingerprint else { return false }
        return fingerprint == AssistantWorkspace.mailAccessFingerprint
        #else
        return false
        #endif
    }

    private var title: String {
        switch action.kind {
        #if BANANA_MODULE_FOOD
        case .meal: savedMeal.map { $0.name.isEmpty ? "Meal" : $0.name } ?? (action.title.isEmpty ? "Meal" : action.title)
        case .mealUpdate: action.mealAction == "delete" ? "Delete “\(action.title)”" : (action.title.isEmpty ? "Update meal" : action.title)
        case .takenLog: action.title.isEmpty ? "Log Taken" : action.title
        #else
        case .meal, .mealUpdate, .takenLog: action.title.isEmpty ? "Food" : action.title
        #endif
        case .event: action.title
        case .eventUpdate: action.title.isEmpty ? "Update event" : action.title
        case .eventCancel: action.title.isEmpty ? "Cancel event" : "Cancel “\(action.title)”"
        case .eventRsvp: action.title.isEmpty ? "Event RSVP" : action.title
        case .mailDraft:
            switch action.mailDraftMode {
            case "reply", "reply_all": action.title.isEmpty ? "Reply" : "Reply: \(action.title)"
            case "forward": action.title.isEmpty ? "Forward" : "Forward: \(action.title)"
            default: action.title.isEmpty ? "New email" : action.title
            }
        case .mailTriage: action.title
        case .whatsAppDraft: action.title.isEmpty ? "WhatsApp message" : action.title
        case .whatsAppTriage: action.title.isEmpty ? "WhatsApp action" : action.title
        case .task: action.title
        case .taskUpdate:
            switch action.taskAction {
            case "complete": "Mark “\(action.title)” done"
            case "reopen": "Reopen “\(action.title)”"
            case "delete": "Delete “\(action.title)”"
            default: "Update “\(action.title)”"
            }
        #if BANANA_MODULE_NOTES
        case .note: savedNote == nil ? "New note" : "Note saved"
        case .noteUpdate:
            if action.noteAction == "replace" { "Replace “\(action.originalTitle ?? action.title)”" }
            else { action.title.isEmpty ? "Update note" : action.title }
        #else
        case .note, .noteUpdate: "Note"
        #endif
        case .alarm: action.alarmAction == "cancel" ? "Cancel “\(action.title)”" : (action.title.isEmpty ? "New alarm" : action.title)
        case .routineAction:
            switch action.routineAction {
            case "complete_today": "Mark “\(action.title)” done today"
            case "skip_today": "Skip “\(action.title)” today"
            case "enable": "Turn on “\(action.title)”"
            case "disable": "Turn off “\(action.title)”"
            default: action.title.isEmpty ? "Routine" : action.title
            }
        case .search: action.title
        case .navigation: action.title
        }
    }

    private var status: WorkspaceObjectHeader.Status {
        switch action.kind {
        #if BANANA_MODULE_FOOD
        case .meal: return savedMeal == nil ? .draft : .saved
        case .mealUpdate:
            let isDelete = action.mealAction == "delete"
            return customStatus(
                from: entry.phase,
                ready: isDelete ? "Confirm deletion" : "Review changes",
                working: isDelete ? "Deleting…" : "Saving…",
                done: isDelete ? "Deleted" : "Updated",
                failed: isDelete ? "Couldn’t delete" : "Couldn’t save"
            )
        case .takenLog:
            let isSkip = action.takenStatus == "skipped"
            return customStatus(
                from: entry.phase,
                ready: "Ready to log",
                working: "Logging…",
                done: isSkip ? "Marked skipped" : "Logged",
                failed: "Couldn’t log"
            )
        #else
        case .meal, .mealUpdate, .takenLog: return .draft
        #endif
        #if BANANA_MODULE_NOTES
        case .note: return savedNote == nil ? .draft : .saved
        case .noteUpdate:
            let doneLabel: String = {
                switch action.noteAction {
                case "archive": return "Archived"
                case "unarchive": return "Unarchived"
                default: return "Updated"
                }
            }()
            return customStatus(
                from: entry.phase,
                ready: action.noteAction == "replace" ? "Replaces note" : "Confirm",
                working: "Updating…",
                done: doneLabel,
                failed: "Couldn’t update"
            )
        #else
        case .note, .noteUpdate: return .draft
        #endif
        case .task: return entry.taskSaved ? .saved : .draft
        case .taskUpdate:
            let isDelete = action.taskAction == "delete"
            let doneLabel = action.taskAction == "complete" ? "Done" : (isDelete ? "Deleted" : "Updated")
            return customStatus(
                from: entry.phase,
                ready: isDelete ? "Confirm deletion" : "Confirm",
                working: isDelete ? "Deleting…" : "Updating…",
                done: doneLabel,
                failed: "Couldn’t update"
            )
        case .alarm:
            let isCancel = action.alarmAction == "cancel"
            return customStatus(
                from: entry.phase,
                ready: isCancel ? "Confirm cancellation" : "Ready to set",
                working: isCancel ? "Cancelling…" : "Setting alarm…",
                done: isCancel ? "Alarm cancelled" : "Alarm set",
                failed: isCancel ? "Couldn’t cancel" : "Couldn’t set alarm"
            )
        case .routineAction:
            return customStatus(
                from: entry.phase,
                ready: "Confirm",
                working: "Updating…",
                done: "Done",
                failed: "Couldn’t update"
            )
        case .whatsAppDraft:
            return customStatus(
                from: entry.phase,
                ready: "Ready to send",
                working: "Sending…",
                done: "Sent",
                failed: "Couldn’t send"
            )
        case .whatsAppTriage:
            return customStatus(
                from: entry.phase,
                ready: "Confirm",
                working: "Updating…",
                done: "Done",
                failed: "Couldn’t update"
            )
        case .event: return eventStatus
        case .eventCancel:
            return customStatus(
                from: entry.phase,
                ready: "Confirm cancellation",
                working: "Cancelling…",
                done: "Cancelled",
                failed: "Couldn’t cancel"
            )
        case .eventUpdate:
            return headerStatus(from: entry.phase, blockedMessage: nil)
        case .eventRsvp:
            return customStatus(
                from: entry.phase,
                ready: "Confirm RSVP",
                working: "Sending RSVP…",
                done: "RSVP sent",
                failed: "Couldn’t send RSVP"
            )
        case .mailDraft:
            #if !BANANA_PUBLIC
            if entry.phase == .saved { return .done(entry.mailDraftWasSent ? "Sent" : "Saved to Drafts") }
            if entry.phase == .undoing { return .undoing }
            if !canAccessMailDraft { return .blocked("Email access changed") }
            let working = mailDraftSubmitMode == .send ? "Sending…" : "Saving…"
            return customStatus(from: entry.phase, ready: "Draft", working: working, done: "Saved", failed: "Couldn’t finish")
            #else
            return .blocked("Email unavailable")
            #endif
        case .mailTriage:
            if entry.phase == .saved { return .done("Done") }
            if entry.phase == .undoing { return .undoing }
            if !canAccessMailDraft { return .blocked("Email access changed") }
            return customStatus(from: entry.phase, ready: "Confirm", working: "Updating…", done: "Done", failed: "Couldn’t update")
        case .search, .navigation: return .results
        }
    }

    private func customStatus(
        from phase: AssistantWorkspaceDraftState.Phase,
        ready: String,
        working: String,
        done: String,
        failed: String
    ) -> WorkspaceObjectHeader.Status {
        switch phase {
        case .draft: return .ready(ready)
        case .saving: return .working(working)
        case .saved: return .done(done)
        case .undoing: return .undoing
        case .failed: return .failed(failed)
        }
    }

    private func headerStatus(from phase: AssistantWorkspaceDraftState.Phase, blockedMessage: String?) -> WorkspaceObjectHeader.Status {
        if let blockedMessage { return .blocked(blockedMessage) }
        switch phase {
        case .draft: return .draft
        case .saving: return .saving
        case .saved: return .saved
        case .undoing: return .undoing
        case .failed: return .saveFailed
        }
    }

    @ViewBuilder private var eventUpdateContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let origTitle = action.originalTitle, origTitle != action.title {
                diffRow(label: "Title", before: origTitle, after: action.title)
            }
            let beforeWhen = formattedEventRange(startISO: action.originalStart, endISO: action.originalEnd, isAllDay: action.originalIsAllDay ?? false)
            let afterWhen = formattedEventRange(startISO: action.start, endISO: action.end, isAllDay: action.isAllDay ?? false)
            if beforeWhen != afterWhen {
                diffRow(label: "Time", before: beforeWhen, after: afterWhen)
            } else if !afterWhen.isEmpty {
                Text(afterWhen).font(.subheadline).foregroundStyle(.secondary)
            }
            if action.originalLocation != action.location {
                diffRow(label: "Location", before: emptyFallback(action.originalLocation, "None"), after: emptyFallback(action.location, "None"))
            }
            if action.originalCalendarTitle != action.calendarTitle {
                diffRow(label: "Calendar", before: emptyFallback(action.originalCalendarTitle, "Calendar"), after: emptyFallback(action.calendarTitle, "Calendar"))
            }
            if action.originalNotes != action.notes {
                diffRow(label: "Notes", before: emptyFallback(action.originalNotes, "None"), after: emptyFallback(action.notes, "None"))
            }
            if let summary = action.recurrenceSummary, !summary.isEmpty {
                diffRow(label: "Repeat", before: action.isRecurring == true ? "Existing series" : "Does not repeat", after: summary)
            }
            if let added = action.addedGuests, !added.isEmpty {
                Text("Invite: \(added.joined(separator: ", "))").font(.subheadline)
            }
            if let removed = action.removedGuests, !removed.isEmpty {
                Text("Remove: \(removed.joined(separator: ", "))").font(.subheadline).foregroundStyle(.secondary)
            }
            let phase = entry.phase
            if action.isRecurring == true && action.recurrenceRule == nil && phase != .saved {
                scopePicker(allowFollowing: (action.guestCount ?? 0) == 0 && (action.addedGuests?.isEmpty ?? true) && (action.removedGuests?.isEmpty ?? true))
            }
            if let actionError = entry.actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if phase == .saved {
                Button("Show in Plan") { openEventInPlan() }
                    .accessibilityIdentifier("assistant.workspace.eventUpdate.showPlan")
            } else {
                HStack(spacing: 12) {
                    Button {
                        Task { await commitEventUpdate() }
                    } label: {
                        actionButtonLabel(phase == .failed ? "Retry" : "Save Changes", inProgress: phase == .saving)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(assistant.busy || phase == .saving)
                    .accessibilityIdentifier("assistant.workspace.eventUpdate.confirm")
                    Button("Open in Editor") { openEventInPlan() }
                        .buttonStyle(.bordered)
                        .disabled(assistant.busy || phase == .saving)
                        .accessibilityIdentifier("assistant.workspace.eventUpdate.openEditor")
                }
            }
        }
    }

    @ViewBuilder private var eventCancelContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            let whenText = formattedEventRange(startISO: action.start, endISO: action.end, isAllDay: action.isAllDay ?? false)
            if !whenText.isEmpty {
                Text(whenText).font(.subheadline).foregroundStyle(.secondary)
            }
            if let cal = action.calendarTitle, !cal.isEmpty {
                Text(cal).font(.subheadline).foregroundStyle(.secondary)
            }
            if let loc = action.location, !loc.isEmpty {
                Text(loc).font(.subheadline).foregroundStyle(.secondary)
            }
            if let guestCount = action.guestCount, guestCount > 0 {
                Text("Notifies \(guestCount) guest\(guestCount == 1 ? "" : "s")").font(.subheadline).foregroundStyle(.secondary)
            }
            let phase = entry.phase
            if action.isRecurring == true && phase != .saved {
                scopePicker(allowFollowing: true)
            }
            if let actionError = entry.actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if phase == .saved {
                Button("Show in Plan") { open(AppSection.plan.rawValue) }
                    .accessibilityIdentifier("assistant.workspace.eventCancel.showPlan")
            } else {
                Button(role: .destructive) {
                    Task { await commitEventCancel() }
                } label: {
                    actionButtonLabel(phase == .failed ? "Retry" : "Cancel Event", inProgress: phase == .saving)
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || phase == .saving)
                .accessibilityIdentifier("assistant.workspace.eventCancel.confirm")
            }
        }
    }

    @ViewBuilder private var eventRsvpContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            let whenText = formattedEventRange(startISO: action.start, endISO: action.end, isAllDay: action.isAllDay ?? false)
            if !whenText.isEmpty {
                Text(whenText).font(.subheadline).foregroundStyle(.secondary)
            }
            if let cal = action.calendarTitle, !cal.isEmpty {
                Text(cal).font(.subheadline).foregroundStyle(.secondary)
            }
            if let original = action.originalRsvp, !original.isEmpty {
                Text("Current: \(rsvpDisplayName(original))").font(.footnote).foregroundStyle(.secondary)
            }
            let phase = entry.phase
            if phase != .saved {
                Picker("RSVP", selection: draftBinding(\.rsvpChoice)) {
                    Text("Going").tag("accepted")
                    Text("Maybe").tag("tentative")
                    Text("Decline").tag("declined")
                }
                .pickerStyle(.segmented)
                .disabled(assistant.busy || phase == .saving)
                .accessibilityIdentifier("assistant.workspace.eventRsvp.picker")
            }
            if let actionError = entry.actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if phase == .saved {
                let confirmed = GoogleCalendarRSVP(rawValue: entry.rsvpChoice)?.confirmation(title: action.title) ?? "RSVP sent"
                Text(confirmed).font(.subheadline)
                Button("Show in Plan") { openEventInPlan() }
                    .accessibilityIdentifier("assistant.workspace.eventRsvp.showPlan")
            } else {
                Button {
                    Task { await commitEventRSVP() }
                } label: {
                    actionButtonLabel(phase == .failed ? "Retry" : "Send RSVP", inProgress: phase == .saving)
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || phase == .saving)
                .accessibilityIdentifier("assistant.workspace.eventRsvp.confirm")
            }
        }
    }

    private func draftEditor(_ label: String, text: Binding<String>) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        return TextEditor(text: text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 140)
            .padding(DS.Space.s)
            .background(.background, in: shape)
            .overlay { shape.strokeBorder(DS.Palette.separator).allowsHitTesting(false) }
            .accessibilityLabel(label)
    }

    private func mailDraftField(_ label: String, text: Binding<String>) -> some View {
        LabeledContent {
            TextField(label, text: text)
                .labelsHidden()
                .textFieldStyle(.plain)
                .foregroundStyle(.primary)
        } label: {
            Text(label).foregroundStyle(.secondary)
        }
        .font(.body)
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.s)
    }

    private func recipientField(_ title: String, text: Binding<String>) -> some View {
        LabeledContent {
            TextField(title, text: text, axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.plain)
                .foregroundStyle(.primary)
                .lineLimit(1...4)
        } label: {
            Text(title).foregroundStyle(.secondary)
        }
        .font(.body)
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.s)
            #if os(iOS)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()
            .accessibilityIdentifier("assistant.workspace.mailDraft." + title.lowercased())
    }

    @ViewBuilder private var mailDraftContent: some View {
        #if !BANANA_PUBLIC
        let current = entry
        let phase = current.phase
        if phase == .saved || phase == .undoing {
            VStack(alignment: .leading, spacing: 6) {
                if let actionError = current.actionError {
                    Text(actionError).font(.footnote).foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    if current.mailDraftWasSent, current.mailSentDraftID != nil {
                        Button {
                            Task { await undoMailSend() }
                        } label: {
                            actionButtonLabel("Undo Send", inProgress: phase == .undoing)
                        }
                        .buttonStyle(.bordered)
                        .disabled(assistant.busy || phase == .undoing)
                        .accessibilityIdentifier("assistant.workspace.mailDraft.undo")
                    }
                    Button("Open Messages") { open(AppSection.mail.rawValue) }
                        .disabled(phase == .undoing)
                        .accessibilityIdentifier("assistant.workspace.mailDraft.openMail")
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    if let account = action.mailAccount, !account.isEmpty {
                        LabeledContent {
                            Text(account).foregroundStyle(.secondary).lineLimit(1)
                        } label: {
                            Text("From").foregroundStyle(.secondary)
                        }
                        .font(.footnote)
                        .padding(.horizontal, DS.Space.m)
                        .padding(.vertical, 6)
                        Divider().padding(.leading, DS.Space.m)
                    }
                    recipientField("To", text: draftBinding(\.mailToText))
                    if !(action.mailCc ?? []).isEmpty || !current.mailCcText.isEmpty {
                        Divider().padding(.leading, DS.Space.m)
                        recipientField("Cc", text: draftBinding(\.mailCcText))
                    }
                    if !(action.mailBcc ?? []).isEmpty || !current.mailBccText.isEmpty {
                        Divider().padding(.leading, DS.Space.m)
                        recipientField("Bcc", text: draftBinding(\.mailBccText))
                    }
                    Divider().padding(.leading, DS.Space.m)
                    mailDraftField("Subject", text: draftBinding(\.mailSubjectText))
                        .accessibilityIdentifier("assistant.workspace.mailDraft.subject")
                }
                .background(.background, in: .rect(cornerRadius: DS.Radius.control))
                .overlay {
                    RoundedRectangle(cornerRadius: DS.Radius.control)
                        .strokeBorder(DS.Palette.separator)
                        .allowsHitTesting(false)
                }
                if let added = action.mailAddedRecipients, !added.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Added recipient")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                        Text(added.joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityIdentifier("assistant.workspace.mailDraft.addedRecipients")
                }
                draftEditor("Message body", text: draftBinding(\.mailBodyText))
                    .accessibilityIdentifier("assistant.workspace.mailDraft.body")
                if let actionError = current.actionError {
                    Text(actionError).font(.footnote).foregroundStyle(.orange)
                }
                HStack(spacing: 10) {
                    Button {
                        Task { await commitMailDraft(.send) }
                    } label: {
                        actionButtonLabel("Send", inProgress: phase == .saving && mailDraftSubmitMode == .send)
                    }
                        .buttonStyle(.borderedProminent)
                        .disabled(assistant.busy || phase == .saving || !canAccessMailDraft)
                        .accessibilityIdentifier("assistant.workspace.mailDraft.send")
                    Button {
                        Task { await commitMailDraft(.openInComposer) }
                    } label: {
                        actionButtonLabel("Edit in Mail", inProgress: phase == .saving && mailDraftSubmitMode == .openInComposer)
                    }
                        .buttonStyle(.bordered)
                        .disabled(assistant.busy || phase == .saving || !canAccessMailDraft)
                        .accessibilityIdentifier("assistant.workspace.mailDraft.openComposer")
                    Menu {
                        Button("Save Draft", systemImage: "tray.and.arrow.down") {
                            Task { await commitMailDraft(.saveDraft) }
                        }
                        .accessibilityIdentifier("assistant.workspace.mailDraft.save")
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            #if os(iOS)
                            .frame(minWidth: 44, minHeight: 44)
                            #else
                            .frame(minWidth: 28, minHeight: 28)
                            #endif
                            .contentShape(Rectangle())
                    }
                    #if os(macOS)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    #endif
                    .disabled(assistant.busy || phase == .saving || !canAccessMailDraft)
                    .accessibilityLabel("More draft options")
                }
            }
            .disabled(!current.canEdit)
        }
        #else
        Text("Email isn’t available in this build.").foregroundStyle(.secondary)
        #endif
    }

    @ViewBuilder private var mailTriageContent: some View {
        #if !BANANA_PUBLIC
        let current = entry
        let phase = current.phase
        let targets = action.mailTargets ?? []
        VStack(alignment: .leading, spacing: 8) {
            if let label = action.mailTriageLabel, !label.isEmpty {
                Text("Label: \(label)").font(.subheadline).foregroundStyle(.secondary)
            }
            if let iso = action.mailSnoozeUntil, let date = try? Date(iso, strategy: .iso8601) {
                Text("Until \(date.formatted(date: .abbreviated, time: .shortened))").font(.subheadline).foregroundStyle(.secondary)
            }
            if let rawURL = action.mailUnsubscribeURL, let host = URL(string: rawURL)?.host {
                Text("List: \(host)").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(targets.prefix(10)) { target in
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.subject).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text("\(target.sender) · \(target.date)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if let actionError = current.actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if phase == .saved || phase == .undoing {
                HStack(spacing: 12) {
                    if current.mailTriageReceipt != nil {
                        Button {
                            Task { await undoMailTriage() }
                        } label: {
                            actionButtonLabel("Undo", inProgress: phase == .undoing)
                        }
                        .buttonStyle(.bordered)
                        .disabled(assistant.busy || phase == .undoing)
                        .accessibilityIdentifier("assistant.workspace.mailTriage.undo")
                    }
                    Button("Open Messages") { open(AppSection.mail.rawValue) }
                        .disabled(phase == .undoing)
                        .accessibilityIdentifier("assistant.workspace.mailTriage.openMail")
                }
            } else {
                let isDestructive = action.mailTriageAction == "trash" || action.mailTriageAction == "unsubscribe"
                Button(role: isDestructive ? .destructive : nil) {
                    Task { await commitMailTriage() }
                } label: {
                    actionButtonLabel(phase == .failed ? "Retry" : "Confirm", inProgress: phase == .saving)
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || phase == .saving || !canAccessMailDraft)
                .accessibilityIdentifier("assistant.workspace.mailTriage.confirm")
            }
        }
        #else
        Text("Email isn’t available in this build.").foregroundStyle(.secondary)
        #endif
    }

    @ViewBuilder private var whatsAppDraftContent: some View {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        let current = entry
        let phase = current.phase
        if phase == .saved {
            Button("Open Messages") { open(AppSection.mail.rawValue) }
                .accessibilityIdentifier("assistant.workspace.whatsAppDraft.open")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: action.whatsAppIsGroup == true ? "person.2" : "person")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(action.whatsAppChatTitle ?? "WhatsApp")
                        .font(.subheadline.weight(.medium))
                    if action.whatsAppIsGroup == true {
                        Text("Group chat")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                    if action.whatsAppIsNewRecipient == true {
                        Text("New recipient")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                            .accessibilityIdentifier("assistant.workspace.whatsAppDraft.newRecipient")
                    }
                }
                draftEditor("WhatsApp message", text: draftBinding(\.whatsAppBodyText))
                    .accessibilityIdentifier("assistant.workspace.whatsAppDraft.body")
                if let actionError = current.actionError {
                    Text(actionError).font(.footnote).foregroundStyle(.orange)
                }
                Button {
                    Task { await commitWhatsAppDraft() }
                } label: {
                    actionButtonLabel(phase == .failed ? "Retry" : "Send Message", inProgress: phase == .saving)
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || phase == .saving || current.whatsAppBodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("assistant.workspace.whatsAppDraft.send")
            }
            .disabled(!current.canEdit)
        }
        #else
        Text("WhatsApp isn’t available in this build.").foregroundStyle(.secondary)
        #endif
    }

    @ViewBuilder private var whatsAppTriageContent: some View {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        let current = entry
        let phase = current.phase
        let targets = action.whatsAppTargets ?? []
        VStack(alignment: .leading, spacing: 8) {
            ForEach(targets.prefix(10)) { target in
                Label(target.title, systemImage: target.isGroup ? "person.2" : "message")
                    .font(.subheadline)
                    .lineLimit(1)
            }
            if let actionError = current.actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if phase == .saved {
                Button("Open Messages") { open(AppSection.mail.rawValue) }
                    .accessibilityIdentifier("assistant.workspace.whatsAppTriage.open")
            } else {
                let verb: String = {
                    switch action.whatsAppTriageAction {
                    case "archive": return "Archive"
                    case "unarchive": return "Unarchive"
                    case "mark_read": return "Mark as Read"
                    case "mark_unread": return "Mark as Unread"
                    default: return "Confirm"
                    }
                }()
                Button {
                    Task { await commitWhatsAppTriage() }
                } label: {
                    actionButtonLabel(phase == .failed ? "Retry" : verb, inProgress: phase == .saving)
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || phase == .saving)
                .accessibilityIdentifier("assistant.workspace.whatsAppTriage.confirm")
            }
        }
        #else
        Text("WhatsApp isn’t available in this build.").foregroundStyle(.secondary)
        #endif
    }

    @ViewBuilder private var taskUpdateContent: some View {
        let current = entry
        let phase = current.phase
        VStack(alignment: .leading, spacing: 10) {
            if let orig = action.originalTitle, orig != action.title {
                diffRow(label: "Title", before: orig, after: action.title)
            }
            if let newISO = action.start, let newDate = try? Date(newISO, strategy: .iso8601) {
                let formatted = action.hasTime == true
                    ? newDate.formatted(date: .abbreviated, time: .shortened)
                    : newDate.formatted(date: .abbreviated, time: .omitted)
                Text("Due: \(formatted)").font(.subheadline).foregroundStyle(.secondary)
            } else if let origISO = action.originalStart, let origDate = try? Date(origISO, strategy: .iso8601) {
                Text("Due: \(origDate.formatted(date: .abbreviated, time: .omitted))").font(.subheadline).foregroundStyle(.secondary)
            }
            if let notes = action.notes, !notes.isEmpty {
                Text(notes).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
            }
            if let actionError = current.actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if phase == .saved {
                Button("Show in Plan") { open(AppSection.plan.rawValue) }
                    .accessibilityIdentifier("assistant.workspace.taskUpdate.showPlan")
            } else {
                let isDelete = action.taskAction == "delete"
                let verb: String = {
                    switch action.taskAction {
                    case "complete": return "Mark Done"
                    case "reopen": return "Reopen"
                    case "delete": return "Delete Reminder"
                    default: return "Save Changes"
                    }
                }()
                Button(role: isDelete ? .destructive : nil) {
                    Task { await commitTaskUpdate() }
                } label: {
                    actionButtonLabel(phase == .failed ? "Retry" : verb, inProgress: phase == .saving)
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || phase == .saving)
                .accessibilityIdentifier("assistant.workspace.taskUpdate.confirm")
            }
        }
    }

    #if BANANA_MODULE_NOTES
    @ViewBuilder private var noteUpdateContent: some View {
        let current = entry
        let phase = current.phase
        let isTextEdit = action.noteAction == "append" || action.noteAction == "replace"
        VStack(alignment: .leading, spacing: 10) {
            if isTextEdit && phase != .saved {
                if action.noteAction == "replace" {
                    Label("This replaces the existing text in this note.", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                draftEditor("Note text", text: draftBinding(\.noteText))
                    .accessibilityIdentifier("assistant.workspace.noteUpdate.text")
            } else if let preview = action.notes, !preview.isEmpty {
                Text(preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
            }
            if let actionError = current.actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if phase == .saved {
                Button("Show in Notes") {
                    if let id = action.targetNoteID { open(AppSection.notes.rawValue, itemID: "note:\(id)") }
                    else { open(AppSection.notes.rawValue) }
                }
                .accessibilityIdentifier("assistant.workspace.noteUpdate.showNotes")
            } else {
                let verb: String = {
                    switch action.noteAction {
                    case "append": return "Add to Note"
                    case "replace": return "Replace Note"
                    case "archive": return "Archive Note"
                    case "unarchive": return "Unarchive Note"
                    default: return "Confirm"
                    }
                }()
                Button {
                    Task { await commitNoteUpdate() }
                } label: {
                    actionButtonLabel(phase == .failed ? "Retry" : verb, inProgress: phase == .saving)
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || phase == .saving || (isTextEdit && current.noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                .accessibilityIdentifier("assistant.workspace.noteUpdate.confirm")
            }
        }
        .disabled(!current.canEdit)
    }
    #endif

    @ViewBuilder private var alarmContent: some View {
        let current = entry
        let phase = current.phase
        let isCancel = action.alarmAction == "cancel"
        VStack(alignment: .leading, spacing: 10) {
            if let iso = action.start, let fire = try? Date(iso, strategy: .iso8601) {
                Label(fire.formatted(date: .abbreviated, time: .shortened), systemImage: "alarm")
                    .font(.subheadline.weight(.medium))
            }
            if !isCancel && phase != .saved {
                TextField("Alarm label", text: draftBinding(\.alarmLabelText))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("assistant.workspace.alarm.label")
            }
            if let actionError = current.actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if phase == .saved {
                Button("Show in Plan") { open(AppSection.plan.rawValue) }
                    .accessibilityIdentifier("assistant.workspace.alarm.showPlan")
            } else {
                Button(role: isCancel ? .destructive : nil) {
                    Task { await commitAlarm() }
                } label: {
                    actionButtonLabel(phase == .failed ? "Retry" : (isCancel ? "Cancel Alarm" : "Set Alarm"), inProgress: phase == .saving)
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || phase == .saving)
                .accessibilityIdentifier("assistant.workspace.alarm.confirm")
            }
        }
        .disabled(!current.canEdit)
    }

    @ViewBuilder private var routineActionContent: some View {
        let current = entry
        let phase = current.phase
        VStack(alignment: .leading, spacing: 10) {
            if let actionError = current.actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if phase == .saved {
                Button("Show in Routines") { open(AppSection.routines.rawValue) }
                    .accessibilityIdentifier("assistant.workspace.routine.show")
            } else {
                let verb: String = {
                    switch action.routineAction {
                    case "complete_today": return "Mark Done Today"
                    case "skip_today": return "Skip Today"
                    case "enable": return "Turn On Routine"
                    case "disable": return "Turn Off Routine"
                    default: return "Confirm"
                    }
                }()
                Button {
                    Task { await commitRoutineAction() }
                } label: {
                    actionButtonLabel(phase == .failed ? "Retry" : verb, inProgress: phase == .saving)
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || phase == .saving)
                .accessibilityIdentifier("assistant.workspace.routine.confirm")
            }
        }
    }

    #if BANANA_MODULE_FOOD
    @ViewBuilder private var takenLogContent: some View {
        let current = entry
        let phase = current.phase
        let items = action.takenItems ?? []
        let isSkipped = action.takenStatus == "skipped"
        VStack(alignment: .leading, spacing: 8) {
            if let day = action.day, let dayDate = try? AssistantLocalDay.date(day) {
                Text(Calendar.app.isDateInToday(dayDate) ? "Today" : dayDate.formatted(date: .abbreviated, time: .omitted))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                HStack(spacing: 6) {
                    Image(systemName: item.kind == "medication" ? "cross.case.fill" : "pills.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(item.name).font(.subheadline.weight(.medium))
                    if !item.dose.isEmpty {
                        Text("· \(item.dose)").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            if let actionError = current.actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if phase == .saved {
                Button("Show in Taken") { open(AppSection.nutrition.rawValue) }
                    .accessibilityIdentifier("assistant.workspace.takenLog.show")
            } else {
                Button {
                    Task { await commitTakenLog() }
                } label: {
                    actionButtonLabel(phase == .failed ? "Retry" : (isSkipped ? "Mark Skipped" : "Log as Taken"), inProgress: phase == .saving)
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || phase == .saving)
                .accessibilityIdentifier("assistant.workspace.takenLog.confirm")
            }
        }
    }

    @ViewBuilder private var mealUpdateContent: some View {
        let current = entry
        let phase = current.phase
        let isDelete = action.mealAction == "delete"
        VStack(alignment: .leading, spacing: 8) {
            if let day = action.day, let dayDate = try? AssistantLocalDay.date(day) {
                Text(Calendar.app.isDateInToday(dayDate) ? "Today" : dayDate.formatted(date: .abbreviated, time: .omitted))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let foods = action.foods, !foods.isEmpty {
                ForEach(Array(foods.enumerated()), id: \.offset) { _, food in
                    Text("\(food.name) · \(food.quantity)").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if let actionError = current.actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if phase == .saved {
                Button("Show in Food") { open(AppSection.nutrition.rawValue) }
                    .accessibilityIdentifier("assistant.workspace.mealUpdate.show")
            } else {
                Button(role: isDelete ? .destructive : nil) {
                    Task { await commitMealUpdate() }
                } label: {
                    actionButtonLabel(phase == .failed ? "Retry" : (isDelete ? "Delete Meal" : "Save Changes"), inProgress: phase == .saving)
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || phase == .saving)
                .accessibilityIdentifier("assistant.workspace.mealUpdate.confirm")
            }
        }
    }
    #endif

    @ViewBuilder private func diffRow(label: String, before: String, after: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(before).font(.subheadline).foregroundStyle(.secondary).strikethrough(true, color: .secondary)
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                Text(after).font(.subheadline.weight(.medium))
            }
        }
    }

    @ViewBuilder private func scopePicker(allowFollowing: Bool) -> some View {
        Picker("Apply to", selection: draftBinding(\.scopeChoice)) {
            Text("This event").tag("occurrence")
            if allowFollowing {
                Text("This & following").tag("this_and_following")
            }
            Text("All events").tag("series")
        }
        .pickerStyle(.segmented)
        .disabled(assistant.busy || entry.phase == .saving)
        .accessibilityIdentifier("assistant.workspace.eventScope")
    }

    private var selectedCalendarScope: GoogleCalendarEventScope {
        switch entry.scopeChoice {
        case "series": return .series
        case "this_and_following": return .thisAndFollowing
        default: return .occurrence
        }
    }

    private func commitEventUpdate() async {
        guard entry.canEdit else { return }
        let scope = selectedCalendarScope
        workspaceDrafts.update(for: action) { draft in
            draft.phase = .saving
            draft.actionError = nil
        }
        do {
            try await AssistantWorkspace.executeEventUpdate(action, scope: scope)
            workspaceDrafts.updateIfPresent(for: action.id) { draft in
                draft.phase = .saved
            }
            await assistant.markWorkspaceActionsSaved([action.id])
        } catch {
            workspaceDrafts.updateIfPresent(for: action.id) { draft in
                draft.actionError = error.localizedDescription
                draft.phase = .failed
            }
        }
    }

    private func commitEventCancel() async {
        guard entry.canEdit else { return }
        let scope = selectedCalendarScope
        workspaceDrafts.update(for: action) { draft in
            draft.phase = .saving
            draft.actionError = nil
        }
        do {
            try await AssistantWorkspace.executeEventCancel(action, scope: scope)
            workspaceDrafts.updateIfPresent(for: action.id) { draft in
                draft.phase = .saved
            }
            await assistant.markWorkspaceActionsSaved([action.id])
        } catch {
            workspaceDrafts.updateIfPresent(for: action.id) { draft in
                draft.actionError = error.localizedDescription
                draft.phase = .failed
            }
        }
    }

    private func commitEventRSVP() async {
        guard entry.canEdit else { return }
        let choice = entry.rsvpChoice
        workspaceDrafts.update(for: action) { draft in
            draft.phase = .saving
            draft.actionError = nil
        }
        do {
            let response = GoogleCalendarRSVP(rawValue: choice) ?? .accepted
            try await AssistantWorkspace.executeEventRSVP(action, response: response)
            workspaceDrafts.updateIfPresent(for: action.id) { draft in
                draft.phase = .saved
            }
            await assistant.markWorkspaceActionsSaved([action.id])
        } catch {
            workspaceDrafts.updateIfPresent(for: action.id) { draft in
                draft.actionError = error.localizedDescription
                draft.phase = .failed
            }
        }
    }

    #if !BANANA_PUBLIC
    private func parseEmailField(_ raw: String) -> [String] {
        raw.split { $0 == "," || $0 == ";" }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    private func commitMailDraft(_ mode: MailDraftSubmitMode) async {
        let current = entry
        guard current.canEdit else { return }
        mailDraftSubmitMode = mode
        defer { mailDraftSubmitMode = nil }
        workspaceDrafts.update(for: action) { draft in
            draft.phase = .saving
            draft.actionError = nil
        }
        do {
            let reviewed = MailReviewedDraft(to: parseEmailField(current.mailToText), cc: parseEmailField(current.mailCcText),
                bcc: parseEmailField(current.mailBccText), subject: current.mailSubjectText.trimmingCharacters(in: .whitespacesAndNewlines),
                body: current.mailBodyText.trimmingCharacters(in: .whitespacesAndNewlines))
            switch mode {
            case .send:
                let draftID = try await AssistantWorkspace.sendMailDraft(action, reviewed: reviewed)
                workspaceDrafts.updateIfPresent(for: action.id) { draft in
                    draft.mailSentDraftID = draftID
                    draft.mailDraftWasSent = true
                    draft.phase = .saved
                }
                let actionID = action.id
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(5))
                    workspaceDrafts.updateIfPresent(for: actionID) { draft in
                        if draft.phase == .saved && draft.mailDraftWasSent && draft.mailSentDraftID == draftID {
                            draft.mailSentDraftID = nil
                        }
                    }
                }
            case .openInComposer:
                _ = try await AssistantWorkspace.saveMailDraft(action, reviewed: reviewed, openInComposer: true)
                workspaceDrafts.updateIfPresent(for: action.id) { draft in
                    draft.mailDraftWasSent = false
                    draft.phase = .saved
                }
            case .saveDraft:
                _ = try await AssistantWorkspace.saveMailDraft(action, reviewed: reviewed, openInComposer: false)
                workspaceDrafts.updateIfPresent(for: action.id) { draft in
                    draft.mailDraftWasSent = false
                    draft.phase = .saved
                }
            }
            await assistant.markWorkspaceActionsSaved([action.id])
        } catch {
            workspaceDrafts.updateIfPresent(for: action.id) { draft in
                draft.actionError = error.localizedDescription
                draft.phase = .failed
            }
        }
    }

    private func commitMailTriage() async {
        guard entry.canEdit else { return }
        workspaceDrafts.update(for: action) { draft in
            draft.phase = .saving
            draft.actionError = nil
        }
        do {
            let receipt = try await AssistantWorkspace.executeMailTriage(action)
            workspaceDrafts.updateIfPresent(for: action.id) { draft in
                draft.mailTriageReceipt = receipt
                draft.phase = .saved
            }
            await assistant.markWorkspaceActionsSaved([action.id])
        } catch {
            workspaceDrafts.updateIfPresent(for: action.id) { draft in
                draft.actionError = error.localizedDescription
                draft.phase = .failed
            }
        }
    }

    private func undoMailTriage() async {
        await workspaceDrafts.undoMailTriage(for: action) { receipt in
            await AssistantWorkspace.undoMailTriage(receipt)
        }
    }

    private func undoMailSend() async {
        await workspaceDrafts.undoMailSend(for: action) { draftID in
            await AssistantWorkspace.cancelSentMailDraft(draftID)
        }
    }
    #endif

    private func commitSimpleAction(_ work: () async throws -> Void) async {
        guard entry.canEdit else { return }
        workspaceDrafts.update(for: action) { draft in
            draft.phase = .saving
            draft.actionError = nil
        }
        do {
            try await work()
            workspaceDrafts.updateIfPresent(for: action.id) { draft in
                draft.phase = .saved
            }
            await assistant.markWorkspaceActionsSaved([action.id])
        } catch {
            workspaceDrafts.updateIfPresent(for: action.id) { draft in
                draft.actionError = error.localizedDescription
                draft.phase = .failed
            }
        }
    }

    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    private func commitWhatsAppDraft() async {
        let body = entry.whatsAppBodyText
        await commitSimpleAction {
            try await AssistantWorkspace.sendWhatsAppMessage(action, body: body)
        }
    }

    private func commitWhatsAppTriage() async {
        await commitSimpleAction {
            try await AssistantWorkspace.executeWhatsAppTriage(action)
        }
    }
    #endif

    private func commitTaskUpdate() async {
        await commitSimpleAction {
            try await AssistantWorkspace.executeTaskUpdate(action)
        }
    }

    #if BANANA_MODULE_NOTES
    private func commitNoteUpdate() async {
        let edited = entry.noteText
        await commitSimpleAction {
            try await AssistantWorkspace.executeNoteUpdate(action, editedText: edited)
        }
    }
    #endif

    private func commitAlarm() async {
        let label = entry.alarmLabelText
        await commitSimpleAction {
            try await AssistantWorkspace.executeAlarm(action, editedLabel: label)
        }
    }

    private func commitRoutineAction() async {
        await commitSimpleAction {
            try await AssistantWorkspace.executeRoutineAction(action)
        }
    }

    #if BANANA_MODULE_FOOD
    private func commitTakenLog() async {
        await commitSimpleAction {
            try await AssistantWorkspace.executeTakenLog(action)
        }
    }

    private func commitMealUpdate() async {
        await commitSimpleAction {
            try await AssistantWorkspace.executeMealUpdate(action)
        }
    }
    #endif

    private func openEventInPlan() {
        if let targetID = action.targetEventID,
           let route = GoogleCalendarIDs.rawEventRoute(from: targetID) {
            let startDate = (action.originalStart ?? action.start).flatMap { try? Date($0, strategy: .iso8601) }
            PlanOpenRequests.shared.pending = .init(calendarID: route.calendarID, eventID: route.eventID, start: startDate)
        }
        open(AppSection.plan.rawValue)
    }

    private func formattedEventRange(startISO: String?, endISO: String?, isAllDay: Bool) -> String {
        guard let startISO, let start = try? Date(startISO, strategy: .iso8601) else { return "" }
        if isAllDay { return start.formatted(date: .abbreviated, time: .omitted) + " · All day" }
        guard let endISO, let end = try? Date(endISO, strategy: .iso8601) else {
            return start.formatted(date: .abbreviated, time: .shortened)
        }
        return "\(start.formatted(date: .abbreviated, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))"
    }

    private func emptyFallback(_ value: String?, _ placeholder: String) -> String {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? placeholder : trimmed
    }

    private func rsvpDisplayName(_ raw: String) -> String {
        switch raw {
        case "accepted": return "Going"
        case "declined": return "Declined"
        case "tentative": return "Maybe"
        default: return raw.capitalized
        }
    }

    @ViewBuilder private var searchResults: some View {
        let results = action.results ?? []
        if action.section == AppSection.mail.rawValue && action.searchedRemote == true {
            Label("Searched online", systemImage: "icloud")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("assistant.workspace.searchedRemote")
        }
        if results.isEmpty {
            Text(action.section == AppSection.mail.rawValue
                 ? (action.searchedRemote == true
                    ? "No matching emails found on this device or online."
                    : "No matches in the email stored on this device.")
                 : "No matching records found.").foregroundStyle(.secondary)
        }
        let sections = Dictionary(grouping: results, by: \.section)
        ForEach(AppSection.allCases.filter { sections[$0.rawValue] != nil }, id: \.self) { section in
            VStack(alignment: .leading, spacing: 10) {
                Text(section.title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                ForEach(sections[section.rawValue] ?? []) { result in resultRow(result) }
            }
        }
        if action.hasMoreResults == true {
            Text(action.section == AppSection.plan.rawValue
                 ? "More matches are available in Plan."
                 : "More matches are available.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("assistant.workspace.moreResults")
            if action.section == AppSection.plan.rawValue {
                Button("Open Plan") { open(AppSection.plan.rawValue) }
                    .accessibilityIdentifier("assistant.workspace.openPlanSearch")
            }
        }
        if action.section == AppSection.mail.rawValue {
            Button("Search in Email") { open(AppSection.mail.rawValue) }
                .accessibilityIdentifier("assistant.workspace.openMailSearch")
        }
    }

    @ViewBuilder private func resultRow(_ result: AssistantAction.Result) -> some View {
        let previews = result.id.hasPrefix("meal:") || result.id.hasPrefix("note:")
        let open = expandedResult == result.id
        Button {
            if previews { withAnimation(.snappy(duration: 0.2)) { expandedResult = open ? nil : result.id } }
            else { self.open(result.section, itemID: result.id) }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.title).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                    Text(result.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(open ? nil : 1)
                }
                Spacer()
                Image(systemName: previews ? (open ? "chevron.up" : "chevron.down") : "chevron.forward")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(previews ? (open ? "Hides details" : "Shows details") : "Opens it")
        .accessibilityIdentifier("assistant.workspace.result.\(result.id)")
        if open {
            AssistantSearchDetail(result: result)
            Button("Show in \(AppSection(rawValue: result.section)?.title ?? "Banana")") {
                self.open(result.section, itemID: result.id)
            }
            .accessibilityIdentifier("assistant.workspace.openResult.\(result.id)")
        }
        Divider()
    }

    private func open(_ raw: String, itemID: String? = nil) {
        guard canShowSearchResults, let section = AppSection(rawValue: raw) else { return }
        AssistantWorkspace.open(section, itemID: itemID, mailQuery: action.query)
    }
}

#if BANANA_MODULE_FOOD
struct SavedMealSummary: View {
    let meal: MealEntry
    let show: () -> Void
    var edit: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(meal.date.formatted(.dateTime.weekday(.wide).month().day().hour().minute()))
                .font(.subheadline).foregroundStyle(.secondary)
            ForEach(meal.items) { item in
                Text("\(item.name) · \(item.serving)")
            }
            Text(MealTotalsLine.text(meal)).font(.callout.weight(.medium))
            HStack(spacing: 20) {
                if let edit {
                    Button("Edit", action: edit).accessibilityIdentifier("assistant.workspace.editMeal")
                }
                Button("Show in Food", action: show)
                    .accessibilityIdentifier("assistant.workspace.showMeal")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistant.workspace.savedMeal")
    }
}

enum MealTotalsLine {
    static func text(_ meal: MealEntry) -> String {
        let t = meal.totals
        let approx = meal.isConfident ? "" : "~"
        return "\(approx)\(Int(t.calories.rounded())) kcal · \(Int(t.proteinGrams.rounded())) g protein · "
            + "\(Int(t.carbohydrateGrams.rounded())) g carbs · \(Int(t.fatGrams.rounded())) g fat"
    }
}
#endif

private struct AssistantSearchDetail: View {
    let result: AssistantAction.Result
    #if BANANA_MODULE_FOOD
    @ObservedObject private var wellness = WellnessStore.shared
    #endif
    #if BANANA_MODULE_NOTES
    @ObservedObject private var notes = VoiceNoteStore.shared
    #endif
    private var recordID: UUID? { result.id.split(separator: ":", maxSplits: 1).last.flatMap { UUID(uuidString: String($0)) } }

    private var isMeal: Bool {
        #if BANANA_MODULE_FOOD
        result.id.hasPrefix("meal:")
        #else
        false
        #endif
    }
    private var isNote: Bool {
        #if BANANA_MODULE_NOTES
        result.id.hasPrefix("note:")
        #else
        false
        #endif
    }

    @ViewBuilder private var mealDetail: some View {
        #if BANANA_MODULE_FOOD
        if let meal = wellness.meals.first(where: { $0.id == recordID }) {
            ForEach(meal.items) { item in
                Text("\(item.name) · \(item.serving)")
            }
            Text(MealTotalsLine.text(meal)).font(.callout.weight(.medium))
        } else {
            Text("This meal is no longer available.")
        }
        #endif
    }

    @ViewBuilder private var noteDetail: some View {
        #if BANANA_MODULE_NOTES
        if let note = notes.notes.first(where: { $0.id == recordID && $0.archivedAt == nil }) {
            let text = note.transcript ?? ""
            Text(text.isEmpty ? "No transcript yet." : String(text.prefix(10_000)))
            if text.count > 10_000 { Text("Open Notes to read the rest.").font(.caption) }
        } else {
            Text("This note is no longer available.")
        }
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isMeal {
                mealDetail
            } else if isNote {
                noteDetail
            } else {
                Text(result.detail)
            }
        }
        .padding(.leading, 2)
        .textSelection(.enabled)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistant.workspace.searchDetail")
    }
}

#endif

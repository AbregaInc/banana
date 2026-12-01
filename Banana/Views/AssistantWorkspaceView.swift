import SwiftUI

/// Where a workspace object's actions go. Inline in a scrolling page (the default); in the
/// sheet's own toolbar when the sheet is the draft (the + sheet: Discard and Save always in
/// reach, the same for every kind); on an answer page, where Back is the only way out.
enum WorkspaceChrome { case inline, sheetToolbar, answer }

private struct WorkspaceChromeKey: EnvironmentKey { static let defaultValue = WorkspaceChrome.inline }
extension EnvironmentValues {
    var workspaceChrome: WorkspaceChrome {
        get { self[WorkspaceChromeKey.self] }
        set { self[WorkspaceChromeKey.self] = newValue }
    }
}

#if BANANA_AI
/// The one header every workspace object uses: what it is, where it stands, and Dismiss at the
/// top right. Meals, events, search results and copied meals all read the same way, so the
/// person learns one place to look and one way to close.
struct WorkspaceObjectHeader: View {
    enum Status {
        case draft, saving, saved, saveFailed, submitted, blocked(String), results
        var label: String? {
            switch self {
            case .draft: "Draft"
            case .saving: "Saving"
            case .saved: "Saved"
            case .saveFailed: "Save failed"
            case .submitted: "Submitted"
            case .blocked(let reason): reason
            case .results: nil
            }
        }
        var symbol: String {
            switch self {
            case .draft: "pencil"
            case .saving, .submitted: "clock"
            case .saved: "checkmark.circle.fill"
            case .saveFailed: "exclamationmark.circle"
            case .blocked: "exclamationmark.circle"
            case .results: "magnifyingglass"
            }
        }
        var isDraft: Bool {
            switch self { case .draft, .blocked: true; default: false }
        }
        var tint: Color {
            switch self {
            case .saved: .green
            case .blocked, .saveFailed: .orange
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

    /// In the + sheet the bar already says "New meal" and the Name field holds the name; on an
    /// answer page the question heads the page.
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
        case .sheetToolbar: !status.isDraft   // the sheet's toolbar has Discard
        case .answer: status.isDraft          // Back leaves results; a draft still discards
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                if showsTitle { Text(title).font(.title3.weight(.semibold)).lineLimit(2) }
                Spacer()
                // What leaving does, said on the button: a draft is discarded, a saved record or
                // results only close (the record stays where it was saved).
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
                // What asked for this object: the agent's work stays traceable to the words.
                Text("“\(request)”").font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

/// Pi selects descriptors; the shared native editors review and save in place.
struct AssistantWorkspaceView: View {
    let action: AssistantAction
    var request: String? = nil
    @ObservedObject private var assistant = AssistantStore.shared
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
    @State private var noteText = ""
    @State private var eventSubmitted = false
    @State private var taskSaved = false
    @State private var expandedResult: String?
    #if BANANA_MODULE_FOOD
    @State private var editingSaved: MealEntry?
    #endif
    @State private var actionPhase: ActionPhase = .draft
    @State private var actionError: String?
    @State private var scopeChoice = "occurrence"
    @State private var rsvpChoice = "accepted"
    @State private var mailToText = ""
    @State private var mailCcText = ""
    @State private var mailSubjectText = ""
    @State private var mailBodyText = ""
    #if !BANANA_PUBLIC
    @State private var mailTriageReceipt: MailReceipt?
    #endif
    @Environment(\.workspaceChrome) private var chrome

    private enum ActionPhase: Equatable {
        case draft, saving, saved, failed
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
            else { eventSubmitted ? .submitted : .draft }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkspaceObjectHeader(title: title, status: status, request: request) {
                Task { await assistant.dismissWorkspace(actionID: action.id) }
            }
            switch action.kind {
            #if !BANANA_MODULE_FOOD
            case .meal: EmptyView()
            #endif
            #if !BANANA_MODULE_NOTES
            case .note: EmptyView()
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
                    NewCalendarEventSheet(assistantDraft: action, words: action.sourceRequest, embedded: true) { eventSubmitted = true }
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
            #if BANANA_MODULE_NOTES
            case .note:
                if let savedNote {
                    Text(savedNote.transcript ?? "").textSelection(.enabled)
                    Button("Show in Notes") { open("notes", itemID: "note:\(savedNote.id)") }
                } else {
                    TextEditor(text: $noteText).frame(minHeight: 140)
                        .accessibilityLabel("Note text")
                        .onAppear { noteText = action.notes ?? "" }
                    Button("Save note") {
                        do {
                            guard let id = UUID(uuidString: action.id) else { return }
                            try noteStore.addAssistantNote(id: id, text: noteText)
                        } catch { assistant.error = error.localizedDescription }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(assistant.busy || noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("assistant.note.save")
                }
            #endif
            case .task:
                if taskSaved {
                    Button("Show in Plan") { open("plan") }
                } else {
                    NewTaskSheet(assistantDraft: action, embedded: true) { taskSaved = true }
                        .environmentObject(OccurrenceStore.shared)
                        .environmentObject(SmartScheduleStore.shared)
                        .disabled(assistant.busy)
                }
            case .search:
                if canShowSearchResults { searchResults }
                else { Text("Email access changed. Run the search again.").foregroundStyle(.secondary) }
            case .navigation:
                Button("Open \(action.title)") { open(action.section ?? "plan") }
                    .accessibilityIdentifier("assistant.workspace.openPage")
            }
        }
        .onAppear { seedActionState() }
        .toolbar {
            if chrome == .sheetToolbar && status.isDraft {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Discard", role: .destructive) { Task { await assistant.dismissWorkspace(actionID: action.id) } }
                        .accessibilityIdentifier("assistant.workspace.dismiss")
                }
            }
        }
        #if BANANA_MODULE_FOOD
        // The app's own meal editor, as Nutrition opens it: a correction is one tap from the result.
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
        #else
        case .meal: action.title.isEmpty ? "Meal" : action.title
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
        case .task: action.title
        #if BANANA_MODULE_NOTES
        case .note: savedNote == nil ? "New note" : "Note saved"
        #else
        case .note: "New note"
        #endif
        case .search: action.title
        case .navigation: action.title
        }
    }

    private var status: WorkspaceObjectHeader.Status {
        switch action.kind {
        #if BANANA_MODULE_FOOD
        case .meal: return savedMeal == nil ? .draft : .saved
        #else
        case .meal: return .draft
        #endif
        #if BANANA_MODULE_NOTES
        case .note: return savedNote == nil ? .draft : .saved
        #else
        case .note: return .draft
        #endif
        case .task: return taskSaved ? .saved : .draft
        case .event: return eventStatus
        case .eventUpdate, .eventCancel, .eventRsvp:
            return headerStatus(from: actionPhase, blockedMessage: nil)
        case .mailDraft, .mailTriage:
            if actionPhase == .saved { return .saved }
            return headerStatus(from: actionPhase, blockedMessage: canAccessMailDraft ? nil : "Email access changed")
        case .search, .navigation: return .results
        }
    }

    private func headerStatus(from phase: ActionPhase, blockedMessage: String?) -> WorkspaceObjectHeader.Status {
        if let blockedMessage { return .blocked(blockedMessage) }
        switch phase {
        case .draft: return .draft
        case .saving: return .saving
        case .saved: return .saved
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
            if action.isRecurring == true && action.recurrenceRule == nil && actionPhase != .saved {
                scopePicker(allowFollowing: (action.guestCount ?? 0) == 0 && (action.addedGuests?.isEmpty ?? true) && (action.removedGuests?.isEmpty ?? true))
            }
            if let actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if actionPhase == .saved {
                Button("Show in Plan") { openEventInPlan() }
                    .accessibilityIdentifier("assistant.workspace.eventUpdate.showPlan")
            } else {
                HStack(spacing: 12) {
                    Button(actionPhase == .failed ? "Retry" : "Save Changes") {
                        Task { await commitEventUpdate() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(assistant.busy || actionPhase == .saving)
                    .accessibilityIdentifier("assistant.workspace.eventUpdate.confirm")
                    Button("Open in Editor") { openEventInPlan() }
                        .buttonStyle(.bordered)
                        .disabled(assistant.busy || actionPhase == .saving)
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
            if action.isRecurring == true && actionPhase != .saved {
                scopePicker(allowFollowing: true)
            }
            if let actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if actionPhase == .saved {
                Button("Show in Plan") { open(AppSection.plan.rawValue) }
                    .accessibilityIdentifier("assistant.workspace.eventCancel.showPlan")
            } else {
                Button(actionPhase == .failed ? "Retry" : "Cancel Event", role: .destructive) {
                    Task { await commitEventCancel() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || actionPhase == .saving)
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
            if actionPhase != .saved {
                Picker("RSVP", selection: $rsvpChoice) {
                    Text("Going").tag("accepted")
                    Text("Maybe").tag("tentative")
                    Text("Decline").tag("declined")
                }
                .pickerStyle(.segmented)
                .disabled(assistant.busy || actionPhase == .saving)
                .accessibilityIdentifier("assistant.workspace.eventRsvp.picker")
            }
            if let actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if actionPhase == .saved {
                let confirmed = GoogleCalendarRSVP(rawValue: rsvpChoice)?.confirmation(title: action.title) ?? "RSVP sent"
                Text(confirmed).font(.subheadline)
                Button("Show in Plan") { openEventInPlan() }
                    .accessibilityIdentifier("assistant.workspace.eventRsvp.showPlan")
            } else {
                Button(actionPhase == .failed ? "Retry" : "Send RSVP") {
                    Task { await commitEventRSVP() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || actionPhase == .saving)
                .accessibilityIdentifier("assistant.workspace.eventRsvp.confirm")
            }
        }
    }

    @ViewBuilder private var mailDraftContent: some View {
        #if !BANANA_PUBLIC
        if actionPhase == .saved {
            Button("Open Email") { open(AppSection.mail.rawValue) }
                .accessibilityIdentifier("assistant.workspace.mailDraft.openMail")
        } else {
            VStack(alignment: .leading, spacing: 10) {
                TextField("To", text: $mailToText)
                    #if os(iOS)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("assistant.workspace.mailDraft.to")
                if !(action.mailCc ?? []).isEmpty || !mailCcText.isEmpty {
                    TextField("Cc", text: $mailCcText)
                        #if os(iOS)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("assistant.workspace.mailDraft.cc")
                }
                TextField("Subject", text: $mailSubjectText)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("assistant.workspace.mailDraft.subject")
                TextEditor(text: $mailBodyText)
                    .frame(minHeight: 140)
                    .accessibilityLabel("Message body")
                    .accessibilityIdentifier("assistant.workspace.mailDraft.body")
                if let actionError {
                    Text(actionError).font(.footnote).foregroundStyle(.orange)
                }
                HStack(spacing: 12) {
                    Button("Open in Mail") { Task { await commitMailDraft(openInComposer: true) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(assistant.busy || actionPhase == .saving || !canAccessMailDraft)
                        .accessibilityIdentifier("assistant.workspace.mailDraft.openComposer")
                    Button("Save Draft") { Task { await commitMailDraft(openInComposer: false) } }
                        .buttonStyle(.bordered)
                        .disabled(assistant.busy || actionPhase == .saving || !canAccessMailDraft)
                        .accessibilityIdentifier("assistant.workspace.mailDraft.save")
                }
            }
        }
        #else
        Text("Email isn’t available in this build.").foregroundStyle(.secondary)
        #endif
    }

    @ViewBuilder private var mailTriageContent: some View {
        #if !BANANA_PUBLIC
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
            if let actionError {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
            if actionPhase == .saved {
                HStack(spacing: 12) {
                    if let receipt = mailTriageReceipt {
                        Button("Undo") {
                            Task {
                                await AssistantWorkspace.undoMailTriage(receipt)
                                mailTriageReceipt = nil
                                actionPhase = .draft
                            }
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("assistant.workspace.mailTriage.undo")
                    }
                    Button("Open Email") { open(AppSection.mail.rawValue) }
                        .accessibilityIdentifier("assistant.workspace.mailTriage.openMail")
                }
            } else {
                let isDestructive = action.mailTriageAction == "trash" || action.mailTriageAction == "unsubscribe"
                Button(actionPhase == .failed ? "Retry" : "Confirm", role: isDestructive ? .destructive : nil) {
                    Task { await commitMailTriage() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(assistant.busy || actionPhase == .saving || !canAccessMailDraft)
                .accessibilityIdentifier("assistant.workspace.mailTriage.confirm")
            }
        }
        #else
        Text("Email isn’t available in this build.").foregroundStyle(.secondary)
        #endif
    }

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
        Picker("Apply to", selection: $scopeChoice) {
            Text("This event").tag("occurrence")
            if allowFollowing {
                Text("This & following").tag("this_and_following")
            }
            Text("All events").tag("series")
        }
        .pickerStyle(.segmented)
        .disabled(assistant.busy || actionPhase == .saving)
        .accessibilityIdentifier("assistant.workspace.eventScope")
    }

    private func seedActionState() {
        if let scope = action.editScope, ["occurrence", "this_and_following", "series"].contains(scope) {
            scopeChoice = scope
        }
        if let rsvp = action.rsvpResponse, ["accepted", "tentative", "declined"].contains(rsvp) {
            rsvpChoice = rsvp
        }
        if action.kind == .mailDraft {
            mailToText = (action.mailTo ?? []).joined(separator: ", ")
            mailCcText = (action.mailCc ?? []).joined(separator: ", ")
            mailSubjectText = action.mailSubject ?? action.title
            mailBodyText = action.mailBody ?? ""
        }
    }

    private var selectedCalendarScope: GoogleCalendarEventScope {
        switch scopeChoice {
        case "series": return .series
        case "this_and_following": return .thisAndFollowing
        default: return .occurrence
        }
    }

    private func commitEventUpdate() async {
        actionPhase = .saving
        actionError = nil
        do {
            try await AssistantWorkspace.executeEventUpdate(action, scope: selectedCalendarScope)
            actionPhase = .saved
        } catch {
            actionError = error.localizedDescription
            actionPhase = .failed
        }
    }

    private func commitEventCancel() async {
        actionPhase = .saving
        actionError = nil
        do {
            try await AssistantWorkspace.executeEventCancel(action, scope: selectedCalendarScope)
            actionPhase = .saved
        } catch {
            actionError = error.localizedDescription
            actionPhase = .failed
        }
    }

    private func commitEventRSVP() async {
        actionPhase = .saving
        actionError = nil
        do {
            let response = GoogleCalendarRSVP(rawValue: rsvpChoice) ?? .accepted
            try await AssistantWorkspace.executeEventRSVP(action, response: response)
            actionPhase = .saved
        } catch {
            actionError = error.localizedDescription
            actionPhase = .failed
        }
    }

    #if !BANANA_PUBLIC
    private func parseEmailField(_ raw: String) -> [String] {
        raw.split { $0 == "," || $0 == ";" }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    private func commitMailDraft(openInComposer: Bool) async {
        actionPhase = .saving
        actionError = nil
        do {
            let to = parseEmailField(mailToText)
            let cc = parseEmailField(mailCcText)
            _ = try await AssistantWorkspace.saveMailDraft(
                action,
                to: to,
                cc: cc,
                subject: mailSubjectText,
                body: mailBodyText,
                openInComposer: openInComposer
            )
            actionPhase = .saved
        } catch {
            actionError = error.localizedDescription
            actionPhase = .failed
        }
    }

    private func commitMailTriage() async {
        actionPhase = .saving
        actionError = nil
        do {
            mailTriageReceipt = try await AssistantWorkspace.executeMailTriage(action)
            actionPhase = .saved
        } catch {
            actionError = error.localizedDescription
            actionPhase = .failed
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
/// What a saved meal is, at a glance, after Pi's draft became a real entry. Undo stays in the
/// toast above the input; this is the record you can check and open.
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
                Button("Show in Nutrition", action: show)
                    .accessibilityIdentifier("assistant.workspace.showMeal")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistant.workspace.savedMeal")
    }
}

/// One line for a meal's totals, rounded the way a person reads them: "800 kcal · 61 g protein".
/// An estimate says so with "~" instead of a separate caption.
enum MealTotalsLine {
    static func text(_ meal: MealEntry) -> String {
        let t = meal.totals
        let approx = meal.isConfident ? "" : "~"
        return "\(approx)\(Int(t.calories.rounded())) kcal · \(Int(t.proteinGrams.rounded())) g protein · "
            + "\(Int(t.carbohydrateGrams.rounded())) g carbs · \(Int(t.fatGrams.rounded())) g fat"
    }
}
#endif

/// Read saved records directly; expanding a result never starts inference or changes stores.
private struct AssistantSearchDetail: View {
    let result: AssistantAction.Result
    #if BANANA_MODULE_FOOD
    @ObservedObject private var wellness = WellnessStore.shared
    #endif
    #if BANANA_MODULE_NOTES
    @ObservedObject private var notes = VoiceNoteStore.shared
    #endif
    private var recordID: UUID? { result.id.split(separator: ":", maxSplits: 1).last.flatMap { UUID(uuidString: String($0)) } }

    /// A meal or a note result is read from its store; a build without that module has no such result.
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

#if BANANA_AI
import SwiftUI

struct AssistantView: View {
    @ObservedObject private var assistant = AssistantStore.shared
    @State private var draft = ""
    @FocusState private var composerFocused: Bool
    @State private var showingConversations = false
    @State private var confirmingClear = false
    @State private var showingHistory = false
    @State private var incomingDraft: String?
    @State private var pendingQuestion: String?
    @State private var eventContext: MeetingInfo?
    @State private var selectedSlot: CalendarSlotDraft?
    #if PI_DEVELOPMENT
    @ObservedObject private var wellness = WellnessStore.shared
    #endif
    var showsDoneButton = false
    var panelClose: (() -> Void)? = nil
    var initialEventContext: MeetingInfo? = nil
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    private struct CalendarSlotDraft: Identifiable {
        let start: Date
        let duration: Int
        var id: Date { start }
    }

    private var legacyDraftKey: String {
        if AppSupport.isPiVerification { return "assistant.verification.draft" }
        #if DEBUG
        if (ProcessInfo.processInfo.arguments.contains("--assistant-test") || ProcessInfo.processInfo.arguments.contains("--assistant-test-navigation")) { return "assistant.test.draft" }
        #endif
        return assistant.historyKey("assistant.draft", owner: assistant.historyOwner)
    }

    private var draftKey: String {
        assistant.selected.map { legacyDraftKey + "." + $0 } ?? legacyDraftKey
    }

    private var composerText: Binding<String> {
        Binding(get: { incomingDraft ?? pendingQuestion ?? draft }, set: { value in
            if incomingDraft != nil || pendingQuestion != nil {
                pendingQuestion = nil
                incomingDraft = value
            } else {
                draft = value
                UserDefaults.standard.set(value, forKey: draftKey)
            }
        })
    }

    var body: some View {
        Group {
            if panelClose != nil {
                assistantContent
            } else {
                NavigationStack {
                    assistantContent
                        .navigationTitle(AppSupport.isPiVerification ? "Assistant verification" : "Banana")
                        #if os(iOS)
                        .navigationBarTitleDisplayMode(.inline)
                        #endif
                        .toolbar {
                            ToolbarItem(placement: .automatic) { conversationControls }
                            if showsDoneButton {
                                SheetClose { dismiss() }
                            }
                        }
                }
            }
        }
        .problemReportPage(.assistant)
        .onAppear { ProblemReportCenter.shared.provide(.assistant) { ProblemReportPageContext.assistant() } }
        .sheet(isPresented: $showingConversations) {
            NavigationStack {
                List {
                    ForEach(assistant.conversations) { conversation in
                        Button {
                            Task {
                                if conversation.id != assistant.selected { await assistant.select(conversation.id) }
                                showingConversations = false
                            }
                        } label: {
                            HStack {
                                Text(conversation.title).lineLimit(2)
                                Spacer()
                                if conversation.id == assistant.selected { Image(systemName: "checkmark") }
                            }
                        }
                        .accessibilityIdentifier("assistant.conversation.\(conversation.id)")
                        .swipeActions(edge: .trailing) {
                            Button("Delete", role: .destructive) {
                                Task { await assistant.deleteConversation(conversation.id) }
                            }
                        }
                    }
                    if assistant.hasMoreConversations {
                        Button("Load more conversations") { Task { await assistant.loadMoreConversations() } }
                    }
                }
                .navigationTitle("Conversations")
                .toolbar {
                    SheetClose { showingConversations = false }
                    ToolbarItem {
                        Button("Delete all conversations…", systemImage: "trash", role: .destructive) { confirmingClear = true }
                            .disabled(assistant.conversations.isEmpty || assistant.busy || assistant.sending)
                    }
                }
                .confirmationDialog("Delete all assistant conversations?", isPresented: $confirmingClear, titleVisibility: .visible) {
                    Button("Delete conversations", role: .destructive) {
                        UserDefaults.standard.removeObject(forKey: draftKey)
                        Task { await assistant.clearHistory(); restoreDraft() }
                    }
                } message: { Text("Notes already created by the assistant will stay in Notes.") }
            }
            #if os(macOS)
            .frame(minWidth: 340, minHeight: 360)
            #endif
        }
        .sheet(item: $selectedSlot) { slot in
            NewCalendarEventSheet(availableStart: slot.start, availableMinutes: slot.duration)
        }
        .alert("Assistant", isPresented: Binding(get: { assistant.error != nil }, set: { if !$0 { assistant.error = nil } })) {
            #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            if assistant.failedPeerPrompt != nil {
                Button("Answer on this \(DeviceRole.current.name)") {
                    Task { await assistant.retryFailedPromptOnDevice() }
                }
            }
            #endif
            Button("OK", role: .cancel) { assistant.error = nil }
        } message: { Text(assistant.error ?? "") }
        .task {
            restoreDraft()
            eventContext = initialEventContext
            assistant.activate()
            consumeShellPrompt()
            if (showsDoneButton && assistant.messages.isEmpty) || panelClose != nil || eventContext != nil {
                composerFocused = true
            }
            #if DEBUG
            await AssistantVerification.runIfRequested(assistant)
            await AssistantLifecycleVerification.runIfRequested(assistant)
            #endif
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: .shellOpenAssistant)) { _ in
            if panelClose != nil { consumeShellPrompt() }
        }
        #endif
        .onChange(of: assistant.historyOwner) { _, _ in resetComposer() }
        .onChange(of: assistant.selected) { old, _ in
            if old == nil {
                restoreDraft()
                submitPendingQuestion()
            } else {
                resetComposer()
            }
        }
        .onChange(of: assistant.available) { _, _ in submitPendingQuestion() }
        .onChange(of: assistant.busy) { _, _ in submitPendingQuestion() }
        .onChange(of: assistant.sending) { _, _ in submitPendingQuestion() }
    }

    private func restoreDraft() {
        let defaults = UserDefaults.standard
        if assistant.selected != nil, let legacy = defaults.string(forKey: legacyDraftKey) {
            if defaults.string(forKey: draftKey) == nil { defaults.set(legacy, forKey: draftKey) }
            defaults.removeObject(forKey: legacyDraftKey)
        }
        draft = defaults.string(forKey: draftKey) ?? ""
    }

    private func resetComposer() {
        incomingDraft = nil
        pendingQuestion = nil
        eventContext = nil
        showingHistory = false
        restoreDraft()
    }

    private var conversationControls: some View {
        Menu {
            if !assistant.messages.isEmpty || hasObject || !composerText.wrappedValue.isEmpty {
                Button("New conversation", systemImage: "square.and.pencil") {
                    Task {
                        await assistant.newConversation()
                        composerFocused = true
                    }
                }
                .disabled(assistant.busy || assistant.sending)
                .accessibilityIdentifier("assistant.new")
            }
            Button("Conversations", systemImage: "clock.arrow.circlepath") { showingConversations = true }
                .disabled(assistant.busy || assistant.sending)
                .accessibilityIdentifier("assistant.conversations")
            Divider()
            Button("Summarize context", systemImage: "text.append") { Task { await assistant.compact() } }
                .disabled(assistant.busy || !assistant.available || assistant.messages.isEmpty)
            #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            if !assistant.isDiagnostic && assistant.isDesktopPaired {
                Menu("Answer on", systemImage: assistant.usesDesktopPeer ? "desktopcomputer" : "iphone") {
                    Text(assistant.modelLocation)
                    if assistant.usesDesktopPeer {
                        Button("Use this \(DeviceRole.current.name)") {
                            Task { await assistant.setUseDesktopPeer(false) }
                        }
                        if let route = assistant.desktopRouteLabel { Text("Connected via \(route)") }
                    } else if assistant.hasConnectedDesktopModel {
                        Button(assistant.desktopModelName.map { "Use Mac (\($0))" } ?? "Use Mac") {
                            Task { await assistant.setUseDesktopPeer(true) }
                        }
                    } else {
                        Button("Reconnect Mac") {
                            Task { await assistant.reconnectDesktopLink(presentError: true) }
                        }
                        if let issue = assistant.desktopUnavailableReason {
                            Button("Why Mac is unavailable…") { assistant.error = issue }
                        }
                    }
                }
                .disabled(assistant.busy || assistant.sending)
                .accessibilityIdentifier("assistant.model.location")
            }
            #endif
            ReportProblemMenuItem()
        } label: { Image(systemName: "ellipsis") }
        .accessibilityLabel("Conversation options")
        .accessibilityIdentifier("assistant.options")
    }

    private var assistantContent: some View {
        VStack(spacing: 0) {
            if let panelClose {
                HStack(spacing: 12) {
                    Text("Banana").font(.headline)
                    Spacer()
                    conversationControls
                    Button(action: panelClose) { Image(systemName: "xmark") }
                        .accessibilityLabel("Close chat")
                        .accessibilityIdentifier("assistant.panel.close")
                }
                .buttonStyle(.borderless)
                .padding(16)
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    workspaceStack
                }
                .id(assistant.selected)
                .accessibilityIdentifier("assistant.messages")
                .scrollDismissesKeyboard(.interactively)
                .background(DS.Palette.page)
                .onChange(of: assistant.messages.count) { _, _ in
                    if !assistant.hasSurface && (assistant.workspace?.allActions.isEmpty ?? true) {
                        proxy.scrollTo("assistant.bottom", anchor: .bottom)
                    }
                }
                .onChange(of: assistant.messages.last?.id) { _, id in
                    if let id, assistant.messages.last?.agenda != nil { proxy.scrollTo(id, anchor: .top) }
                }
                .onChange(of: assistant.workspace?.allActions.map(\.id) ?? []) { _, ids in
                    if !ids.isEmpty { proxy.scrollTo("assistant.workspace.top", anchor: .top) }
                }
                #if BANANA_MODULE_FOOD
                .onChange(of: assistant.surface?.draftID) { _, id in
                    if id != nil { proxy.scrollTo("assistant.copy.top", anchor: .top) }
                }
                .onChange(of: assistant.surface != nil) { _, visible in
                    if visible { proxy.scrollTo("assistant.surface.top", anchor: .top) }
                }
                #endif
            }
            #if os(iOS)
            .toastHost()
            #endif
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            #if os(macOS) && BANANA_AI
            LocalModelDownloadBanner()
            #endif
            if assistant.loadingLocalModel {
                ProgressView("Loading local model on this Mac…")
                    .progressViewStyle(.linear)
                    .font(.footnote)
                    .accessibilityValue("In progress")
                    .accessibilityIdentifier("assistant.model.loading")
            } else if !assistant.available && !assistant.busy {
                HStack(spacing: 8) {
                    Label(assistant.availabilityReason, systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Try again") { assistant.activate() }.font(.footnote)
                }
            }
            #if DEBUG
            if assistant.isDiagnostic && !AppSupport.isDesignCapture {
                Text("\(assistant.fixtureNoteCount) saved note\(assistant.fixtureNoteCount == 1 ? "" : "s")")
                    .font(.caption).accessibilityIdentifier("assistant.test.notes")
            }
            #endif
            if let eventContext {
                HStack {
                    Label("About " + eventContext.title, systemImage: "calendar")
                        .font(.subheadline).lineLimit(2)
                        .accessibilityLabel("About " + eventContext.title)
                        .accessibilityIdentifier("assistant.eventContext")
                    Spacer(minLength: 0)
                    Button("Remove event context", systemImage: "xmark") { self.eventContext = nil }
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Message Banana", text: composerText, axis: .vertical)
                    .focused($composerFocused)
                    .lineLimit(1...6)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .onChange(of: composerText.wrappedValue) { _, value in
                        guard value.hasSuffix("\n") else { return }
                        composerText.wrappedValue = String(value.dropLast()).trimmingCharacters(in: .whitespaces)
                        send()
                    }
                    .accessibilityIdentifier("assistant.input")
                if assistant.busy {
                    Button { Task { await assistant.stop() } } label: {
                        AgentActionGlyph(action: .stop)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop")
                    .accessibilityIdentifier("assistant.stop")
                } else {
                    Button(action: send) {
                        AgentActionGlyph(action: .send(composerFocused ? .trailing : .bottomTrailing))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Send message")
                    .accessibilityIdentifier("assistant.send")
                    .disabled(!assistant.available || assistant.sending || composerText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    static func settled(_ activity: String) -> String {
        activity.components(separatedBy: " · ").map { step in
            [
                "Reading nutrition records": "Read nutrition records",
                "Reading nutrient records": "Read nutrient records",
                "Looking up notes": "Looked up notes", "Reading a note": "Read a note", "Saving a note": "Saved a note",
                "Preparing a note": "Prepared a note draft", "Reading the day plan": "Read the day plan",
                "Reading calendar events": "Read calendar events", "Updating nutrition view": "Updated the nutrition view",
                "Preparing meal draft": "Prepared a meal draft", "Preparing event draft": "Prepared an event draft",
                "Preparing reminder draft": "Prepared a reminder draft",
                "Reading workouts": "Read workouts",
                "Reading sleep and health trends": "Read sleep and health trends",
                "Reading reminders": "Read reminders",
                "Reading routines": "Read routines",
                "Checking weather forecast": "Checked weather forecast",
                "Reading podcasts": "Read podcasts",
                "Searching Banana": "Searched Banana", "Searching Email": "Searched Email",
                "Reading a thread": "Read a thread", "Checking the inbox": "Checked the inbox",
                "Reading email attachments": "Read email attachments",
                "Checking calendar availability": "Checked calendar availability",
                "Finding tools": "Found tools",
                "Opening Banana page": "Opened a Banana page",
            ][step] ?? step
        }.joined(separator: " · ")
    }

    static func activitySymbol(for activity: String) -> String {
        let lower = activity.lowercased()
        if lower.contains("calendar") || lower.contains("day plan") || lower.contains("event") { return "calendar" }
        if lower.contains("inbox") || lower.contains("email") || lower.contains("thread") || lower.contains("attachment") { return "envelope" }
        if lower.contains("reminder") { return "checklist" }
        if lower.contains("weather") { return "cloud.sun" }
        if lower.contains("note") { return "doc.text" }
        if lower.contains("availability") || lower.contains("free time") { return "clock" }
        if lower.contains("workout") { return "figure.run" }
        if lower.contains("sleep") || lower.contains("health") { return "heart" }
        if lower.contains("routine") { return "repeat" }
        if lower.contains("podcast") { return "headphones" }
        if lower.contains("tool") { return "wrench.and.screwdriver" }
        if lower.contains("search") { return "magnifyingglass" }
        return "checkmark"
    }

    private var currentReply: AssistantMessage? {
        guard let user = assistant.messages.lastIndex(where: { $0.role == "user" }) else { return nil }
        return assistant.messages.suffix(from: assistant.messages.index(after: user)).last(where: { $0.role == "assistant" })
    }

    @ViewBuilder private var workspaceStack: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 20) { workspaceContent }
            .padding(20).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
        #else
        if hasObject && sizeClass == .regular && !assistant.messages.isEmpty {
            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 20) { objectContent(showsRequest: false) }
                    .frame(maxWidth: 640, alignment: .leading)
                VStack(alignment: .leading, spacing: 16) {
                    Text("Conversation").font(.headline)
                    conversationMessages
                }
                .frame(width: 340, alignment: .leading)
                .accessibilityIdentifier("assistant.conversation.column")
            }
            .padding(24).frame(maxWidth: 1080, alignment: .leading).frame(maxWidth: .infinity)
        } else if hasObject {
            VStack(alignment: .leading, spacing: 20) { workspaceContent }
                .padding(20).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
        } else {
            LazyVStack(alignment: .leading, spacing: 20) { workspaceContent }
                .padding(20).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
        }
        #endif
    }

    private var hasObject: Bool { assistant.hasSurface || !(assistant.workspace?.allActions.isEmpty ?? true) }

    @ViewBuilder private var workspaceContent: some View {
        if hasObject {
            if panelClose != nil { conversationMessages }
            else if let reply = currentReply {
                Text(.init(reply.text)).font(.callout).textSelection(.enabled)
            }
            objectContent()
            if panelClose == nil { conversationDisclosure }
        } else {
            conversationMessages
        }
        Color.clear.frame(height: 1).id("assistant.bottom")
    }

    @ViewBuilder private func objectContent(showsRequest: Bool = true) -> some View {
        let actions = assistant.workspace?.allActions ?? []
        if !actions.isEmpty {
            Color.clear.frame(height: 0).id("assistant.workspace.top")
            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                if index > 0 { Divider() }
                AssistantWorkspaceView(action: action, request: showsRequest && index == 0 ? action.sourceRequest : nil)
                    .id(action.id)
            }
        } else {
            nutritionContent
        }
    }

    @ViewBuilder private var nutritionContent: some View {
        #if BANANA_MODULE_FOOD
        if let surface = assistant.surface {
            Color.clear.frame(height: 0).id("assistant.surface.top")
            AssistantNutritionView(surface: surface)
        }
        #endif
    }

    @ViewBuilder private var conversationDisclosure: some View {
        let count = assistant.messages.filter { $0.role == "user" || $0.role == "assistant" }.count
        if count > 0 {
            DisclosureGroup(isExpanded: $showingHistory) { conversationMessages } label: {
                Text("Conversation · \(count) message\(count == 1 ? "" : "s")").font(.subheadline)
            }
            .accessibilityIdentifier("assistant.conversation.toggle")
        }
    }

    @ViewBuilder private var conversationMessages: some View {
        if assistant.hasEarlier {
            Button("Load earlier messages") { Task { await assistant.loadEarlier() } }
                .accessibilityIdentifier("assistant.earlier")
        }
        ForEach(assistant.messages) { message in messageView(message).id(message.id) }
        if assistant.busy {
            StreamingAssistantRow(
                conversationID: assistant.selected,
                hasInFlightActivity: assistant.messages.last?.role == "activity",
            )
        }
    }

    @ViewBuilder private func messageView(_ message: AssistantMessage) -> some View {
        if let agenda = message.agenda {
            VStack(alignment: .leading, spacing: 12) {
                Text(agenda.heading).font(.headline)
                Text(agenda.zoneLabel + (agenda.sampleData == true ? " · Sample data" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                if agenda.items.isEmpty { Text("Nothing scheduled for this day.").foregroundStyle(.secondary) }
                ForEach(Array(agenda.items.enumerated()), id: \.offset) { index, item in
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(agenda.time(item)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        Text(item.title).font(.body.weight(.medium))
                        if let origin = item.startTimeZone, let destination = item.endTimeZone,
                           !origin.isEmpty, !destination.isEmpty, origin != destination {
                            if let start = agenda.sourceTime(item.start, zoneID: origin) {
                                Text("Departure: " + start).font(.caption).foregroundStyle(.secondary)
                            }
                            if let end = agenda.sourceTime(item.end, zoneID: destination) {
                                Text("Arrival: " + end).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if let coverageNote = agenda.coverageNote, !coverageNote.isEmpty {
                    Text(coverageNote).font(.caption).foregroundStyle(.secondary)
                }
                if agenda.hasMore { Text("More items are available in Plan.").font(.caption).foregroundStyle(.secondary) }
                Button("Open Plan") { AssistantWorkspace.open(.plan) }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            .textSelection(.enabled)
            .accessibilityIdentifier("assistant.agenda")
        } else if let card = message.card {
            AssistantCardView(card: card, pickSlot: pickSlot)
            .equatable()
        } else if message.role == "activity" {
            let inFlight = assistant.busy && message.id == assistant.messages.last?.id
            if !inFlight, message.text.contains("Saving a note"), let note = savedNote(for: message) {
                SavedNoteRow(note: note)
            } else if inFlight {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(message.text)
                }
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("assistant.working")
            } else {
                Label(Self.settled(message.text), systemImage: Self.activitySymbol(for: message.text))
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 5) {
                Text(message.role == "user" ? "You" : message.role == "error" ? "Couldn’t finish" : "Assistant")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(message.role == "assistant" ? (try? AttributedString(markdown: message.text,
                    options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map(LinkPolicy.filtered) ?? AttributedString(message.text) : AttributedString(message.text))
                    .textSelection(.enabled)
                    .foregroundStyle(message.role == "error" ? Color.red : Color.primary)
                if message.role == "assistant" { AnswerRating(messageID: message.id) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(message.role == "user" ? 14 : 0)
            .background(message.role == "user" ? Color.secondary.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityIdentifier("assistant.message.\(message.role)")
        }
    }

    private func savedNote(for message: AssistantMessage) -> AssistantStore.SavedNote? {
        let steps = assistant.messages.filter { $0.role == "activity" && $0.text.contains("Saving a note") }
        guard let position = steps.lastIndex(where: { $0.id == message.id }) else { return nil }
        return assistant.savedNote(forNoteStepFromNewest: steps.count - 1 - position)
    }

    private func pickSlot(_ slot: AssistantCard.FreeSlot) {
        let calendar = Calendar.app
        guard slot.durationMinutes >= 15,
              let day = try? AssistantCalendarQuery.parseDay(slot.date, calendar: calendar),
              let start = try? AssistantFreeTime.time(slot.start, day: day, calendar: calendar) else { return }
        if eventContext != nil {
            incomingDraft = "Move this event to \(slot.date) at \(slot.start), keeping its duration."
            composerFocused = true
        } else {
            composerFocused = false
            selectedSlot = CalendarSlotDraft(start: start, duration: min(60, slot.durationMinutes))
        }
    }

    private func consumeShellPrompt() {
        guard let request = PageChrome.shared.agentPrefill else { return }
        PageChrome.shared.agentPrefill = nil
        eventContext = nil
        if request.submit {
            pendingQuestion = request.text
            submitPendingQuestion()
        } else {
            if assistant.selected != nil, draft.isEmpty {
                composerText.wrappedValue = request.text
            } else {
                incomingDraft = request.text
            }
            composerFocused = true
        }
    }

    private func submitPendingQuestion() {
        guard let text = pendingQuestion, assistant.selected != nil, assistant.available, !assistant.busy, !assistant.sending else { return }
        pendingQuestion = nil
        let owner = assistant.historyOwner, selection = assistant.selected
        Task {
            guard assistant.historyOwner == owner, assistant.selected == selection else { return }
            if !(await assistant.send(text)), assistant.historyOwner == owner, assistant.selected == selection {
                incomingDraft = text
                composerFocused = true
            }
        }
    }

    private func send() {
        let text = composerText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let owner = assistant.historyOwner, selection = assistant.selected
        let scope = eventContext.map {
            let title = String(reflecting: $0.title)
            let date = $0.start.formatted(.iso8601)
            let id = $0.eventID.map { ", eventKey " + AssistantCalendarQuery.eventKey(for: $0) } ?? ""
            return "\n\nSelected calendar event: \(title), starts \(date)\(id). References to this event mean that occurrence."
        } ?? ""
        let original = composerText.wrappedValue
        Task {
            guard assistant.historyOwner == owner, assistant.selected == selection else { return }
            if await assistant.send(text + scope), assistant.historyOwner == owner, assistant.selected == selection, composerText.wrappedValue == original {
                if incomingDraft != nil { incomingDraft = nil }
                else { composerText.wrappedValue = "" }
                composerFocused = false
            }
        }
    }

}

private struct StreamingAssistantRow: View {
    let conversationID: String?
    let hasInFlightActivity: Bool
    @ObservedObject private var stream = AssistantStreamingState.shared

    var body: some View {
        let preview = (stream.conversationID == nil || stream.conversationID == conversationID) ? stream.text : ""
        let status = (stream.conversationID == nil || stream.conversationID == conversationID) ? stream.status : nil
        if !preview.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("Assistant")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ProgressView().controlSize(.mini)
                }
                Text((try? AttributedString(markdown: preview,
                    options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map(LinkPolicy.filtered) ?? AttributedString(preview))
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("assistant.streaming")
        } else if let status, !status.isEmpty {
            Label { Text(status) } icon: { ProgressView().controlSize(.small) }
                .font(.callout).foregroundStyle(.secondary)
                .accessibilityIdentifier("assistant.working")
        } else if !hasInFlightActivity {
            Label { Text("Working…") } icon: { ProgressView().controlSize(.small) }
                .font(.callout).foregroundStyle(.secondary)
                .accessibilityIdentifier("assistant.working")
        }
    }
}

struct SavedNoteRow: View {
    let note: AssistantStore.SavedNote

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Note saved", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.green)
            Text(note.text).lineLimit(6).textSelection(.enabled)
            Button("Show in Notes") { AssistantWorkspace.open(.notes, itemID: "note:\(note.id)") }
                .font(.subheadline)
                .accessibilityIdentifier("assistant.savedNote.show")
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistant.savedNote")
    }
}

#endif

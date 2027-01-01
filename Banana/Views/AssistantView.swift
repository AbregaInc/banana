#if BANANA_AI
import Combine
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import Vision
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

private struct ChatAttachmentItem: Identifiable, Equatable {
    let id = UUID()
    let filename: String
    let kindLabel: String
    let symbol: String
    let extractedText: String
}

private enum ChatAttachmentExtractor {
    static let maxTextCharacters = 12_000

    static func extract(from url: URL) async throws -> ChatAttachmentItem {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let filename = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            let text = await Task.detached(priority: .userInitiated) {
                guard let document = PDFDocument(url: url) else { return "" }
                var pages: [String] = []
                var scannedPages = 0
                for idx in 0..<min(document.pageCount, 30) {
                    guard let page = document.page(at: idx) else { continue }
                    if let pageText = page.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !pageText.isEmpty {
                        pages.append(pageText)
                    } else if scannedPages < 6 {
                        scannedPages += 1
                        if let ocr = Self.ocrPDFPage(page), !ocr.isEmpty {
                            pages.append(ocr)
                        }
                    }
                }
                return String(pages.joined(separator: "\n\n").prefix(maxTextCharacters))
            }.value
            guard !text.isEmpty else {
                throw AssistantFailure(message: "Couldn’t find readable text in “\(filename)”.")
            }
            return ChatAttachmentItem(filename: filename, kindLabel: "PDF", symbol: "doc.richtext", extractedText: text)
        }

        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "webp", "tiff", "bmp", "gif"]
        if imageExtensions.contains(ext) {
            let text = try await extractImageText(from: url)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AssistantFailure(message: "Banana can read text in images and screenshots, but didn’t find any text in “\(filename)”.")
            }
            return ChatAttachmentItem(
                filename: filename,
                kindLabel: "Image",
                symbol: "photo",
                extractedText: text
            )
        }

        let data = try Data(contentsOf: url)
        let capped = data.prefix(256_000)
        let text = String(decoding: capped, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw AssistantFailure(message: "“\(filename)” appears to be empty.")
        }
        return ChatAttachmentItem(
            filename: filename,
            kindLabel: "File",
            symbol: "doc.text",
            extractedText: String(text.prefix(maxTextCharacters))
        )
    }

    private static func ocrPDFPage(_ page: PDFPage) -> String? {
        let bounds = page.bounds(for: .mediaBox)
        let scale: CGFloat = 2.0
        let size = CGSize(width: min(max(bounds.width * scale, 800), 2400), height: min(max(bounds.height * scale, 800), 3200))
        let rendered = page.thumbnail(of: size, for: .mediaBox)
        #if os(macOS)
        guard let cgImage = rendered.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        #elseif os(iOS)
        guard let cgImage = rendered.cgImage else { return nil }
        #endif
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractImageText(from url: URL) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: url)
            #if os(macOS)
            guard let nsImage = NSImage(data: data),
                  let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw AssistantFailure(message: "Couldn’t open that image.")
            }
            #elseif os(iOS)
            guard let uiImage = UIImage(data: data), let cgImage = uiImage.cgImage else {
                throw AssistantFailure(message: "Couldn’t open that image.")
            }
            #endif
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([request])
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return String(lines.joined(separator: "\n").prefix(maxTextCharacters))
        }.value
    }
}

struct AssistantView: View {
    @ObservedObject private var bodyAccess = ModuleStore.shared
    @ObservedObject private var assistant = AssistantStore.shared
    @ObservedObject private var chrome = PageChrome.shared
    @State private var composerState = AssistantComposerDraftState()
    @FocusState private var composerFocused: Bool
    @State private var showingConversations = false
    @State private var confirmingClear = false
    @State var searchOrigin: String? = nil
    @State private var eventContext: MeetingInfo?
    @State private var noteContext: (id: UUID, header: String)?
    @State private var dismissedEmailID: String?
    @State private var dismissedWhatsAppJID: String?
    @State private var attachments: [ChatAttachmentItem] = []
    @State private var showingAttachmentPicker = false
    @State private var selectedSlot: CalendarSlotDraft?
    var showsDoneButton = false
    var panelClose: (() -> Void)? = nil
    var initialEventContext: MeetingInfo? = nil
    var initialNoteID: UUID? = nil
    var initialNoteTitle: String? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    private struct CalendarSlotDraft: Identifiable {
        let start: Date
        let duration: Int
        var id: Date { start }
    }

    var body: some View {
        Group {
            if panelClose != nil {
                assistantContent
                    #if os(iOS)
                    .ignoresSafeArea(.keyboard, edges: composerFocused ? [] : .bottom)
                    #endif
            } else {
                NavigationStack {
                    #if os(iOS)
                    VerticalBarAware { verticalBar in
                        titledContent.toolbar { phoneToolbar(verticalBar: verticalBar) }
                    }
                    #else
                    titledContent
                        .toolbar {
                            ToolbarItemGroup(placement: .primaryAction) {
                                Button {
                                    showingConversations = true
                                } label: {
                                    Label("History", systemImage: "clock.arrow.circlepath")
                                }
                                .disabled(conversationActionsDisabled)
                                .help("Conversation history")
                                .accessibilityIdentifier("assistant.conversations")

                                Button {
                                    guard !assistant.messages.isEmpty || hasObject || eventContext != nil || composerState.hasText else {
                                        composerFocused = true
                                        return
                                    }
                                    Task {
                                        if await assistant.newConversation() { composerFocused = true }
                                    }
                                } label: {
                                    Label("New Chat", systemImage: "square.and.pencil")
                                }
                                .disabled(conversationActionsDisabled)
                                .help("New chat")
                                .accessibilityIdentifier("assistant.new")

                                PageMenu {
                                    Button("Shorten chat memory", systemImage: "text.append") {
                                        Task { await assistant.compact() }
                                    }
                                    .disabled(conversationActionsDisabled || !assistant.available || assistant.messages.isEmpty)
                                } label: {
                                    Label("More", systemImage: "ellipsis.circle")
                                }
                                .menuIndicator(.hidden)
                                .help("Conversation options")
                                .accessibilityIdentifier("assistant.options")
                            }
                            if showsDoneButton {
                                SheetClose { dismiss() }
                            }
                        }
                    #endif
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
                                if conversation.isBranch == true {
                                    Image(systemName: "arrow.triangle.branch")
                                        .foregroundStyle(.secondary)
                                        .accessibilityLabel("Continued from earlier reply")
                                }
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
                        Task {
                            composerState.discardPendingWrite()
                            await assistant.clearHistory()
                            restoreDraft()
                        }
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
        .fileImporter(
            isPresented: $showingAttachmentPicker,
            allowedContentTypes: [.image, .pdf, .plainText, .commaSeparatedText, .json, .utf8PlainText, .sourceCode],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task { await importAttachments(urls) }
            case .failure(let error):
                assistant.error = AssistantFailure.message(for: error)
            }
        }
        .alert("Voice request interrupted", isPresented: interruptedVoiceAlert) {
            Button("Discard Pending Request", role: .cancel) {}
        } message: {
            Text("Check the conversation before trying again. Banana won’t resend this request.")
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
            noteContext = initialNoteID.map { ($0, initialNoteTitle ?? "Meeting note") }
            assistant.activate()
            let opensDirectly = searchOrigin == nil && PageChrome.shared.agentPrefill == nil
            consumeShellPrompt()
            #if os(macOS)
            let focusesPanelComposer = panelClose != nil
            #else
            let focusesPanelComposer = false
            #endif
            if (opensDirectly && (showsDoneButton && assistant.messages.isEmpty || focusesPanelComposer)) || eventContext != nil {
                composerFocused = true
            }
            #if DEBUG
            await AssistantVerification.runIfRequested(assistant)
            await AssistantLifecycleVerification.runIfRequested(assistant)
            #if os(iOS)
            await SearchRedrawProbe.shared.runWhileConversationShows()
            #endif
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: .shellOpenAssistant)) { _ in
            if panelClose != nil { consumeShellPrompt() }
        }
        .onChange(of: assistant.historyOwner) { _, _ in
            searchOrigin = nil
            PageChrome.shared.assistantSearch = nil
            resetComposer()
        }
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
        .onChange(of: assistant.checkingAvailability) { _, _ in submitPendingQuestion() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { composerState.flushPendingWrite() }
        }
        .onDisappear { composerState.flushPendingWrite() }
    }

    private func restoreDraft() {
        composerState.restoreDraft(legacyKey: assistant.legacyDraftKey, selected: assistant.selected)
    }

    private func resetComposer() {
        eventContext = nil
        noteContext = nil
        attachments = []
        composerState.reset(legacyKey: assistant.legacyDraftKey, selected: assistant.selected)
    }

    private func importAttachments(_ urls: [URL]) async {
        if attachments.count + urls.count > 4 {
            assistant.error = "You can attach up to 4 files per message."
        }
        for url in urls.prefix(4) {
            guard attachments.count < 4 else { break }
            do {
                let item = try await ChatAttachmentExtractor.extract(from: url)
                if !attachments.contains(where: { $0.filename == item.filename && $0.extractedText == item.extractedText }) {
                    attachments.append(item)
                }
            } catch {
                assistant.error = AssistantFailure.message(for: error)
            }
        }
    }

    private var activeEmailPill: PageChrome.ActiveEmailContext? {
        guard eventContext == nil, noteContext == nil,
              let email = chrome.activeEmail,
              dismissedEmailID != email.conversationID else { return nil }
        if let chat = chrome.activeWhatsApp,
           dismissedWhatsAppJID != chat.jid,
           chat.activatedAt > email.activatedAt {
            return nil
        }
        return email
    }

    private var activeWhatsAppPill: PageChrome.ActiveWhatsAppContext? {
        guard eventContext == nil, noteContext == nil, activeEmailPill == nil,
              let chat = chrome.activeWhatsApp,
              dismissedWhatsAppJID != chat.jid else { return nil }
        return chat
    }

    private var titledContent: some View {
        assistantContent
            .navigationTitle(AppSupport.isPiVerification ? "Assistant verification" : (searchOrigin == nil ? "Banana" : ""))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
    }

    #if os(iOS)
    @ToolbarContentBuilder private func phoneToolbar(verticalBar: Bool) -> some ToolbarContent {
        if showsDoneButton {
            SheetClose { dismiss() }
        }
        if let searchOrigin {
            ToolbarItem(placement: .topBarLeading) { resultsButton(searchOrigin) }
        }
        if verticalBar {
            ToolbarItem(placement: .topBarTrailing) { newButton(labelled: false) }
                .sideBarRole(.main)
            #if !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            if showsDesktopStatus {
                ToolbarItem(placement: .topBarTrailing) { desktopStatusMenu }
                    .sideBarRole(.other)
            }
            #endif
            ToolbarItem(placement: .topBarTrailing) { historyButton(labelled: false) }
                .sideBarRole(.other)
            ToolbarItem(placement: .topBarTrailing) { conversationOptions }
                .sideBarRole(.other)
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                conversationNavigation
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            #if !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            if showsDesktopStatus {
                ToolbarItem(placement: .topBarTrailing) { desktopStatusMenu }
            }
            #endif
            ToolbarItem(placement: .topBarTrailing) { conversationOptions }
        }
    }
    #endif

    private var conversationActionsDisabled: Bool {
        assistant.busy || assistant.sending || assistant.changingConversation
    }

    private func historyButton(labelled: Bool = true) -> some View {
        Button { showingConversations = true } label: {
            conversationLabel("History", icon: "clock.arrow.circlepath", labelled: labelled)
        }
        .disabled(conversationActionsDisabled)
        .accessibilityLabel("History")
        .accessibilityIdentifier("assistant.conversations")
    }

    private func newButton(labelled: Bool = true) -> some View {
        Button {
            guard !assistant.messages.isEmpty || hasObject || eventContext != nil || composerState.hasText else {
                composerFocused = true
                return
            }
            Task {
                if await assistant.newConversation() { composerFocused = true }
            }
        } label: {
            conversationLabel("New", icon: "square.and.pencil", labelled: labelled)
        }
        .disabled(conversationActionsDisabled)
        .foregroundStyle(.primary)
        .accessibilityLabel("New chat")
        .accessibilityIdentifier("assistant.new")
    }

    private var showsDesktopStatus: Bool {
        #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        !assistant.isDiagnostic && assistant.isDesktopPaired
        #else
        false
        #endif
    }

    private func conversationLabel(_ title: LocalizedStringKey, icon: String, labelled: Bool) -> some View {
        HStack(spacing: DS.Space.xs) {
            Image(systemName: icon)
            #if os(iOS)
            if labelled && searchOrigin == nil && !showsDesktopStatus { Text(title) }
            #else
            Text(title)
            #endif
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, DS.Space.s)
        #if os(iOS)
        .frame(minWidth: 44, minHeight: 44)
        #else
        .frame(minHeight: 36)
        #endif
        .contentShape(Rectangle())
    }

    private var conversationNavigation: some View {
        HStack(spacing: 0) {
            historyButton()
            newButton()
        }
        .buttonStyle(.plain)
        .fixedSize()
        .glassEffect(.regular, in: .capsule)
    }

    #if os(macOS)
    private var desktopPanelHeaderControls: some View {
        HStack(spacing: 2) {
            MacPanelHeaderButton(
                systemImage: "clock.arrow.circlepath",
                label: "History",
                identifier: "assistant.conversations",
                disabled: conversationActionsDisabled
            ) {
                showingConversations = true
            }
            MacPanelHeaderButton(
                systemImage: "square.and.pencil",
                label: "New chat",
                identifier: "assistant.new",
                disabled: conversationActionsDisabled
            ) {
                guard !assistant.messages.isEmpty || hasObject || eventContext != nil || composerState.hasText else {
                    composerFocused = true
                    return
                }
                Task {
                    if await assistant.newConversation() { composerFocused = true }
                }
            }
            MacPanelHeaderMenu(
                disabled: conversationActionsDisabled || !assistant.available || assistant.messages.isEmpty
            ) {
                Task { await assistant.compact() }
            }
        }
    }
    #endif

    #if os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
    private var desktopIndicator: AssistantDesktopIndicator {
        AssistantDesktopIndicator.resolve(
            isPaired: assistant.isDesktopPaired,
            isDiagnostic: assistant.isDiagnostic,
            usesDesktopPeer: assistant.usesDesktopPeer,
            hasConnectedDesktopModel: assistant.hasConnectedDesktopModel,
            isChecking: assistant.checkingDesktopLink || (!assistant.available && assistant.checkingAvailability),
            deviceName: DeviceRole.current.name,
            hostName: assistant.desktopHostName,
            modelName: assistant.modelName ?? assistant.desktopModelName,
            routeLabel: assistant.desktopRouteLabel
        )
    }

    private var desktopStatusMenu: some View {
        let controlSize: CGFloat? = panelClose != nil ? panelControlSize : nil
        let indicator = desktopIndicator
        return Menu {
            Text(assistant.modelLocation)
            if assistant.usesDesktopPeer && assistant.hasConnectedDesktopModel {
                if let model = assistant.modelName ?? assistant.desktopModelName, !model.isEmpty {
                    Text(model)
                }
                if let route = assistant.desktopRouteLabel { Text("Connected via \(route)") }
                Button("Use this \(DeviceRole.current.name)", systemImage: DeviceRole.current == .pad ? "ipad" : "iphone") {
                    Task { await assistant.setUseDesktopPeer(false) }
                }
            } else if assistant.hasConnectedDesktopModel {
                Button("Use Mac", systemImage: "desktopcomputer") {
                    Task { await assistant.setUseDesktopPeer(true) }
                }
            } else {
                Button("Reconnect Mac", systemImage: "arrow.clockwise") {
                    Task { await assistant.reconnectDesktopLink(presentError: true) }
                }
                if let issue = assistant.desktopUnavailableReason {
                    Button("Why Mac is unavailable…", systemImage: "info.circle") { assistant.error = issue }
                }
            }
        } label: {
            DesktopLinkStatusGlyph(indicator: indicator)
                .frame(width: controlSize, height: controlSize)
                .contentShape(Rectangle())
        }
        .disabled(conversationActionsDisabled)
        .accessibilityLabel(indicator.accessibilityLabel)
        .accessibilityValue(indicator.accessibilityValue)
        .accessibilityIdentifier("assistant.model.location")
    }
    #endif

    private var conversationOptions: some View {
        #if os(macOS)
        let controlSize: CGFloat? = panelControlSize
        #else
        let controlSize: CGFloat? = panelClose != nil ? panelControlSize : nil
        #endif
        return PageMenu {
            Button("Shorten chat memory", systemImage: "text.append") { Task { await assistant.compact() } }
                .disabled(conversationActionsDisabled || !assistant.available || assistant.messages.isEmpty)
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: controlSize, height: controlSize)
                .contentShape(Rectangle())
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        #endif
        .accessibilityLabel("Conversation options")
        .accessibilityIdentifier("assistant.options")
    }

    private var panelControlSize: CGFloat {
        #if os(macOS)
        36
        #else
        44
        #endif
    }

    private func resultsButton(_ words: String) -> some View {
        Button {
            if let panelClose { panelClose() } else { dismiss() }
            ShellSearch.shared.restore(words)
        } label: {
            #if os(iOS)
            ViewThatFits(in: .horizontal) {
                Label("Results", systemImage: "chevron.left").labelStyle(.titleAndIcon).fixedSize()
                Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityLabel("Back to search results")
            #else
            Label("Results", systemImage: "chevron.left").labelStyle(.titleAndIcon)
            #endif
        }
        .accessibilityIdentifier("assistant.results")
    }

    private var assistantContent: some View {
        VStack(spacing: 0) {
            if let panelClose {
                HStack(spacing: DS.Space.xs) {
                    if let searchOrigin {
                        resultsButton(searchOrigin)
                    } else {
                        Text("Chat")
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .fixedSize()
                            .accessibilityAddTraits(.isHeader)
                    }
                    Spacer(minLength: 0)
                    #if os(macOS)
                    desktopPanelHeaderControls
                    Rectangle()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 1, height: 14)
                        .padding(.horizontal, 4)
                    MacPanelHeaderButton(
                        systemImage: "xmark",
                        label: "Close chat",
                        identifier: "assistant.panel.close",
                        disabled: false,
                        action: panelClose
                    )
                    #else
                    #if !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
                    if !assistant.isDiagnostic && assistant.isDesktopPaired {
                        desktopStatusMenu
                    }
                    #endif
                    conversationNavigation
                    conversationOptions
                    Button(action: panelClose) {
                        Image(systemName: "xmark")
                            .frame(width: panelControlSize, height: panelControlSize)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Close chat")
                    .accessibilityIdentifier("assistant.panel.close")
                    #endif
                }
                #if os(macOS)
                .padding(.horizontal, 16)
                .frame(height: 38)
                .background(conversationBackground)
                #else
                .buttonStyle(.borderless)
                .padding(.horizontal, DS.Space.m)
                .padding(.vertical, DS.Space.s)
                #endif
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    workspaceStack
                }
                .id(assistant.selected)
                .defaultScrollAnchor(hasObject ? nil : .bottom, for: .initialOffset)
                .accessibilityIdentifier("assistant.messages")
                .scrollDismissesKeyboard(.interactively)
                .background(conversationBackground)
                .onChange(of: assistant.messages.last?.id) { _, id in
                    if id != nil { proxy.scrollTo("assistant.bottom", anchor: .bottom) }
                }
                #if os(iOS)
                .onChange(of: assistant.offline.waiting(in: assistant.selected).last?.id) { _, id in
                    if id != nil { proxy.scrollTo("assistant.bottom", anchor: .bottom) }
                }
                #endif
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
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    #if os(macOS)
                    Divider()
                    #else
                    if panelClose != nil { Divider() }
                    #endif
                    composer
                }
            }
        }
        .background {
            conversationBackground
        }
    }

    private var conversationBackground: Color {
        #if os(iOS)
        panelClose != nil ? Color(uiColor: .secondarySystemGroupedBackground) : DS.Palette.page
        #else
        panelClose != nil ? Color(nsColor: .windowBackgroundColor) : DS.Palette.page
        #endif
    }

    private var composer: some View {
        AssistantComposerView(
            state: composerState,
            focused: $composerFocused,
            eventContext: $eventContext,
            noteContext: $noteContext,
            activeEmail: activeEmailPill,
            activeWhatsApp: activeWhatsAppPill,
            dismissEmail: { dismissedEmailID = chrome.activeEmail?.conversationID },
            dismissWhatsApp: { dismissedWhatsAppJID = chrome.activeWhatsApp?.jid },
            attachments: $attachments,
            attach: { showingAttachmentPicker = true },
            conversationBackground: conversationBackground,
            isPanel: panelClose != nil,
            composerScope: { composerScope },
            send: send,
            offlineChooser: offlineChooser
        )
    }

    static func isModelConfigurationError(_ text: String) -> Bool {
        switch text {
        case "Invalid Apple maxTokens", "Invalid Apple temperature", "Unsupported Apple tool choice",
             "Apple provider does not expose reasoning controls", "Apple provider does not expose thinking budgets",
             "Apple provider does not support deferred inference":
            true
        default:
            false
        }
    }

    static func settled(_ activity: String, omitPreparation: Bool = false) -> String {
        let map: [String: (singular: String, plural: String)] = [
            "Reading nutrition records": ("Read nutrition records", "Read nutrition records"),
            "Reading nutrient records": ("Read nutrient records", "Read nutrient records"),
            "Looking up notes": ("Looked up notes", "Looked up notes"),
            "Reading a note": ("Read a note", "Read notes"),
            "Saving a note": ("Saved a note", "Saved notes"),
            "Preparing a note": ("Prepared a note draft", "Prepared note drafts"),
            "Reading the day plan": ("Read the day plan", "Read the day plan"),
            "Reading calendar events": ("Read calendar events", "Read calendar events"),
            "Updating nutrition view": ("Updated the nutrition view", "Updated the nutrition view"),
            "Preparing meal draft": ("Prepared a meal draft", "Prepared meal drafts"),
            "Preparing event draft": ("Prepared an event draft", "Prepared event drafts"),
            "Preparing event cancellation": ("Prepared an event cancellation", "Prepared event cancellations"),
            "Preparing event update": ("Prepared an event update", "Prepared event updates"),
            "Preparing event RSVP": ("Prepared an RSVP", "Prepared RSVPs"),
            "Preparing invitation reply": ("Prepared an invitation reply", "Prepared invitation replies"),
            "Preparing mail draft": ("Prepared an email draft", "Prepared email drafts"),
            "Preparing email draft": ("Prepared an email draft", "Prepared email drafts"),
            "Preparing reply draft": ("Prepared a reply draft", "Prepared reply drafts"),
            "Preparing email confirmation": ("Prepared an email action", "Prepared email actions"),
            "Preparing reminder draft": ("Prepared a reminder draft", "Prepared reminder drafts"),
            "Preparing task draft": ("Prepared a task draft", "Prepared task drafts"),
            "Looking up contacts": ("Looked up contacts", "Looked up contacts"),
            "Reading booking link": ("Checked booking link", "Checked booking link"),
            "Reading personal context": ("Checked preferences", "Checked preferences"),
            "Reading workouts": ("Read workouts", "Read workouts"),
            "Reading sleep and health trends": ("Read sleep and health trends", "Read sleep and health trends"),
            "Reading reminders": ("Read reminders", "Read reminders"),
            "Reading routines": ("Read routines", "Read routines"),
            "Checking weather forecast": ("Checked weather forecast", "Checked weather forecast"),
            "Reading podcasts": ("Read podcasts", "Read podcasts"),
            "Reading podcast transcript": ("Read podcast transcript", "Read podcast transcript"),
            "Searching Banana": ("Searched Banana", "Searched Banana"),
            "Searching Email": ("Searched email", "Searched email"),
            "Reading a thread": ("Read email", "Read emails"),
            "Checking the inbox": ("Checked inbox", "Checked inbox"),
            "Reading email attachments": ("Read email attachments", "Read email attachments"),
            "Checking WhatsApp": ("Checked WhatsApp", "Checked WhatsApp"),
            "Reading WhatsApp messages": ("Read WhatsApp messages", "Read WhatsApp messages"),
            "Preparing WhatsApp message": ("Prepared a WhatsApp message", "Prepared WhatsApp messages"),
            "Preparing WhatsApp action": ("Prepared a WhatsApp action", "Prepared WhatsApp actions"),
            "Checking Taken": ("Checked Taken", "Checked Taken"),
            "Preparing Taken log": ("Prepared a Taken log", "Prepared Taken logs"),
            "Checking alarms": ("Checked alarms", "Checked alarms"),
            "Preparing alarm": ("Prepared an alarm", "Prepared alarms"),
            "Checking travel": ("Checked flights and commutes", "Checked flights and commutes"),
            "Preparing morning briefing": ("Prepared your briefing", "Prepared your briefing"),
            "Controlling podcast playback": ("Updated podcast playback", "Updated podcast playback"),
            "Saving preference": ("Saved your preference", "Saved your preferences"),
            "Reading webpage": ("Read webpage", "Read webpages"),
            "Preparing note update": ("Prepared a note update", "Prepared note updates"),
            "Preparing reminder update": ("Prepared a reminder update", "Prepared reminder updates"),
            "Preparing routine update": ("Prepared a routine update", "Prepared routine updates"),
            "Preparing meal update": ("Prepared a meal update", "Prepared meal updates"),
            "Analyzing file": ("Analyzed file", "Analyzed files"),
            "Running isolated sandbox": ("Analyzed file", "Analyzed files"),
            "Checking calendar availability": ("Checked calendar availability", "Checked calendar availability"),
            "Opening Banana page": ("Opened a Banana page", "Opened Banana pages"),
        ]
        let steps = activity.components(separatedBy: " · ").compactMap { rawStep -> String? in
            let trimmed = rawStep.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "Finding tools" || trimmed.hasPrefix("Finding tools (")
                || trimmed == "Working" || trimmed.hasPrefix("Working (") { return nil }
            if omitPreparation, trimmed.hasPrefix("Preparing ") { return nil }
            if let range = trimmed.range(of: #" \(×(\d+)\)$"#, options: .regularExpression) {
                let base = String(trimmed[..<range.lowerBound])
                let countDigits = trimmed[range].filter(\.isNumber)
                if let count = Int(countDigits), let entry = map[base] {
                    if entry.plural.hasPrefix("Prepared ") {
                        return "Prepared \(count) " + entry.plural.dropFirst("Prepared ".count)
                    }
                    return "\(entry.plural) (\(count))"
                }
            }
            return map[trimmed]?.singular ?? trimmed
        }
        return steps.joined(separator: " · ")
    }

    static func activitySymbol(for activity: String) -> String {
        let firstStep = (activity.components(separatedBy: " · ").first ?? activity).lowercased()
        if firstStep.contains("inbox") || firstStep.contains("email") || firstStep.contains("thread") || firstStep.contains("attachment") { return "envelope" }
        if firstStep.contains("whatsapp") { return "message" }
        if firstStep.contains("taken") || firstStep.contains("supplement") { return "pills" }
        if firstStep.contains("alarm") { return "alarm" }
        if firstStep.contains("travel") || firstStep.contains("flight") || firstStep.contains("commute") { return "airplane" }
        if firstStep.contains("briefing") { return "sun.horizon" }
        if firstStep.contains("webpage") || firstStep.contains("url") { return "globe" }
        if firstStep.contains("preference") { return "person.crop.circle" }
        if firstStep.contains("calendar") || firstStep.contains("day plan") || firstStep.contains("event") { return "calendar" }
        if firstStep.contains("reminder") || firstStep.contains("task") { return "checklist" }
        if firstStep.contains("weather") { return "cloud.sun" }
        if firstStep.contains("note") { return "doc.text" }
        if firstStep.contains("availability") || firstStep.contains("free time") { return "clock" }
        if firstStep.contains("workout") { return "figure.run" }
        if firstStep.contains("sleep") || firstStep.contains("health") { return "heart" }
        if firstStep.contains("routine") { return "repeat" }
        if firstStep.contains("podcast") { return "headphones" }
        if firstStep.contains("sandbox") { return "terminal" }
        if firstStep.contains("tool") { return "wrench.and.screwdriver" }
        if firstStep.contains("search") { return "magnifyingglass" }
        return "checkmark"
    }

    @ViewBuilder private var workspaceStack: some View {
        #if os(macOS)
        let inset: CGFloat = panelClose != nil ? 16 : 20
        if assistant.messages.isEmpty && !hasTrailingObject && !assistant.busy {
            emptyStateView
                .padding(inset)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
        } else {
            LazyVStack(alignment: .leading, spacing: 10) { workspaceContent }
                .padding(.horizontal, inset)
                .padding(.vertical, 16)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        #else
        if assistant.messages.isEmpty && !hasTrailingObject && !assistant.busy {
            emptyStateView
                .padding(20)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
        } else if panelClose == nil && hasObject && sizeClass == .regular && !assistant.messages.isEmpty {
            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 20) { objectContent(showsRequest: false) }
                    .frame(maxWidth: 640, alignment: .leading)
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text("Conversation").font(.headline)
                    conversationMessages
                }
                .frame(width: 340, alignment: .leading)
                .accessibilityIdentifier("assistant.conversation.column")
            }
            .padding(24).frame(maxWidth: 1080, alignment: .leading).frame(maxWidth: .infinity)
        } else {
            LazyVStack(alignment: .leading, spacing: 10) { workspaceContent }
                .padding(20).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
        }
        #endif
    }

    private var starterSuggestions: [(label: String, prompt: String, symbol: String)] {
        var items: [(String, String, String)] = [
            ("Catch me up on today", "Give me a quick briefing on my day today.", "sun.horizon"),
            ("Find free time this week", "When am I free for an hour this week?", "calendar"),
        ]
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if FeatureAccessStore.shared.whatsAppAvailable {
            items.append(("What did I miss on WhatsApp?", "What unread WhatsApp messages do I have?", "message"))
        }
        #endif
        if items.count < 4 {
            items.append(("Set an alarm", "Wake me up in 20 minutes", "alarm"))
        }
        return Array(items.prefix(4))
    }

    private var emptyStateView: some View {
        VStack(spacing: DS.Space.m) {
            Image(systemName: "sparkles")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(DS.Palette.accent.opacity(0.85))
            Text("Ask Banana")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            if assistant.available && !assistant.isDiagnostic {
                VStack(spacing: DS.Space.xs) {
                    ForEach(starterSuggestions, id: \.label) { item in
                        Button {
                            composerState.updateText(item.prompt)
                            send()
                        } label: {
                            HStack(spacing: DS.Space.s) {
                                Image(systemName: item.symbol)
                                    .font(.footnote)
                                    .foregroundStyle(DS.Palette.accent)
                                    .frame(width: 18)
                                Text(item.label)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, DS.Space.m)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(conversationActionsDisabled)
                    }
                }
                .frame(maxWidth: 320)
                .padding(.top, DS.Space.xs)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 96)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistant.empty")
    }

    private func filterVisibleActions(_ actions: [AssistantAction]) -> [AssistantAction] {
        guard !bodyAccess.fitnessEligible else { return actions }
        func requiresBody(_ raw: String?) -> Bool {
            raw.flatMap(AppSection.init(rawValue:))?.requiresBodyAccess == true
        }
        return actions.compactMap { action in
            guard action.kind != .meal, !requiresBody(action.section) else { return nil }
            var visible = action
            visible.results = action.results?.filter { !requiresBody($0.section) }
            return visible
        }
    }

    private var visibleActions: [AssistantAction] {
        filterVisibleActions(assistant.workspace?.allActions ?? [])
    }

    private var inlineWorkspaceActionIDs: Set<String> {
        Set(assistant.messages.flatMap { $0.actions ?? [] }.map(\.id))
    }

    private var trailingWorkspaceActions: [AssistantAction] {
        let inlineIDs = inlineWorkspaceActionIDs
        return visibleActions.filter { !inlineIDs.contains($0.id) }
    }

    private var hasObject: Bool { (bodyAccess.fitnessEligible && assistant.hasSurface) || !visibleActions.isEmpty }
    private var hasTrailingObject: Bool { (bodyAccess.fitnessEligible && assistant.hasSurface) || !trailingWorkspaceActions.isEmpty }

    @ViewBuilder private var workspaceContent: some View {
        conversationMessages
        if hasTrailingObject {
            objectContent(actions: trailingWorkspaceActions, showsRequest: false)
        }
        Color.clear.frame(height: 1).id("assistant.bottom")
    }

    @ViewBuilder private func renderWorkspaceActionGroups(_ resolved: [AssistantAction], showsRequest: Bool) -> some View {
        if !resolved.isEmpty {
            Color.clear.frame(height: 0).id("assistant.workspace.top")
            let groups = AssistantWorkspaceGroup.grouped(resolved)
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                if index > 0 { Divider() }
                switch group {
                case .batch(let batchActions):
                    AssistantBatchWorkspaceView(actions: batchActions)
                case .single(let action):
                    AssistantWorkspaceView(action: action, request: showsRequest && index == 0 ? action.sourceRequest : nil)
                        .id(action.id)
                }
            }
        }
    }

    @ViewBuilder private func objectContent(actions: [AssistantAction]? = nil, showsRequest: Bool = true) -> some View {
        let resolved = actions ?? visibleActions
        renderWorkspaceActionGroups(resolved, showsRequest: showsRequest)
        #if BANANA_MODULE_FOOD
        if resolved.isEmpty || assistant.surface?.hasMealReview == true { nutritionContent }
        #endif
    }

    @ViewBuilder private var nutritionContent: some View {
        #if BANANA_MODULE_FOOD
        if bodyAccess.fitnessEligible, let surface = assistant.surface {
            Color.clear.frame(height: 0).id("assistant.surface.top")
            AssistantNutritionView(surface: surface)
        }
        #endif
    }

    @ViewBuilder private var conversationMessages: some View {
        if assistant.hasEarlier {
            Button("Load earlier messages") { Task { await assistant.loadEarlier() } }
                .accessibilityIdentifier("assistant.earlier")
        }
        ForEach(Array(assistant.messages.enumerated()), id: \.element.id) { index, message in
            let isNewTurn = index > 0 && message.role == "user"
        let nextMessage = assistant.messages.indices.contains(index + 1) ? assistant.messages[index + 1] : nil
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            messageView(message, followedBy: nextMessage)
                #if os(iOS)
                if let answer = assistant.offline.phoneAnswer(forMessage: message.id, in: assistant.selected) {
                    phoneAnswerRow(answer)
                }
                #endif
            }
            .padding(.top, isNewTurn ? 14 : 0)
            .id(message.id)
        }
        if assistant.busy {
            StreamingAssistantRow(
                conversationID: assistant.selected,
                hasInFlightActivity: assistant.messages.last?.role == "activity",
            )
        }
        #if os(iOS)
        ForEach(assistant.offline.waiting(in: assistant.selected)) { item in waitingRow(item) }
        #endif
    }

    #if os(iOS)
    private func phoneAnswerRow(_ answer: AssistantOfflineLedger.PhoneAnswer) -> some View {
        HStack(spacing: DS.Space.m) {
            Label(AssistantOfflineCopy.answered(deviceName: DeviceRole.current.name),
                  systemImage: DeviceRole.current == .pad ? "ipad" : "iphone")
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("assistant.offline.answered")
            switch AssistantPhoneAnswerFollowUp.of(answer, macReachable: assistant.macReachable) {
            case .redoOnMac:
                Button { assistant.redoOnMac(answer.id) } label: {
                    Text(AssistantOfflineCopy.redo).frame(minHeight: DS.Row.minHeight).contentShape(Rectangle())
                }
                .buttonStyle(.inline)
                .accessibilityIdentifier("assistant.offline.redo")
            case .macUnavailable:
                Text(AssistantOfflineCopy.unavailable)
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(minHeight: DS.Row.minHeight)
                    .accessibilityIdentifier("assistant.offline.unavailable")
            case .none:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func waitingRow(_ item: AssistantOfflineLedger.Waiting) -> some View {
        let parsed = Self.displayUserMessage(item.text)
        let spoken = parsed.attachedNames.isEmpty ? parsed.body : "\(parsed.body), with \(parsed.attachedNames.count) attachment\(parsed.attachedNames.count == 1 ? "" : "s")"
        return VStack(alignment: .trailing, spacing: DS.Space.xs) {
            userBubble(item.text)
                .foregroundStyle(.secondary)
                .accessibilityLabel("You, " + spoken)
                .accessibilityIdentifier("assistant.offline.waiting.message")
            Label(AssistantOfflineCopy.waiting, systemImage: "desktopcomputer")
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("assistant.offline.waiting")
            HStack(spacing: DS.Space.m) {
                Button { Task { await assistant.answerWaitingOnDevice(item.id) } } label: {
                    Text(AssistantOfflineChoice.answerOnDevice.title(deviceName: DeviceRole.current.name))
                        .frame(minHeight: DS.Row.minHeight).contentShape(Rectangle())
                }
                .disabled(!assistant.available || conversationActionsDisabled)
                .accessibilityIdentifier("assistant.offline.waiting.answerHere")
                Button { assistant.cancelWaiting(item.id) } label: {
                    Text(AssistantOfflineCopy.cancel).frame(minHeight: DS.Row.minHeight).contentShape(Rectangle())
                }
                .accessibilityIdentifier("assistant.offline.waiting.cancel")
            }
            .buttonStyle(.inline)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .id(item.id)
    }
    #endif

    private static func displayUserMessage(_ raw: String) -> (body: String, attachedNames: [String]) {
        let markers = [
            "\n\nSelected calendar event:",
            "\n\nSelected meeting note id:",
            "\n\nCurrently open email in Banana:",
            "\n\nCurrently open WhatsApp chat in Banana:",
            "\n\nAttached files:\n",
        ]
        var earliest = raw.endIndex
        for marker in markers {
            if let range = raw.range(of: marker), range.lowerBound < earliest {
                earliest = range.lowerBound
            }
        }
        let body = String(raw[..<earliest]).trimmingCharacters(in: .whitespacesAndNewlines)
        var attachedNames: [String] = []
        if let attachRange = raw.range(of: "\n\nAttached files:\n") {
            let tail = raw[attachRange.upperBound...]
            for line in tail.split(separator: "\n", omittingEmptySubsequences: true) where line.hasPrefix("--- ") && line.hasSuffix(" ---") {
                let inner = line.dropFirst(4).dropLast(4)
                if let colon = inner.range(of: ": ") {
                    attachedNames.append(String(inner[colon.upperBound...]))
                }
            }
        }
        return (body.isEmpty ? raw : body, attachedNames)
    }

    private func userBubble(_ text: String) -> some View {
        #if os(macOS)
        let cornerRadius: CGFloat = 14
        let verticalPad: CGFloat = 7
        let horizontalPad: CGFloat = 12
        let leadingPad: CGFloat = 28
        #else
        let cornerRadius: CGFloat = 16
        let verticalPad = DS.Space.s
        let horizontalPad = DS.Space.m
        let leadingPad = DS.Space.xl
        #endif
        let parsed = Self.displayUserMessage(text)
        return VStack(alignment: .trailing, spacing: 4) {
            Text(parsed.body)
                .font(.body)
                .lineSpacing(2)
                .textSelection(.enabled)
            if !parsed.attachedNames.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "paperclip")
                        .font(.caption2)
                    Text(parsed.attachedNames.joined(separator: ", "))
                        .font(.caption)
                        .lineLimit(1)
                }
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, verticalPad)
        .padding(.horizontal, horizontalPad)
        .background(DS.Palette.selection, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .padding(.leading, leadingPad)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder private func messageView(_ message: AssistantMessage, followedBy nextMessage: AssistantMessage? = nil) -> some View {
        if let agenda = message.agenda {
            AssistantAgendaReply(agenda: agenda).equatable()
        } else if let card = message.card {
            AssistantCardView(card: card, pickSlot: pickSlot)
            .equatable()
        } else if message.role == "workspace", let rawActions = message.actions {
            let actions = filterVisibleActions(rawActions)
            if !actions.isEmpty {
                renderWorkspaceActionGroups(actions, showsRequest: false)
            }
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
                let showsActionCardNext = nextMessage?.role == "workspace" || nextMessage?.card?.kind == "action_receipt"
                let settledText = Self.settled(message.text, omitPreparation: showsActionCardNext)
                if !settledText.isEmpty {
                    Label(settledText, systemImage: Self.activitySymbol(for: message.text))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else if message.role == "user" {
            let parsed = Self.displayUserMessage(message.text)
            let spoken = parsed.attachedNames.isEmpty ? parsed.body : "\(parsed.body), with \(parsed.attachedNames.count) attachment\(parsed.attachedNames.count == 1 ? "" : "s")"
            userBubble(message.text)
                .accessibilityLabel("You, " + spoken)
                .accessibilityIdentifier("assistant.message.user")
        } else {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                if message.role == "error" {
                    Label("Couldn’t finish", systemImage: "exclamationmark.circle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DS.Palette.danger)
                        .accessibilityIdentifier("assistant.message.error")
                    if Self.isModelConfigurationError(message.text) {
                        Text("The on-device model can’t use these request settings.")
                        DisclosureGroup("Technical details") {
                            Text(message.text).textSelection(.enabled)
                        }
                    } else {
                        Text(message.text).textSelection(.enabled)
                    }
                    if let retryPrompt = retryPrompt(for: message) {
                        Button {
                            retry(retryPrompt)
                        } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                                .frame(minHeight: DS.Row.minHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.inline)
                        .disabled(conversationActionsDisabled)
                        .accessibilityIdentifier("assistant.message.error.retry")
                    }
                } else {
                    AssistantReplyText(message.text)
                        .equatable()
                        .accessibilityIdentifier("assistant.message.\(message.role)")
                    if message.role == "assistant" {
                        AnswerRating(messageID: message.id, answerText: message.text,
                                     canBranch: message.canBranch == true,
                                     branchDisabled: conversationActionsDisabled) {
                            Task {
                                if await assistant.branchConversation(from: message.id) { composerFocused = true }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func retryPrompt(for message: AssistantMessage) -> String? {
        let entries = assistant.messages.map {
            AssistantRetryPrompt.Entry(id: $0.id, role: $0.role, text: $0.text)
        }
        return AssistantRetryPrompt.precedingUserPrompt(forErrorMessageID: message.id, in: entries)
    }

    private func retry(_ prompt: String) {
        guard !conversationActionsDisabled else { return }
        let owner = assistant.historyOwner, selection = assistant.selected
        Task {
            guard assistant.historyOwner == owner, assistant.selected == selection else { return }
            _ = await assistant.send(prompt)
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
            composerState.setIncomingDraft("Move this event to \(slot.date) at \(slot.start), keeping its duration.")
            composerFocused = true
        } else {
            composerFocused = false
            selectedSlot = CalendarSlotDraft(start: start, duration: min(60, slot.durationMinutes))
        }
    }

    private func consumeShellPrompt() {
        guard let request = PageChrome.shared.agentPrefill else { return }
        PageChrome.shared.agentPrefill = nil
        searchOrigin = request.text
        eventContext = nil
        noteContext = nil
        if request.submit {
            composerState.setPendingQuestion(request.text)
            submitPendingQuestion()
        } else {
            if assistant.selected != nil, composerState.draft.isEmpty {
                composerState.updateText(request.text)
            } else {
                composerState.setIncomingDraft(request.text)
            }
            composerFocused = true
        }
    }

    private func submitPendingQuestion() {
        guard let text = composerState.pendingQuestion, assistant.selected != nil, !conversationActionsDisabled else { return }
        #if os(iOS)
        let route = assistant.offlineRoute
        #else
        let route = AssistantRoute.send
        #endif
        var choice: AssistantOfflineChoice?
        if route.offersChoice {
            guard assistant.available || !assistant.checkingAvailability else { return }
            choice = route.returnKeyChoice
            if choice == nil || (choice == .answerOnDevice && !assistant.available) {
                composerState.setPendingQuestion(nil)
                composerState.setIncomingDraft(text)
                composerFocused = true
                return
            }
        }
        guard choice == .sendWhenMacIsBack || assistant.available else { return }
        composerState.setPendingQuestion(nil)
        let owner = assistant.historyOwner, selection = assistant.selected
        Task {
            guard assistant.historyOwner == owner, assistant.selected == selection else { return }
            if !(await deliver(text, choice)), assistant.historyOwner == owner, assistant.selected == selection {
                composerState.setIncomingDraft(text)
                composerFocused = true
            }
        }
    }

    private func deliver(_ text: String, _ choice: AssistantOfflineChoice?) async -> Bool {
        #if os(iOS)
        if let choice { return await assistant.chooseOffline(choice, text: text) }
        #endif
        return await assistant.send(text)
    }

    private var offlineChooser: ((AssistantOfflineChoice) -> Void)? {
        #if os(iOS)
        return { choice in submit(choice) }
        #else
        return nil
        #endif
    }

    private var interruptedVoiceAlert: Binding<Bool> {
        let pending = assistant.interruptedVoice
        return Binding(get: { pending != nil }, set: { presented in
            if !presented, let pending { assistant.discardInterruptedVoice(pending) }
        })
    }

    private var composerScope: String {
        let eventPart = eventContext.map {
            let title = String(reflecting: $0.title)
            let date = $0.start.formatted(.iso8601)
            let id = $0.eventID.map { ", eventKey " + AssistantCalendarQuery.eventKey(for: $0) } ?? ""
            return "\n\nSelected calendar event: \(title), starts \(date)\(id). References to this event mean that occurrence."
        } ?? ""
        let notePart = noteContext.map {
            "\n\nSelected meeting note id: \($0.id.uuidString) (\(String(reflecting: $0.header))). Use read_note with id \"\($0.id.uuidString)\" to inspect its transcript, personal notes, and summary."
        } ?? ""
        let emailPart = activeEmailPill.map { email in
            let fromText = email.sender.isEmpty ? "" : ", from \(String(reflecting: email.sender))"
            return "\n\nCurrently open email in Banana: subject \(String(reflecting: email.subject))\(fromText), selectionKey \(email.conversationID), account \(email.account). If the user refers to \"this email\" or \"this\", inspect or act on this thread using selectionKey \"\(email.conversationID)\"."
        } ?? ""
        let whatsAppPart = activeWhatsAppPill.map { chat in
            "\n\nCurrently open WhatsApp chat in Banana: \(String(reflecting: chat.title)) (\(chat.isGroup ? "group" : "direct"), chatJID \"\(chat.jid)\"). If the user refers to \"this chat\", \"this message\", or \"this\", inspect or reply to chatJID \"\(chat.jid)\"."
        } ?? ""
        let attachmentPart: String = attachments.isEmpty ? "" : "\n\nAttached files:\n" + attachments.map { item in
            "--- \(item.kindLabel): \(item.filename) ---\n\(item.extractedText)"
        }.joined(separator: "\n\n")
        return eventPart + notePart + emailPart + whatsAppPart + attachmentPart
    }

    private func send() { submit(nil) }

    private func submit(_ choice: AssistantOfflineChoice?) {
        let original = composerState.text
        let trimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        let text = trimmed.isEmpty
            ? "Please review the attached \(attachments.count == 1 ? attachments[0].filename : "files")."
            : trimmed
        let owner = assistant.historyOwner, selection = assistant.selected
        let scope = composerScope
        let sentAttachments = attachments
        Task {
            guard assistant.historyOwner == owner, assistant.selected == selection else { return }
            if await deliver(text + scope, choice), assistant.historyOwner == owner, assistant.selected == selection {
                if composerState.clearAfterSend(matching: original) || original.isEmpty {
                    composerFocused = false
                }
                if attachments == sentAttachments {
                    attachments = []
                }
            }
        }
    }

}

private struct AssistantAgendaReply: View, Equatable {
    let agenda: AssistantAgenda
    @Environment(\.locale) private var locale

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.agenda == rhs.agenda }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            AssistantReplyText(text, markdown: false).equatable()
            Button {
                AssistantWorkspace.open(.plan)
            } label: {
                Text("Open Plan").frame(minHeight: DS.Row.minHeight).contentShape(Rectangle())
            }
            .buttonStyle(.inline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("assistant.agenda")
    }

    private var text: String { Self.description(agenda, locale: locale) }

    static func description(_ agenda: AssistantAgenda, locale: Locale) -> String {
        let heading = agenda.heading + " · " + agenda.zoneLabel + (agenda.sampleData == true ? " · Sample data" : "")
        let lines = agenda.items.map { item in
            var line = "• \(agenda.time(item, locale: locale)) — \(item.title)"
            if let origin = item.startTimeZone, let destination = item.endTimeZone, origin != destination,
               !origin.isEmpty, !destination.isEmpty {
                if let start = agenda.sourceTime(item.start, zoneID: origin) { line += "\n  Departure: " + start }
                if let end = agenda.sourceTime(item.end, zoneID: destination) { line += "\n  Arrival: " + end }
            }
            return line
        }
        var paragraphs = [heading]
        if !lines.isEmpty {
            paragraphs.append(lines.joined(separator: "\n"))
        } else {
            paragraphs.append(agenda.isComplete == false
                              ? "No events found in the available calendars." : "Nothing scheduled for this day.")
        }
        if let note = agenda.coverageNote, !note.isEmpty { paragraphs.append(note) }
        if agenda.hasMore { paragraphs.append("More items are available in Plan.") }
        return paragraphs.joined(separator: "\n\n")
    }

}

private struct AssistantComposerView: View {
    @ObservedObject var state: AssistantComposerDraftState
    @ObservedObject private var assistant = AssistantStore.shared
    var focused: FocusState<Bool>.Binding
    @Binding var eventContext: MeetingInfo?
    @Binding var noteContext: (id: UUID, header: String)?
    let activeEmail: PageChrome.ActiveEmailContext?
    let activeWhatsApp: PageChrome.ActiveWhatsAppContext?
    let dismissEmail: () -> Void
    let dismissWhatsApp: () -> Void
    @Binding var attachments: [ChatAttachmentItem]
    let attach: () -> Void
    let conversationBackground: Color
    var isPanel: Bool = false
    let composerScope: () -> String
    let send: () -> Void
    let offlineChooser: ((AssistantOfflineChoice) -> Void)?

    private var composerText: Binding<String> {
        Binding(get: { state.text }, set: { state.updateText($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            #if os(macOS) && BANANA_AI
            LocalModelDownloadBanner()
            #endif
            if assistant.loadingLocalModel {
                ProgressView("Getting Banana ready…")
                    .progressViewStyle(.linear)
                    .font(.footnote)
                    .accessibilityValue("In progress")
                    .accessibilityIdentifier("assistant.model.loading")
            } else if !assistant.available && assistant.checkingAvailability {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Opening chat")
                    .accessibilityIdentifier("assistant.opening")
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
                Text("\(assistant.summaryCount) summarized")
                    .font(.caption).accessibilityIdentifier("assistant.test.summaries")
            }
            #if os(iOS)
            SearchRedrawProbeLabel()
            #endif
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
            if let noteContext {
                HStack {
                    Label("About " + noteContext.header, systemImage: "note.text")
                        .font(.subheadline).lineLimit(2)
                        .accessibilityLabel("About " + noteContext.header)
                        .accessibilityIdentifier("assistant.noteContext")
                    Spacer(minLength: 0)
                    Button("Remove note context", systemImage: "xmark") { self.noteContext = nil }
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            if let activeEmail {
                HStack(spacing: DS.Space.xs) {
                    Label("Viewing email: " + activeEmail.subject, systemImage: "envelope")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("assistant.emailContext")
                    Spacer(minLength: 0)
                    Button("Ignore open email", systemImage: "xmark", action: dismissEmail)
                        .labelStyle(.iconOnly)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.plain)
                        #if os(iOS)
                        .frame(minWidth: 44, minHeight: 44)
                        #else
                        .frame(minWidth: 28, minHeight: 28)
                        #endif
                }
                .padding(.horizontal, DS.Space.s)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if let activeWhatsApp {
                HStack(spacing: DS.Space.xs) {
                    Label("Viewing chat: " + activeWhatsApp.title, systemImage: "message")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("assistant.whatsAppContext")
                    Spacer(minLength: 0)
                    Button("Ignore open WhatsApp chat", systemImage: "xmark", action: dismissWhatsApp)
                        .labelStyle(.iconOnly)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.plain)
                        #if os(iOS)
                        .frame(minWidth: 44, minHeight: 44)
                        #else
                        .frame(minWidth: 28, minHeight: 28)
                        #endif
                }
                .padding(.horizontal, DS.Space.s)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: DS.Space.xs) {
                        ForEach(attachments) { item in
                            HStack(spacing: 4) {
                                Image(systemName: item.symbol)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(item.filename)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                Button {
                                    attachments.removeAll { $0.id == item.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(item.filename)")
                            }
                            .padding(.horizontal, DS.Space.s)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                    }
                }
                .accessibilityIdentifier("assistant.attachments")
            }
            #if BANANA_FEATURE_VOICE
            SpokenAssistantInput(
                text: composerText,
                focused: focused,
                scope: composerScope,
                send: send,
                choose: offlineChooser,
                attach: attach,
                hasAttachments: !attachments.isEmpty
            )
            #else
            AgentInputField(
                text: composerText,
                focused: focused,
                send: send,
                choose: offlineChooser,
                attach: attach,
                hasAttachments: !attachments.isEmpty
            )
            #endif
        }
        #if os(macOS)
        .padding(.horizontal, isPanel ? 16 : DS.Space.l)
        .padding(.vertical, 10)
        #else
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.s)
        #endif
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .background(conversationBackground)
    }
}

private struct AssistantReplyText: View, Equatable {
    let text: String
    let markdown: Bool
    let cachesResult: Bool

    init(_ text: String, markdown: Bool = true, cachesResult: Bool = true) {
        self.text = text
        self.markdown = markdown
        self.cachesResult = cachesResult
    }

    private var rendered: AttributedString {
        guard markdown else { return AttributedString(text) }
        return cachesResult
            ? AssistantMarkdownCache.shared.attributedString(for: text)
            : AssistantMarkdownCache.parseUncached(text)
    }

    var body: some View {
        Text(rendered)
            .font(.body)
            .lineSpacing(3)
            .textSelection(.enabled)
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
            let paragraphs = AssistantStreamingParagraphs.split(preview)
            VStack(alignment: .leading, spacing: DS.Space.s) {
                if paragraphs.completed.isEmpty {
                    AssistantReplyText(paragraphs.tail, cachesResult: false).equatable()
                } else {
                    VStack(alignment: .leading, spacing: DS.Space.m) {
                        ForEach(Array(paragraphs.completed.enumerated()), id: \.offset) { _, paragraph in
                            AssistantReplyText(paragraph).equatable()
                        }
                        if !paragraphs.tail.isEmpty {
                            AssistantReplyText(paragraphs.tail, cachesResult: false).equatable()
                        }
                    }
                }
                ProgressView().controlSize(.mini)
                    .accessibilityLabel("Writing reply")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("assistant.streaming")
        } else if let status, !status.isEmpty {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(status)
            }
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityIdentifier("assistant.working")
        } else if !hasInFlightActivity {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Working…")
            }
            .font(.caption).foregroundStyle(.secondary)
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

#if BANANA_AI && BANANA_FEATURE_VOICE
private struct SpokenAssistantInput: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let scope: () -> String
    let send: () -> Void
    var choose: ((AssistantOfflineChoice) -> Void)? = nil
    var attach: (() -> Void)? = nil
    var hasAttachments: Bool = false
    @StateObject private var voice = VoiceSession()
    #if os(macOS)
    @StateObject private var dictation = VoiceSession()
    @State private var correctionTracker = InAppDictationCorrectionTracker()
    #endif
    @ObservedObject private var assistant = AssistantStore.shared
    @State private var confirming = false
    @State private var focusReview = false

    var body: some View {
        Group {
            if voice.phase != .idle {
                VoiceControls(voice: voice, conversation: true, start: start)
                    .padding(.horizontal, DS.Space.s)
                    .frame(minHeight: 52)
                    .background(.regularMaterial, in: Capsule())
            } else if isDictatingOnMac {
                macDictationControls
            } else {
                AgentInputField(
                    text: $text,
                    focused: focused,
                    send: send,
                    choose: choose,
                    talk: {
                        focused.wrappedValue = false
                        if AssistantVoiceConsent.shouldShowConfirmation() {
                            confirming = true
                        } else {
                            start()
                        }
                    },
                    dictate: macDictationTrigger,
                    attach: attach,
                    hasAttachments: hasAttachments
                )
                .id(voiceContext)
                .onAppear {
                    guard focusReview else { return }
                    focusReview = false
                    guard !text.isEmpty else { return }
                    focused.wrappedValue = true
                    AccessibilityNotification.Announcement("Review your message. Nothing sent.").post()
                }
                .alert("Talk to Banana?", isPresented: $confirming) {
                    Button("Start") {
                        AssistantVoiceConsent.markConfirmed()
                        start()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("When you pause, Banana sends your words to the selected Assistant, reads the reply aloud and listens again.")
                }
            }
        }
        .onDisappear {
            voice.cancel()
            #if os(macOS)
            correctionTracker.cancel()
            dictation.cancel()
            #endif
        }
        .onChange(of: voiceContext) {
            voice.cancel()
            #if os(macOS)
            correctionTracker.cancel()
            dictation.cancel()
            #endif
        }
        .onChange(of: text) {
            if voice.phase != .idle { voice.cancel() }
            #if os(macOS)
            if dictation.phase == .idle { correctionTracker.textDidChange(to: text) }
            #endif
        }
    }

    private var voiceContext: AssistantVoiceContext {
        AssistantVoiceContext(owner: assistant.historyOwner, conversation: assistant.selected, scope: scope())
    }

    private var isDictatingOnMac: Bool {
        #if os(macOS)
        dictation.phase != .idle
        #else
        false
        #endif
    }

    @ViewBuilder private var macDictationControls: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if !text.isEmpty {
                Text(text).lineLimit(2).truncationMode(.head).privacySensitive()
            }
            VoiceControls(voice: dictation, start: startMacDictation, appendToDraft: true)
                .padding(.horizontal, DS.Space.s)
                .frame(minHeight: 52)
                .background(.regularMaterial, in: Capsule())
        }
        #else
        EmptyView()
        #endif
    }

    private var macDictationTrigger: (() -> Void)? {
        #if os(macOS)
        return {
            focused.wrappedValue = false
            startMacDictation()
        }
        #else
        return nil
        #endif
    }

    private func conversationHints() -> [String] {
        var parts: [String] = []
        if !text.isEmpty { parts.append(text) }
        let context = scope()
        if !context.isEmpty { parts.append(context) }
        for message in assistant.messages.suffix(2) where !message.text.isEmpty {
            parts.append(message.text)
        }
        return VoiceVocabulary.extractContextHints(from: parts.joined(separator: "\n"))
    }

    #if os(macOS)
    private func startMacDictation() {
        correctionTracker.cancel()
        let origin = voiceContext
        let original = text
        dictation.startInserting(hints: conversationHints()) { spoken, placement in
            guard let updated = origin.dictation(spoken, current: voiceContext, original: original, composer: text,
                                                 appendConfirmed: placement == .cursor) else {
                throw VoiceFailure.changed
            }
            text = updated
            guard updated.utf16.elementsEqual(text.utf16) else { throw VoiceSession.UnverifiedEdit() }
            correctionTracker.recordInsertion(updated)
        }
    }
    #endif

    private func start() {
        let owner = assistant.historyOwner, selection = assistant.selected
        let session = assistant.spokenLifetime.session
        let origin = AssistantVoiceContext(owner: owner, conversation: selection, scope: scope())
        voice.start(
            conversation: true,
            hints: conversationHints(),
            onInterrupt: { assistant.interruptSpokenReply(in: session) }
        ) { question, pushDelta in
            guard let revision = assistant.spokenLifetime.current(in: session),
                  owner == assistant.historyOwner, selection == assistant.selected,
                  scope() == origin.scope, text.isEmpty else {
                throw VoiceFailure.changed
            }
            let prompt = question.trimmingCharacters(in: .whitespacesAndNewlines) + origin.scope
            let previous = assistant.messages.last(where: { $0.role == "user" })?.id
            let previousWorkspace = assistant.workspace
            #if BANANA_MODULE_FOOD
            let previousSurface = assistant.surface
            #endif
            let receipt = await assistant.sendSpoken(prompt)
            try Task.checkCancellation()
            guard revision == assistant.spokenRevision else { throw VoiceFailure.changed }
            if receipt.outcome == .review {
                let current = AssistantVoiceContext(owner: assistant.historyOwner, conversation: assistant.selected, scope: scope())
                guard let transcript = origin.review(question, current: current, composer: text) else { throw VoiceFailure.changed }
                text = transcript
                focusReview = true
                throw VoiceSession.ReviewRequired()
            }
            guard receipt.outcome == .accepted, let input = receipt.input else { throw VoiceFailure.answer }
            var preview = SpokenPreview()
            let streamObserver = AssistantStreamingState.shared.$text
                .filter { _ in assistant.previewOrigin?.matches(conversation: selection, input: input) == true }
                .receive(on: DispatchQueue.main)
                .sink { markdown in
                    guard revision == assistant.spokenRevision, owner == assistant.historyOwner, selection == assistant.selected,
                          assistant.busy, assistant.error == nil,
                          (try? AssistantSpokenResult.arrived(input: input, prompt: prompt, previous: previous, messages: assistant.messages)) == true,
                          let delta = preview.delta(markdown) else { return }
                    pushDelta(delta)
                }
            defer { streamObserver.cancel() }
            let updates = assistant.$busy.combineLatest(assistant.$error, assistant.$selected)
                .receive(on: DispatchQueue.main)
                .timeout(.seconds(120), scheduler: DispatchQueue.main)
            for await _ in updates.values {
                try Task.checkCancellation()
                guard revision == assistant.spokenRevision, owner == assistant.historyOwner,
                      selection == assistant.selected, assistant.error == nil else {
                    throw VoiceFailure.answer
                }
                guard !assistant.busy,
                      try AssistantSpokenResult.arrived(input: input, prompt: prompt, previous: previous, messages: assistant.messages) else { continue }
                let reply = try AssistantSpokenResult.resolve(
                    prompt: prompt, previous: previous, messages: assistant.messages,
                    workspace: assistant.workspace, previousWorkspace: previousWorkspace,
                    answer: { response in
                        if response.requiresBodyAccess == true,
                           !ModuleStore.shared.fitnessEligible || !FeatureAccessStore.fitnessAllowed {
                            throw VoiceFailure.answer
                        }
                        if let agenda = response.agenda {
                            return AssistantAgendaReply.description(agenda, locale: .current)
                        }
                        if let card = response.card, response.text.isEmpty { return card.title }
                        guard response.role == "assistant" || response.card != nil else { return nil }
                        guard !response.text.isEmpty else { throw VoiceFailure.answer }
                        if let spoken = response.spokenText, !spoken.isEmpty { return spoken }
                        return SpokenFormatter.plainSpeech(fromMarkdown: response.text)
                    }
                ) {
                    #if BANANA_MODULE_FOOD
                    return assistant.surface?.spokenResult(since: previousSurface,
                        allowed: ModuleStore.shared.fitnessEligible && FeatureAccessStore.fitnessAllowed) { id in
                        WellnessStore.shared.meals.contains { $0.id == id }
                    }
                    #else
                    return nil
                    #endif
                }
                return preview.remaining(reply)
            }
            try Task.checkCancellation()
            throw VoiceFailure.answer
        }
    }
}
#endif

#if BANANA_AI && os(macOS)
private struct MacPanelHeaderButton: View {
    let systemImage: String
    let label: String
    let identifier: String
    let disabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.55) : (hovering ? Color.primary : Color.secondary))
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering && !disabled ? Color.primary.opacity(0.08) : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

private struct MacPanelHeaderMenu: View {
    let disabled: Bool
    let compact: () -> Void
    @State private var hovering = false

    var body: some View {
        PageMenu {
            Button("Shorten chat memory", systemImage: "text.append", action: compact)
                .disabled(disabled)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering ? Color.primary : Color.secondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering ? Color.primary.opacity(0.08) : .clear)
                )
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .help("Conversation options")
        .accessibilityLabel("Conversation options")
        .accessibilityIdentifier("assistant.options")
    }
}
#endif

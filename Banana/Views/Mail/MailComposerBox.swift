#if !BANANA_PUBLIC
import SwiftUI

enum MailComposerBoxStyle: Equatable, Sendable {
    case docked, full
    static let formatBarKey = "mailFormatBarShownInBox"
    static let dockedLines = 4
    static let editorInset: CGFloat = 16
    static let corner: CGFloat = 26
}

extension EnvironmentValues {
    @Entry var mailComposerBox: MailComposerBoxStyle? = nil
}

struct MailComposerBox: View {
    private static let footerSpace = "mailComposerFooter"
    @Environment(\.layoutDirection) private var direction
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    @ObservedObject var navigation: MailNavigation
    var fullHeight: CGFloat?

    @FocusState private var focused: MailComposerModel.Field?
    @State private var linking = false
    @State private var pull: CGFloat = 0
    @State private var asking = false
    @State private var instruction = ""
    @State private var assistantTask: Task<Void, Never>?
    @State private var suggestion: String?
    @State private var suggestionContext: MailComposerModel.AssistantDraftContext?
    @State private var suggestionMeta: (account: String, register: String, inboundPrompt: String)?
    @State private var aiDisplay: MailAIDisplay?
    @State private var aiFeedback: MailAIFeedback?
    @State private var aiForm: MailPickerForm?
    @State private var aiKey: AIKey?
    @State private var aiOvernight: MailConversationID?
    private var thinking: Bool { assistantTask != nil }
    @FocusState private var instructing: Bool
    private var hasComposerFocus: Bool { focused != nil || instructing || linking || model.timePicker != nil }

    private var style: MailComposerBoxStyle { navigation.dock?.mode == .full ? .full : .docked }

    var body: some View {
        VStack(alignment: .leading, spacing: rowSpacing) {
            handle
            VStack(alignment: .leading, spacing: rowSpacing) { fields }
                .frame(minHeight: style == .full ? 0 : nil, maxHeight: style == .full ? .infinity : nil, alignment: .top)
                .clipShape(MailComposerFieldsBounds(clips: style == .full))
            MailDivider(axis: .horizontal)
            footer
        }
        .disabled(model.isResolving)
        .onDisappear {
            assistantTask?.cancel()
            assistantTask = nil
            clearAssistantSuggestion()
            clearAIResult()
        }
        .task(id: currentAIKey) { await showOvernightOutcome() }
        .onChange(of: model.aiPicture, initial: true) { _, picture in
            guard let picture else { return }
            show(picture.run, instruction: nil, answers: nil, overnight: false)
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.bottom, DS.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: style == .full ? fullHeight : nil, alignment: .top)
        .frame(maxHeight: style == .full && fullHeight == nil ? .infinity : nil, alignment: .top)
        .background(MailComposerBox.surface, in: RoundedRectangle(cornerRadius: MailComposerBoxStyle.corner, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MailComposerBoxStyle.corner, style: .continuous)
                .strokeBorder(DS.Palette.separator.opacity(0.6))
        }
        .shadow(color: .black.opacity(0.08), radius: 12, y: -2)
        .offset(y: max(0, pull))
        .environment(\.mailComposerBox, style)
        .mailAttachmentIntake(model.files)
        .background { keys }
        .onKeyPress(.escape) {
            escape()
            return .handled
        }
        .onChange(of: model.focusRequest, initial: true) { _, request in
            if let request { focused = request.field }
        }
        .task(id: model.focusRequest) { await chaseCaret() }
        .onChange(of: hasComposerFocus, initial: true) { _, active in
            model.hasFocus = active
        }
        .onChange(of: focused) { previous, field in
            model.focusLeft(previous, movingTo: field)
            if let field { model.focusLanded(on: field) }
        }
        .onDisappear {
            focused = nil
            instructing = false
            model.hasFocus = false
            #if os(iOS)
            if session.composer == nil { ShellChrome.keyWindow?.endEditing(false) }
            #endif
        }
        .animation(.snappy(duration: 0.25), value: style)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.composer)
    }

    private var rowSpacing: CGFloat { style == .docked ? DS.Space.xs : DS.Space.s }

    @ViewBuilder private var fields: some View {
        if session.isSample {
            MailSampleChip(text: "Sample \u{2014} nothing is really sent")
                .accessibilityIdentifier(MailID.composerSampleNote)
        }
        if model.isForeign, !model.isResolving, let url = model.gmailDraftsURL {
            Link("Continue in Gmail", destination: url)
        }
        if !session.isSample { MailDraftSaveStatus(title: model.syncStatusTitle) }
        MailRecipientsView(model: model, focused: $focused, compact: true).disabled(model.isForeign)
        if model.host == nil {
            MailSubjectRow(model: model, focused: $focused).disabled(model.isForeign)
        }
        MailDivider(axis: .horizontal)
        MailComposerBodyArea(session: session, model: model, focused: $focused,
                             linking: $linking, toolsBelow: false).disabled(model.isForeign)
        if style == .full {
            MailSignatureBlock(model: model).disabled(model.isForeign)
            if let quote = model.quote { MailQuotedBlock(part: quote) }
        }
        if let suggestion, suggestionContext == model.assistantDraftContext {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text("Suggested draft").font(.subheadline.weight(.medium))
                ScrollView { Text(suggestion).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                    .frame(maxHeight: 120)
                HStack {
                    Button("Use draft") {
                        guard session.composer === model, suggestionContext == model.assistantDraftContext else { return }
                        let meta = suggestionMeta
                        model.writeAssistantDraft(suggestion)
                        if let meta,
                           let regen = model.recordAssistantDraftApplied(
                               suggestion,
                               account: meta.account,
                               register: meta.register,
                               inboundPrompt: meta.inboundPrompt
                           ) {
                            session.recordVoiceFeedback(regen)
                        }
                        clearAssistantSuggestion()
                    }
                    Button("Dismiss") { clearAssistantSuggestion() }
                }
                .buttonStyle(.borderless)
            }
        }
        if model.canUndoAssistantDraft || draftFeedback != nil {
            HStack(spacing: DS.Space.s) {
                if model.canUndoAssistantDraft {
                    Button("Undo") { model.undoAssistantDraft() }
                        .buttonStyle(.plain)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier(MailID.composerAssistantUndo)
                }
                Spacer(minLength: 0)
                if let draftFeedback { MailAIFeedbackRow(feedback: draftFeedback, noting: model.aiPicture?.noting == true) }
            }
        }
        if let aiDisplay, let aiFeedback, aiKey == currentAIKey, !aiDisplay.isDraft {
            MailAIOutcomePanel(display: aiDisplay, feedback: aiFeedback, form: $aiForm, writing: thinking,
                               write: writeFromPicker, dismiss: dismissAIResult)
        }
        if model.allowsScheduling { MailSendLaterPanel(model: model) }
    }

    static var surface: Color {
        #if os(iOS)
        Color(uiColor: .systemBackground)
        #else
        Color(nsColor: .textBackgroundColor)
        #endif
    }

    private var handle: some View {
        ZStack(alignment: .trailing) {
            Capsule()
                .fill(Color.secondary.opacity(0.45))
                .frame(width: 36, height: 5)
                .frame(maxWidth: .infinity)
                .frame(height: 22)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 4, coordinateSpace: .global)
                        .onChanged { pull = $0.translation.height }
                        .onEnded { value in
                            pull = 0
                            session.dock(.dragEnded(translation: Double(value.predictedEndTranslation.height)))
                        }
                )
                .accessibilityElement()
                .accessibilityLabel("Resize")
                .accessibilityIdentifier(MailID.composerHandle)
                .accessibilityAction(named: style == .full ? "Make smaller" : "Full height") {
                    session.dock(style == .full ? .collapse : .expand)
                }
                .accessibilityAction(named: "Put away") { session.closeComposer() }
            Button { session.dock(style == .full ? .collapse : .expand) } label: {
                Image(systemName: style == .full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(Color.primary.opacity(DS.Tint.soft), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(style == .full ? "Make smaller" : "Full height")
            .accessibilityIdentifier(MailID.composerExpand)
            .help(style == .full ? "Make smaller" : "Full height")
        }
        .padding(.top, DS.Space.s)
    }

    @ViewBuilder private var footer: some View {
        Group {
            if asking {
                VStack(spacing: DS.Space.xs) {
                    #if os(macOS) && BANANA_AI
                    LocalModelDownloadBanner()
                    #endif
                    assistantLine
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        writingTools
                        Spacer(minLength: DS.Space.s)
                        MailSendSplitButton(session: session, model: model)
                    }
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        HStack(spacing: 0) { writingTools; Spacer(minLength: 0) }
                        HStack(spacing: 0) {
                            Spacer(minLength: 0)
                            MailSendSplitButton(session: session, model: model)
                        }
                    }
                }
            }
        }
        .coordinateSpace(name: Self.footerSpace)
        .foregroundStyle(.secondary)
    }

    private var writingTools: some View {
        HStack(spacing: 0) { toolButtons }
            #if os(iOS)
            .background(.quaternary, in: Capsule())
            #endif
    }

    @ViewBuilder private var toolButtons: some View {
        MailComposerTools(files: model.files, chords: model.chords, format: model.format, isReadOnly: model.isForeign).disabled(model.isForeign)
        if MailDraftAssistant.isAvailable {
            Button {
                asking = true
                instructing = true
            } label: {
                GeometryReader { proxy in
                    let x = proxy.size.width / 2
                    let bounds = proxy.bounds(of: .named(Self.footerSpace))
                    BananaAIIcon(placement: .bottomEdge(controlX: x, contentBounds: bounds, in: direction))
                        .position(x: x, y: proxy.size.height / 2)
                }
                .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(model.isForeign)
            .accessibilityLabel("Write with Banana")
            .accessibilityIdentifier(MailID.composerAssistant)
        }
    }

    private var canDraftReplyWithoutInstructions: Bool {
        (model.replyStyle == .reply || model.replyStyle == .replyAll) && model.rich.characters.isEmpty
    }

    private var assistantLine: some View {
        HStack(spacing: DS.Space.s) {
            BananaAIIcon(placement: thinking ? .bottomLeading : .leading)
            TextField(canDraftReplyWithoutInstructions ? "Optional reply instructions" : "Say yes, Friday instead", text: $instruction)
                .textFieldStyle(.plain)
                .foregroundStyle(.primary)
                .focused($instructing)
                .submitLabel(.go)
                .onSubmit(runAssistant)
                .accessibilityIdentifier(MailID.composerAssistantField)
            if thinking {
                HStack(spacing: DS.Space.xs) {
                    ProgressView().controlSize(.small)
                    Button {
                        assistantTask?.cancel()
                        assistantTask = nil
                    } label: {
                        Image(systemName: "stop.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop")
                }
            } else {
                Button(action: runAssistant) {
                    if canDraftReplyWithoutInstructions {
                        Text("Draft reply")
                    } else {
                        Image(systemName: "return")
                    }
                }
                    .buttonStyle(.plain)
                    .disabled(!canDraftReplyWithoutInstructions && instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel(canDraftReplyWithoutInstructions ? "Draft reply" : "Write it")
            }
            Button {
                assistantTask?.cancel()
                assistantTask = nil
                asking = false
                instruction = ""
                clearAssistantSuggestion()
                focused = .body
            } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
        }
        .padding(.horizontal, DS.Space.m)
        .frame(minHeight: DS.Mail.header)
        .background(Color.primary.opacity(DS.Tint.soft), in: Capsule())
        .padding(.vertical, DS.Space.xs)
    }

    private func runAssistant() {
        let words = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty || canDraftReplyWithoutInstructions, !thinking, model.isReady, !model.isForeign else { return }
        clearAIResult()
        startAssistant(task: words.isEmpty ? "Draft a reply to the selected message." : words,
                       instruction: words.isEmpty ? nil : words, answers: nil, fieldWords: words)
    }

    private func writeFromPicker() {
        guard let form = aiForm, form.canWrite, !thinking, model.isReady, !model.isForeign else { return }
        startAssistant(task: form.instruction(), instruction: aiFeedback?.instruction, answers: form.summary(), fieldWords: nil)
    }

    private func startAssistant(task: String, instruction shown: String?, answers: String?, fieldWords: String?) {
        let context = model.assistantDraftContext
        let original = model.rich
        let body = model.body
        clearAssistantSuggestion()
        assistantTask = Task { @MainActor in
            defer { if !Task.isCancelled { assistantTask = nil } }
            do {
                let run = try await MailDraftAssistant.replyRun(instruction: task, context: context, body: body,
                                                                source: session.source.liveMailSource)
                guard !Task.isCancelled, session.composer === model else { return }
                guard model.assistantDraftContext == context, !model.isForeign, !model.isResolving else {
                    session.showToast(MailToast(text: "Draft changed. Try again.", action: nil, lasts: nil))
                    return
                }
                if let fieldWords, instruction.trimmingCharacters(in: .whitespacesAndNewlines) != fieldWords { return }
                if let done = aiOvernight { clearStoredOvernight(done) }
                show(run, instruction: shown, answers: answers, overnight: false)
                if case .draft(let text) = run.outcome {
                    let account = context.conversation?.account ?? context.sender?.account ?? ""
                    let register = run.voiceRegister ?? MailVoiceRegister.external.rawValue
                    let quoted = context.quote.flatMap(\.text).map { MailPlainText.string($0) } ?? ""
                    let inboundPrompt = MailVoiceFeedbackClassifier.boundedInboundPrompt(instruction: shown, quotedEmail: quoted)
                    if model.rich == original {
                        model.writeAssistantDraft(text)
                        if let regen = model.recordAssistantDraftApplied(
                            text,
                            account: account,
                            register: register,
                            inboundPrompt: inboundPrompt
                        ) {
                            session.recordVoiceFeedback(regen)
                        }
                    } else {
                        suggestionContext = context
                        suggestion = text
                        suggestionMeta = (account, register, inboundPrompt)
                    }
                }
                asking = false
                instruction = ""
            } catch {
                guard !Task.isCancelled, session.composer === model else { return }
                guard model.assistantDraftContext == context else { return }
                if let fieldWords, instruction.trimmingCharacters(in: .whitespacesAndNewlines) != fieldWords { return }
                let message: String
                if let issue = error as? MailDraftAssistant.NeedsInput {
                    message = issue.message
                } else if error is MailDraftPrompt.UnverifiedLink {
                    message = "Add the link or email address to your instructions and try again."
                } else {
                    message = "Banana couldn’t write that"
                }
                session.showToast(MailToast(text: message, action: nil, lasts: nil))
            }
        }
    }

    struct AIKey: Equatable {
        var conversation: MailConversationID?
        var selected: MailMessageID?
    }

    private var currentAIKey: AIKey {
        let context = model.assistantDraftContext
        return AIKey(conversation: context.conversation, selected: context.selectedMessageID)
    }

    private var draftFeedback: MailAIFeedback? {
        guard let aiDisplay, aiDisplay.isDraft, aiKey == currentAIKey else { return nil }
        return aiFeedback
    }

    private func show(_ run: MailAIRun, instruction: String?, answers: String?, overnight: Bool) {
        let display = MailAIDisplay(run.outcome)
        aiDisplay = display
        aiFeedback = MailAIFeedback(run: run, instruction: instruction, answers: answers, overnight: overnight)
        if case .picker(let picker) = display { aiForm = MailPickerForm(picker) } else { aiForm = nil }
        aiKey = currentAIKey
    }

    private func clearAIResult() {
        aiDisplay = nil
        aiFeedback = nil
        aiForm = nil
        aiKey = nil
        aiOvernight = nil
    }

    private func dismissAIResult() {
        if let done = aiOvernight { clearStoredOvernight(done) }
        clearAIResult()
    }

    private func clearStoredOvernight(_ conversation: MailConversationID) {
        aiOvernight = nil
        guard let source = session.source.liveMailSource else { return }
        Task { await source.clearOvernightOutcome(for: conversation) }
    }

    private func showOvernightOutcome() async {
        let context = model.assistantDraftContext
        guard aiDisplay == nil, !thinking, let source = session.source.liveMailSource,
              let conversation = context.conversation,
              let found = await source.overnightOutcome(for: conversation),
              let stored = MailAIStoredOutcome.decode(found.payload), let run = stored.run,
              found.anchor.message == stored.anchor, !Task.isCancelled,
              model.assistantDraftContext == context, aiDisplay == nil else { return }
        if stored.kind == .draft {
            guard context.draftID == MailOvernightDrafts.draftID(for: conversation, anchor: found.anchor) else { return }
        } else {
            guard context.selectedMessageID == found.anchor else { return }
        }
        show(run, instruction: nil, answers: nil, overnight: true)
        aiOvernight = conversation
        if case .draft(let text) = run.outcome {
            let account = context.conversation?.account ?? context.sender?.account ?? ""
            let register = run.voiceRegister ?? MailVoiceRegister.external.rawValue
            let quoted = context.quote.flatMap(\.text).map { MailPlainText.string($0) } ?? ""
            let inboundPrompt = MailVoiceFeedbackClassifier.boundedInboundPrompt(instruction: nil, quotedEmail: quoted)
            model.registerOvernightAssistantDraft(
                text,
                account: account,
                register: register,
                inboundPrompt: inboundPrompt
            )
        }
    }

    private func clearAssistantSuggestion() {
        suggestion = nil
        suggestionContext = nil
        suggestionMeta = nil
    }

    private var keys: some View {
        Group {
            Button("", action: escape).keyboardShortcut(.cancelAction)
            Button("") { session.discardComposer() }.composerShortcut(",", [.command, .shift])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func escape() {
        if asking {
            asking = false
            focused = .body
        } else if linking {
            linking = false
            focused = .body
        } else if model.timePicker != nil {
            model.toggleTimePicker()
            focused = .body
        } else {
            session.closeComposer()
        }
    }

    private func chaseCaret() async {
        guard let request = model.focusRequest else { return }
        await MailCaretChase.run(
            isWanted: { !Task.isCancelled && model.isAsking(for: request) },
            isThere: { focused == request.field },
            ask: { focused = request.field },
            landed: { model.focusLanded(on: request.field) })
    }
}

private struct MailComposerFieldsBounds: Shape {
    var clips: Bool

    func path(in rect: CGRect) -> Path {
        Path(clips ? rect : rect.insetBy(dx: -4096, dy: -4096))
    }
}

struct MailSendSplitButton: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    @ObservedObject private var navigation: MailNavigation
    let sendIdentifier: String
    let laterIdentifier: String
    let beforeLater: (() -> Void)?

    init(session: MailSession, model: MailComposerModel, sendIdentifier: String = MailID.send,
         laterIdentifier: String = MailID.composerSendLater, beforeLater: (() -> Void)? = nil) {
        self.session = session
        _model = ObservedObject(wrappedValue: model)
        _navigation = ObservedObject(wrappedValue: session.navigation)
        self.sendIdentifier = sendIdentifier
        self.laterIdentifier = laterIdentifier
        self.beforeLater = beforeLater
    }

    private var canChooseArchive: Bool {
        guard model.schedule == nil, let host = model.host else { return false }
        return session.canPerform(.sendAndDone, on: host)
    }

    private var archives: Bool { canChooseArchive && navigation.archiveOnSend }

    private var sendTitle: String {
        if model.schedule != nil { return MailScheduleCopy.schedule }
        return archives ? "Send and archive" : "Send"
    }

    private func schedule() {
        beforeLater?()
        model.toggleTimePicker()
    }

    var body: some View {
        HStack(spacing: 0) {
            Button { session.sendComposer() } label: {
                HStack(spacing: DS.Space.xs) {
                    Text(model.schedule == nil ? "Send" : MailScheduleCopy.schedule)
                        .font(.body.weight(.semibold))
                    if archives {
                        Image(systemName: "archivebox")
                            .font(.body.weight(.medium))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, DS.Space.l)
                .padding(.trailing, canChooseArchive || model.allowsScheduling ? DS.Space.m : DS.Space.l)
                .frame(minHeight: DS.Mail.header)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .composerShortcut(.return, .command)
            .accessibilityLabel(Text(sendTitle))
            .accessibilityIdentifier(sendIdentifier)
            .help("\(sendTitle) (⌘Return)")
            if canChooseArchive || model.allowsScheduling {
                Rectangle().fill(.white.opacity(0.6)).frame(width: 1, height: 22)
                if canChooseArchive {
                    Menu {
                        Picker("Default reply action", selection: Binding(
                            get: { navigation.archiveOnSend },
                            set: { navigation.setArchiveOnSend($0) }
                        )) {
                            Text("Send").tag(false)
                            Text("Send and archive").tag(true)
                        }
                        .pickerStyle(.inline)
                        if model.allowsScheduling {
                            Divider()
                            Button(action: schedule) { Label(MailScheduleCopy.sendLater, systemImage: "clock") }
                                .accessibilityIdentifier(laterIdentifier)
                        }
                    } label: { chevron }
                    .menuOrder(.fixed)
                    .menuIndicator(.hidden)
                    .buttonStyle(.plain)
                    .accessibilityLabel("Send options")
                    .accessibilityValue(Text(sendTitle))
                    .accessibilityIdentifier(sendIdentifier + ".options")
                } else {
                    Button(action: schedule) { chevron }
                        .buttonStyle(.plain)
                        .accessibilityLabel(MailScheduleCopy.sendLater)
                        .accessibilityIdentifier(laterIdentifier)
                }
            }
        }
        .foregroundStyle(.white)
        .background(DS.Palette.accent, in: Capsule())
        .background {
            if canChooseArchive {
                Button("") { session.sendComposer(thenDone: true) }
                    .composerShortcut(.return, [.command, .shift])
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            if model.allowsScheduling {
                Button("", action: schedule)
                    .composerShortcut("l", [.command, .shift])
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
        .fixedSize()
        .disabled(!model.isReady)
        .opacity(model.isReady ? 1 : 0.5)
    }

    private var chevron: some View {
        Image(systemName: "chevron.down")
            .font(.footnote.weight(.bold))
            .frame(minWidth: DS.Row.minHeight, minHeight: DS.Mail.header)
            .contentShape(Rectangle())
    }
}

struct MailComposerFoldedField: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    var height: CGFloat = 52

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Button { session.dock(.resume) } label: {
                Text(line)
                    .foregroundStyle(MailPlainText.isBlank(model.body) ? .secondary : .primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Draft: \(line)")
            .accessibilityHint("Resumes writing")
            .accessibilityIdentifier(MailID.composerFolded)
            MailSendSplitButton(session: session, model: model, sendIdentifier: MailID.composerFoldedSend,
                                laterIdentifier: MailID.composerFoldedSendLater,
                                beforeLater: { session.dock(.resume) })
        }
        .padding(.leading, DS.Space.l)
        .padding(.trailing, DS.Space.xs + 2)
        .frame(maxWidth: .infinity, minHeight: height)
        .background(MailComposerBox.surface, in: Capsule())
        .overlay { Capsule().strokeBorder(DS.Palette.separator) }
        .gesture(DragGesture(minimumDistance: 12).onEnded { value in
            session.dock(.dragEnded(translation: Double(value.predictedEndTranslation.height)))
        })
    }

    private var line: String {
        let first = MailPlainText.firstLine(model.body)
        return MailPlainText.isBlank(first) ? model.title : first
    }
}

struct MailDiscardDraftItem: View {
    let session: MailSession
    @ObservedObject private var commands: MailCommandState

    init(session: MailSession) {
        self.session = session
        _commands = ObservedObject(wrappedValue: session.commands)
    }

    var body: some View {
        let state = commands.snapshot
        if state.hasComposer || state.draft != nil {
            Button(role: .destructive) {
                if state.hasComposer { session.discardComposer() }
                else if let draft = state.draft { session.discardKept(draft) }
            } label: { Label("Discard draft", systemImage: "trash") }
                .accessibilityIdentifier(MailID.discardDraft)
        }
    }
}

#endif

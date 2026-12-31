#if !BANANA_PUBLIC
import Combine
import Foundation

@MainActor
final class MailComposerAssistantCoordinator: ObservableObject {
    typealias ReplyRunner = (_ instruction: String, _ context: MailComposerModel.AssistantDraftContext,
                             _ body: String, _ source: MailLiveSource?) async throws -> MailAIRun
    typealias OvernightOutcomeFetcher = (_ conversation: MailConversationID) async -> (anchor: MailMessageID, payload: Data)?

    struct AIKey: Equatable {
        var conversation: MailConversationID?
        var selected: MailMessageID?
        var draft: MailDraftID?
        var editToken: String?
        var receivedOvernight: Bool?
        var version: UUID
    }

    struct SuggestionMeta: Equatable {
        var account: String
        var register: String
        var inboundPrompt: String
    }

    @Published var asking = false
    @Published var instruction = ""
    @Published private(set) var thinking = false
    @Published private(set) var suggestion: String?
    @Published private(set) var suggestionContext: MailComposerModel.AssistantDraftContext?
    @Published var aiDisplay: MailAIDisplay?
    @Published var aiFeedback: MailAIFeedback?
    @Published var aiForm: MailPickerForm?
    @Published private(set) var aiKey: AIKey?
    @Published private(set) var aiOvernight: MailConversationID?

    private var assistantTask: Task<Void, Never>?
    private var suggestionMeta: SuggestionMeta?
    private var dismissedOvernight = false
    private var overnightReview: MailComposerModel.AssistantReview?
    private var overnightRecord: MailOvernightRecord?
    private(set) var presentationID = UUID()
    private var reportedPresentation = false

    func currentKey(for model: MailComposerModel) -> AIKey {
        let context = model.assistantDraftContext
        return AIKey(conversation: context.conversation, selected: context.selectedMessageID, draft: context.draftID,
                     editToken: context.editToken, receivedOvernight: context.receivedOvernight, version: model.openedVersion)
    }

    func isCurrent(for model: MailComposerModel) -> Bool {
        aiKey == currentKey(for: model) && (overnightReview == nil || overnightReview == model.assistantReview)
    }

    func discardOvernight(session: MailSession, model: MailComposerModel) {
        guard session.composer === model, isCurrent(for: model), aiOvernight != nil, overnightReview != nil,
              case .draft(let text) = aiDisplay, model.matchesOvernightReply(text) else { return }
        session.discardComposer()
    }

    func canDraftReplyWithoutInstructions(for model: MailComposerModel) -> Bool {
        (model.replyStyle == .reply || model.replyStyle == .replyAll) && model.rich.characters.isEmpty
    }

    func beginAsking() {
        asking = true
    }

    func closeAsking() {
        stopAssistant()
        asking = false
        instruction = ""
        clearAssistantSuggestion()
    }

    func stopAssistant() {
        assistantTask?.cancel()
        assistantTask = nil
        thinking = false
    }

    func tearDown() {
        stopAssistant()
        clearAssistantSuggestion()
        clearAIResult()
        dismissedOvernight = false
    }

    func applyPicture(_ picture: MailAIPicture?, for model: MailComposerModel) {
        guard let picture else { return }
        show(picture.run, instruction: nil, answers: nil, overnight: false, for: model)
    }

    func show(_ run: MailAIRun, instruction: String?, answers: String?, overnight: Bool, for model: MailComposerModel) {
        presentationID = UUID()
        reportedPresentation = false
        let display = MailAIDisplay(run.outcome)
        aiDisplay = display
        aiFeedback = MailAIFeedback(run: run, instruction: instruction, answers: answers, overnight: overnight)
        if case .picker(let picker) = display { aiForm = MailPickerForm(picker) } else { aiForm = nil }
        overnightReview = overnight ? model.assistantReview : nil
        aiKey = currentKey(for: model)
    }

    func reportPresentation(for model: MailComposerModel) {
        guard !reportedPresentation, isCurrent(for: model), let feedback = aiFeedback else { return }
        reportedPresentation = true
        PerformanceTelemetry.shared.feature(.mailComposer, outcome: feedback.run.outcome.presentation(overnight: feedback.overnight))
    }

    func clearAIResult() {
        overnightRecord = nil
        aiDisplay = nil
        aiFeedback = nil
        aiForm = nil
        overnightReview = nil
        aiKey = nil
        aiOvernight = nil
    }

    func dismissAIResult(session: MailSession) {
        if aiDisplay != nil {
            PerformanceTelemetry.shared.feature(.mailComposer, outcome: aiOvernight != nil ? "overnightDismissed" : "dismissed")
        }
        stopAssistant()
        if let record = overnightRecord, let source = session.source.liveMailSource {
            Task {
                do {
                    _ = try await source.clearOvernightOutcome(matching: record)
                } catch {
                    session.showToast(MailToast(text: "Couldn’t dismiss this overnight reply.", action: nil))
                }
            }
        }
        dismissedOvernight = true
        clearAIResult()
    }

    func clearAssistantSuggestion() {
        suggestion = nil
        suggestionContext = nil
        suggestionMeta = nil
    }

    func applySuggestion(session: MailSession, model: MailComposerModel) {
        guard let suggestion, session.composer === model, suggestionContext == model.assistantDraftContext else { return }
        let meta = suggestionMeta
        model.writeAssistantDraft(suggestion)
        PerformanceTelemetry.shared.feature(.mailComposer, outcome: "applied")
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

    func runAssistant(session: MailSession, model: MailComposerModel, reply: @escaping ReplyRunner) {
        let words = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty || canDraftReplyWithoutInstructions(for: model),
              !thinking, model.isReady, !model.isEditingDisabled else { return }
        clearAIResult()
        startAssistant(
            task: words.isEmpty ? "Draft a reply to the selected message." : words,
            instruction: words.isEmpty ? nil : words,
            answers: nil,
            fieldWords: words,
            session: session,
            model: model,
            reply: reply
        )
    }

    func writeFromPicker(session: MailSession, model: MailComposerModel, reply: @escaping ReplyRunner) {
        guard session.composer === model, isCurrent(for: model), let form = aiForm, form.canWrite,
              !thinking, model.isReady, !model.isEditingDisabled else { return }
        if aiOvernight != nil {
            PerformanceTelemetry.shared.feature(.mailComposer, outcome: "overnightAnswered")
        }
        startAssistant(
            task: form.instruction(),
            instruction: aiFeedback?.instruction,
            answers: form.summary(),
            fieldWords: nil,
            session: session,
            model: model,
            reply: reply
        )
    }

    func waitForAssistant() async {
        await assistantTask?.value
    }

    func showOvernightOutcome(
        session: MailSession,
        model: MailComposerModel,
        fetchOvernightOutcome: OvernightOutcomeFetcher? = nil,
        reply: ReplyRunner? = nil
    ) async {
        let context = model.assistantDraftContext
        if let aiKey, aiKey != currentKey(for: model) { clearAIResult() }
        guard session.composer === model, model.isReady, !model.isEditingDisabled, !model.isResolving,
              aiDisplay == nil, !thinking, !dismissedOvernight, context.receivedOvernight == nil else { return }
        if let pending = session.navigation.pendingOvernightAnswer,
           let reply,
           pending.conversation == context.conversation,
           pending.anchor == context.selectedMessageID {
            session.navigation.pendingOvernightAnswer = nil
            overnightRecord = pending.record
            show(pending.run, instruction: nil, answers: nil, overnight: true, for: model)
            aiOvernight = pending.conversation
            PerformanceTelemetry.shared.feature(.mailComposer, outcome: "overnightAnswered")
            startAssistant(
                task: pending.task,
                instruction: nil,
                answers: pending.answersSummary,
                fieldWords: nil,
                session: session,
                model: model,
                reply: reply
            )
            return
        }
        let review = model.assistantReview
        if let conversation = context.conversation {
            let live = session.source.liveMailSource
            let scope = live?.draftContext
            guard live == nil || scope != nil else { return }
            let found: (anchor: MailMessageID, payload: Data)?
            if let fetchOvernightOutcome {
                found = await fetchOvernightOutcome(conversation)
            } else if let source = session.source.liveMailSource {
                found = await source.overnightOutcome(for: conversation)
            } else {
                found = nil
            }
            if let found,
               let stored = MailAIStoredOutcome.decode(found.payload), let run = stored.run,
               found.anchor.message == stored.anchor, !Task.isCancelled, !thinking, !dismissedOvernight,
               session.composer === model, model.assistantReview == review, !model.isEditingDisabled,
               !model.isResolving, aiDisplay == nil, found.anchor.account == conversation.account {
                let matches: Bool
                if stored.kind == .draft {
                    matches = context.selectedMessageID == found.anchor && model.matchesOvernightReply(stored.text) &&
                        context.draftID == MailOvernightDrafts.draftID(for: conversation, anchor: found.anchor)
                } else {
                    matches = context.selectedMessageID == found.anchor && (stored.kind != .questions || model.canShowOvernightQuestion)
                }
                if matches {
                    if let live, let scope {
                        let record = MailOvernightRecord(scope: scope, conversation: conversation, anchor: found.anchor,
                                                         payload: found.payload)
                        if stored.kind == .questions || stored.kind == .note {
                            guard (try? await live.isCurrentOvernightReview(record)) == true else { return }
                        }
                        guard !Task.isCancelled, !thinking, !dismissedOvernight, aiDisplay == nil,
                              session.composer === model, model.assistantReview == review, !model.isEditingDisabled,
                              !model.isResolving, live.draftContext == scope else { return }
                        overnightRecord = record
                    }
                    show(run, instruction: nil, answers: nil, overnight: true, for: model)
                    aiOvernight = conversation
                    if case .draft(let text) = run.outcome {
                        registerOvernightDraft(text, run: run, context: context, model: model)
                    }
                    return
                }
            }
        }
    }

    private func registerOvernightDraft(
        _ text: String,
        run: MailAIRun,
        context: MailComposerModel.AssistantDraftContext,
        model: MailComposerModel
    ) {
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

    private func staleReview(session: MailSession, model: MailComposerModel) {
        guard !Task.isCancelled, session.composer === model else { return }
        clearAIResult()
        session.source.liveMailSource?.overnightReviewChanges.send(nil)
        session.showToast(MailToast(text: "The conversation changed. Review the latest message.", action: nil))
    }

    private func startAssistant(
        task: String,
        instruction shown: String?,
        answers: String?,
        fieldWords: String?,
        session: MailSession,
        model: MailComposerModel,
        reply: @escaping ReplyRunner
    ) {
        let context = model.assistantDraftContext
        let version = model.openedVersion
        let original = model.rich
        let reviewed = overnightReview
        let record = overnightRecord
        let body = model.body
        clearAssistantSuggestion()
        thinking = true
        assistantTask = Task { @MainActor [weak self] in
            defer {
                if let self, !Task.isCancelled {
                    self.assistantTask = nil
                    self.thinking = false
                }
            }
            do {
                let live = session.source.liveMailSource
                if let record, let live, try await live.isCurrentOvernightReview(record) == false {
                    self?.staleReview(session: session, model: model)
                    return
                }
                guard !Task.isCancelled, session.composer === model, reviewed == nil || model.assistantReview == reviewed else { return }
                let run = try await reply(task, context, body, live)
                if let record, let live, try await live.isCurrentOvernightReview(record) == false {
                    self?.staleReview(session: session, model: model)
                    return
                }
                guard let self, !Task.isCancelled, session.composer === model else { return }
                guard model.openedVersion == version, model.assistantDraftContext == context, !model.isEditingDisabled, !model.isResolving else {
                    session.showToast(MailToast(text: "Draft changed. Try again.", action: nil, lasts: nil))
                    return
                }
                if let fieldWords, self.instruction.trimmingCharacters(in: .whitespacesAndNewlines) != fieldWords { return }
                if let reviewed, model.assistantReview != reviewed {
                    session.showToast(MailToast(text: "Draft changed. Try again.", action: nil, lasts: nil))
                    return
                }
                let keepReview = self.aiOvernight != nil && !MailAIDisplay(run.outcome).isDraft
                if !keepReview {
                    self.aiOvernight = nil
                    self.overnightRecord = nil
                }
                self.show(run, instruction: shown, answers: answers, overnight: keepReview, for: model)
                if case .draft(let text) = run.outcome {
                    let account = context.conversation?.account ?? context.sender?.account ?? ""
                    let register = run.voiceRegister ?? MailVoiceRegister.external.rawValue
                    let quoted = context.quote.flatMap(\.text).map { MailPlainText.string($0) } ?? ""
                    let inboundPrompt = MailVoiceFeedbackClassifier.boundedInboundPrompt(instruction: shown, quotedEmail: quoted)
                    if model.rich == original {
                        model.writeAssistantDraft(text)
                        PerformanceTelemetry.shared.feature(.mailComposer, outcome: "applied")
                        if let regen = model.recordAssistantDraftApplied(
                            text,
                            account: account,
                            register: register,
                            inboundPrompt: inboundPrompt
                        ) {
                            session.recordVoiceFeedback(regen)
                        }
                    } else {
                        self.suggestionContext = context
                        self.suggestion = text
                        PerformanceTelemetry.shared.feature(.mailComposer, outcome: "suggested")
                        self.suggestionMeta = SuggestionMeta(account: account, register: register, inboundPrompt: inboundPrompt)
                    }
                }
                self.asking = false
                self.instruction = ""
            } catch {
                guard let self, !Task.isCancelled, session.composer === model else { return }
                guard model.assistantDraftContext == context else { return }
                if let fieldWords, self.instruction.trimmingCharacters(in: .whitespacesAndNewlines) != fieldWords { return }
                let message: String
                if let issue = error as? MailDraftWorkflow.NeedsInput {
                    message = issue.message
                } else if let issue = error as? MailAIFailure {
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
}
#endif

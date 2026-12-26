#if !BANANA_PUBLIC
import SwiftUI

enum MailComposerAssistantRunner {
    @MainActor
    static func reply(
        instruction: String,
        context: MailComposerModel.AssistantDraftContext,
        body: String,
        source: MailLiveSource?
    ) async throws -> MailAIRun {
        try await MailDraftAssistant.replyRun(
            instruction: instruction,
            context: context,
            body: body,
            source: source
        )
    }
}

struct MailComposerAIOutcomeSection: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    @ObservedObject var assistant: MailComposerAssistantCoordinator

    var body: some View {
        if let suggestion = assistant.suggestion, assistant.suggestionContext == model.assistantDraftContext {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text("Suggested draft").font(.subheadline.weight(.medium))
                ScrollView { Text(suggestion).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                    .frame(maxHeight: 120)
                HStack {
                    Button("Use draft") { assistant.applySuggestion(session: session, model: model) }
                    Button("Dismiss") { assistant.clearAssistantSuggestion() }
                }
                .buttonStyle(.borderless)
            }
        }
        if let display = assistant.aiDisplay, let feedback = assistant.aiFeedback, assistant.isCurrent(for: model) {
            MailAIOutcomePanel(
                display: display,
                feedback: feedback,
                form: $assistant.aiForm,
                writing: assistant.thinking,
                noting: model.aiPicture?.noting == true,
                canUndo: model.canUndoAssistantDraft,
                write: { assistant.writeFromPicker(session: session, model: model, reply: MailComposerAssistantRunner.reply) },
                dismiss: { assistant.dismissAIResult(session: session) },
                undo: {
                    guard session.composer === model, assistant.isCurrent(for: model) else { return }
                    model.undoAssistantDraft()
                },
                discard: { assistant.discardOvernight(session: session, model: model) }
            )
        } else if model.showsReceivedOvernightDraft {
            MailDraftProvenance(overnight: true)
                .onAppear { PerformanceTelemetry.shared.feature(.mailComposer, outcome: "overnightDraftShown") }
        } else if model.canUndoAssistantDraft {
            HStack(spacing: DS.Space.s) {
                Button("Undo") { model.undoAssistantDraft() }
                    .buttonStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(MailID.composerAssistantUndo)
                Spacer(minLength: 0)
            }
        }
    }
}

struct MailComposerAssistantBar: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    @ObservedObject var assistant: MailComposerAssistantCoordinator
    var instructing: FocusState<Bool>.Binding
    let onClose: () -> Void

    private var canDraftReplyWithoutInstructions: Bool {
        assistant.canDraftReplyWithoutInstructions(for: model)
    }

    var body: some View {
        VStack(spacing: DS.Space.xs) {
            #if os(macOS) && BANANA_AI
            LocalModelDownloadBanner()
            #endif
            HStack(spacing: DS.Space.s) {
                BananaAIIcon(placement: assistant.thinking ? .bottomLeading : .leading)
                TextField(canDraftReplyWithoutInstructions ? "Optional reply instructions" : "Say yes, Friday instead",
                          text: $assistant.instruction)
                    .textFieldStyle(.plain)
                    .foregroundStyle(.primary)
                    .focused(instructing)
                    .submitLabel(.go)
                    .onSubmit(run)
                    .accessibilityIdentifier(MailID.composerAssistantField)
                if assistant.thinking {
                    HStack(spacing: DS.Space.xs) {
                        ProgressView().controlSize(.small)
                        Button { assistant.stopAssistant() } label: {
                            Image(systemName: "stop.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Stop")
                    }
                } else {
                    Button(action: run) {
                        if canDraftReplyWithoutInstructions {
                            Text("Draft reply")
                        } else {
                            Image(systemName: "return")
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!canDraftReplyWithoutInstructions
                              && assistant.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel(canDraftReplyWithoutInstructions ? "Draft reply" : "Write it")
                }
                Button {
                    assistant.closeAsking()
                    onClose()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, DS.Space.m)
            .frame(minHeight: DS.Mail.header)
            .background(Color.primary.opacity(DS.Tint.soft), in: Capsule())
            .padding(.vertical, DS.Space.xs)
        }
    }

    private func run() {
        assistant.runAssistant(session: session, model: model, reply: MailComposerAssistantRunner.reply)
    }
}

private struct MailComposerAssistantLifecycle: ViewModifier {
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    @ObservedObject var assistant: MailComposerAssistantCoordinator

    func body(content: Content) -> some View {
        content
            .onDisappear { assistant.tearDown() }
            .task(id: assistant.currentKey(for: model)) {
                await assistant.showOvernightOutcome(session: session, model: model)
            }
            .onChange(of: model.aiPicture, initial: true) { _, picture in
                assistant.applyPicture(picture, for: model)
            }
    }
}

extension View {
    func mailComposerAssistant(
        session: MailSession,
        model: MailComposerModel,
        assistant: MailComposerAssistantCoordinator
    ) -> some View {
        modifier(MailComposerAssistantLifecycle(session: session, model: model, assistant: assistant))
    }
}
#endif

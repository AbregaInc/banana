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
            .onScrollVisibilityChange(threshold: 0.1) { visible in
                if visible { assistant.reportPresentation(for: model) }
            }
            .id(assistant.presentationID)
        } else if model.showsReceivedOvernightDraft {
            MailDraftProvenance(overnight: true)
                .onAppear { PerformanceTelemetry.shared.feature(.mailComposer, outcome: "overnightDraftShown") }
        } else if model.canUndoAssistantDraft {
            HStack(spacing: DS.Space.s) {
                Button("Undo") { model.undoAssistantDraft() }
                    .buttonStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(DS.Palette.quietText)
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
    @Environment(\.dynamicTypeSize) private var typeSize

    private var canDraftReplyWithoutInstructions: Bool {
        assistant.canDraftReplyWithoutInstructions(for: model)
    }

    var body: some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 0))
            : AnyLayout(HStackLayout(spacing: DS.Space.xs))
        VStack(spacing: DS.Space.xs) {
            #if os(macOS) && BANANA_AI
            LocalModelDownloadBanner()
            #endif
            layout {
                HStack(spacing: DS.Space.s) {
                    MailComposerGlyph(artwork: .banana(assistant.thinking ? .bottomLeading : .leading))
                    TextField("Instructions", text: $assistant.instruction)
                        .textFieldStyle(.plain)
                        .foregroundStyle(.primary)
                        .focused(instructing)
                        .submitLabel(.go)
                        .onSubmit(run)
                        .frame(minHeight: DS.Mail.controlTarget)
                        .accessibilityLabel(canDraftReplyWithoutInstructions ? "Optional reply instructions" : "Draft instructions")
                        .accessibilityIdentifier(MailID.composerAssistantField)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 0) {
                    if assistant.thinking {
                        ProgressView().controlSize(.small)
                        Button { assistant.stopAssistant() } label: {
                            MailComposerGlyph(artwork: .symbol("stop.circle.fill")).mailSymbolTarget()
                        }
                        .accessibilityLabel("Stop")
                    } else {
                        Button(action: run) {
                            if canDraftReplyWithoutInstructions {
                                Text("Draft reply").font(.callout.weight(.medium))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(minWidth: DS.Mail.controlTarget, minHeight: DS.Mail.controlTarget)
                                    .contentShape(Rectangle())
                            } else {
                                MailComposerGlyph(artwork: .symbol("return")).mailSymbolTarget()
                            }
                        }
                        .disabled(!canDraftReplyWithoutInstructions
                                  && assistant.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityLabel(canDraftReplyWithoutInstructions ? "Draft reply" : "Write it")
                    }
                    Button {
                        assistant.closeAsking()
                        onClose()
                    } label: {
                        MailComposerGlyph(artwork: .symbol("xmark"))
                            .foregroundStyle(DS.Palette.quietText)
                            .mailSymbolTarget()
                    }
                    .accessibilityLabel("Close")
                }
                .buttonStyle(.plain)
                .layoutPriority(1)
            }
            .padding(.leading, DS.Space.m)
            .padding(.trailing, DS.Space.xs)
            .frame(minHeight: DS.Mail.oneLineRow)
            .background(Color.primary.opacity(DS.Tint.wash),
                        in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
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
                await assistant.showOvernightOutcome(session: session, model: model, reply: MailComposerAssistantRunner.reply)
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

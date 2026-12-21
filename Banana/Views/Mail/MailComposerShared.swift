#if !BANANA_PUBLIC
import SwiftUI

@MainActor
struct MailComposerActions {
    let session: MailSession
    let model: MailComposerModel
    let assistant: MailComposerAssistantCoordinator
    let focused: FocusState<MailComposerModel.Field?>.Binding
    let linking: Binding<Bool>
    let confirmingDiscard: Binding<Bool>

    func escape() {
        if assistant.asking {
            assistant.closeAsking()
            focused.wrappedValue = .body
        } else if linking.wrappedValue {
            linking.wrappedValue = false
            focused.wrappedValue = .body
        } else if model.timePicker != nil {
            model.toggleTimePicker()
            focused.wrappedValue = .body
        } else {
            requestClose()
        }
    }

    func requestClose() {
        if model.needsDiscardConfirmation {
            confirmingDiscard.wrappedValue = true
        } else {
            session.closeComposer()
        }
    }
}

private struct MailComposerLifecycle: ViewModifier {
    let actions: MailComposerActions
    @ObservedObject private var model: MailComposerModel
    @ObservedObject private var assistant: MailComposerAssistantCoordinator
    let instructing: FocusState<Bool>.Binding

    init(actions: MailComposerActions, instructing: FocusState<Bool>.Binding) {
        self.actions = actions
        _model = ObservedObject(wrappedValue: actions.model)
        _assistant = ObservedObject(wrappedValue: actions.assistant)
        self.instructing = instructing
    }

    func body(content: Content) -> some View {
        content
            .mailAttachmentIntake(model.files)
            .onKeyPress(.escape) {
                actions.escape()
                return .handled
            }
            .onChange(of: model.focusRequest, initial: true) { _, request in
                if let request { actions.focused.wrappedValue = request.field }
            }
            .task(id: model.focusRequest) { await chaseCaret() }
            .onChange(of: actions.focused.wrappedValue) { previous, field in
                model.focusLeft(previous, movingTo: field)
                if let field { model.focusLanded(on: field) }
            }
            .onChange(of: model.failed) { _, failed in
                if failed {
                    actions.focused.wrappedValue = nil
                    assistant.closeAsking()
                    instructing.wrappedValue = false
                }
            }
            .modifier(MailComposerDiscardConfirmation(isPresented: actions.confirmingDiscard) {
                actions.session.closeComposer()
            })
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(MailID.composer)
    }

    private func chaseCaret() async {
        guard let request = model.focusRequest else { return }
        await MailCaretChase.run(
            isWanted: { !Task.isCancelled && model.isAsking(for: request) },
            isThere: { actions.focused.wrappedValue == request.field },
            ask: { actions.focused.wrappedValue = request.field },
            landed: { model.focusLanded(on: request.field) })
    }
}

extension View {
    func mailComposerLifecycle(actions: MailComposerActions, instructing: FocusState<Bool>.Binding) -> some View {
        modifier(MailComposerLifecycle(actions: actions, instructing: instructing))
    }
}

struct MailComposerFields: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    @ObservedObject var assistant: MailComposerAssistantCoordinator
    let focused: FocusState<MailComposerModel.Field?>.Binding
    @Binding var linking: Bool
    var sheetTitle: String? = nil
    var compactRecipients = false
    var showsSubject = true
    var toolsBelow = false
    var showsSignatureAndQuote = true

    var body: some View {
        if session.isSample {
            MailSampleChip(text: "Sample \u{2014} nothing is really sent")
                .accessibilityIdentifier(MailID.composerSampleNote)
        }
        if let sheetTitle { Text(sheetTitle).font(.headline) }
        if model.isForeign, !model.isResolving, let url = model.gmailDraftsURL {
            Link("Continue in Gmail", destination: url)
        }
        if model.failed { MailComposerLoadFailureBanner(retry: { model.retryLoad() }) }
        if !session.isSample { MailDraftSaveStatus(title: model.syncStatusTitle) }
        MailRecipientsView(model: model, focused: focused, compact: compactRecipients).disabled(model.isEditingDisabled)
        if showsSubject {
            MailSubjectRow(model: model, focused: focused).disabled(model.isEditingDisabled)
        }
        MailDivider(axis: .horizontal)
        MailComposerBodyArea(session: session, model: model, focused: focused,
                             linking: $linking, toolsBelow: toolsBelow).disabled(model.isEditingDisabled)
        if showsSignatureAndQuote {
            MailSignatureBlock(model: model).disabled(model.isEditingDisabled)
            if let quote = model.quote { MailQuotedBlock(part: quote) }
        }
        MailComposerAIOutcomeSection(session: session, model: model, assistant: assistant)
    }
}

#endif

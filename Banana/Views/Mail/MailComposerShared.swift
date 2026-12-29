#if !BANANA_PUBLIC
import SwiftUI
import UniformTypeIdentifiers

struct MailComposerTokenBackground: View {
    var recipient = false
    var outlined = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: recipient ? DS.Radius.chip : DS.Radius.control, style: .continuous)
        shape.fill(Color.primary.opacity(recipient && contrast != .increased ? DS.Tint.wash : DS.Tint.subtle))
            .overlay {
                if outlined {
                    shape.strokeBorder(DS.Palette.quietText.opacity(contrast == .increased ? 1 : DS.Tint.strong))
                }
            }
            .padding(.vertical, recipient ? DS.Mail.recipientInset : DS.Mail.tokenInset)
            .padding(.trailing, recipient ? DS.Mail.recipientRemoveInset : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

@MainActor
struct MailComposerActions {
    let session: MailSession
    let model: MailComposerModel
    let assistant: MailComposerAssistantCoordinator
    let focused: FocusState<MailComposerModel.Field?>.Binding

    func escape() {
        if assistant.asking {
            assistant.closeAsking()
            focused.wrappedValue = .body
        } else if !model.consumeEscape() {
            requestClose()
        }
    }

    func requestClose() {
        if session.composer === model { session.requestCloseComposer() }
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
            .fileImporter(isPresented: $model.isChoosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                guard actions.session.composer === model, !model.isEditingDisabled else { return }
                if case .success(let urls) = result { model.files.add(urls) }
            }
            .onKeyPress(.escape) {
                actions.escape()
                return .handled
            }
            .onChange(of: model.focusRequest, initial: true) { _, request in
                if let request, !model.editingLink, model.timePicker == nil { actions.focused.wrappedValue = request.field }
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
            .alert("Missing attachment?", isPresented: Binding(
                get: { model.attachmentQuestion != nil },
                set: { if !$0 { model.attachmentQuestion = nil } }
            ), presenting: model.attachmentQuestion) { question in
                Button("Attach file…") {
                    if actions.session.composer === model && !model.isEditingDisabled { model.isChoosingFiles = true }
                }
                Button(question.action) { actions.session.confirmSendWithoutAttachment(question, in: model) }
                Button("Cancel", role: .cancel) {}
            }
            .modifier(MailComposerDiscardConfirmation(isPresented: $model.confirmingDiscard) {
                if actions.session.composer === model, model.needsDiscardConfirmation { actions.session.closeComposer() }
            })
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(MailID.composer)
    }

    private func chaseCaret() async {
        guard let request = model.focusRequest, !model.editingLink, model.timePicker == nil else { return }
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

struct MailIdentityWarning: View {
    let notice: MailComposerModel.IdentityNotice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(DS.Palette.warning)
                .accessibilityHidden(true)
            Text(notice.rawValue)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(DS.Mail.composerFieldFont)
        .padding(.bottom, DS.Space.xs)
        .accessibilityElement(children: .combine)
        .onAppear { AccessibilityNotification.Announcement(notice.rawValue).post() }
    }
}

struct MailComposerHeaderLabel<Content: View>: View {
    var disclosure = true
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: DS.Space.hair) {
            content()
            if disclosure {
                Image(systemName: "chevron.down")
                    .fontWeight(.semibold)
                    .imageScale(.small)
            }
        }
        .font(DS.Mail.composerFieldFont)
        .foregroundStyle(DS.Palette.quietText)
    }
}

struct MailComposerFields: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    @ObservedObject var assistant: MailComposerAssistantCoordinator
    let focused: FocusState<MailComposerModel.Field?>.Binding
    var toolsBelow = false
    @Environment(\.mailComposerBox) private var box
    @Environment(\.dynamicTypeSize) private var typeSize

    private var showsSubject: Bool { box == nil || model.host == nil || model.replyStyle == .forward }
    private var showsSaveStatus: Bool { box == nil || typeSize.isAccessibilitySize }

    var body: some View {
        if session.isSample {
            MailSampleChip(text: "Sample \u{2014} nothing is really sent")
                .accessibilityIdentifier(MailID.composerSampleNote)
        }
        if model.isForeign, !model.isResolving, let url = model.gmailDraftsURL {
            Link("Continue in Gmail", destination: url)
        }
        if model.failed { MailComposerLoadFailureBanner(retry: { model.retryLoad() }) }
        if showsSaveStatus, !session.isSample, let title = model.syncStatusTitle {
            MailDraftSaveStatus(title: title)
        }
        if box != nil, model.identityNotice == .signature {
            MailIdentityWarning(notice: .signature)
        }
        let writing = showsSubject ? model.writingSummary(focused: focused.wrappedValue) : nil
        VStack(alignment: .leading, spacing: DS.Mail.composerFieldSpacing(typeSize)) {
            MailRecipientsView(model: model, focused: focused, compact: box != nil, writing: writing)
            if showsSubject {
                MailSubjectRow(model: model, focused: focused, writing: writing != nil)
                    .id(MailComposerModel.Field.subject)
            }
            MailDivider(axis: .horizontal)
        }
        .disabled(model.isEditingDisabled)
        if assistant.aiOvernight != nil, assistant.aiDisplay?.isDraft == false {
            MailComposerAIOutcomeSection(session: session, model: model, assistant: assistant)
        }
        MailComposerBodyArea(session: session, model: model, focused: focused,
                             linking: $model.editingLink, toolsBelow: toolsBelow).disabled(model.isEditingDisabled)
        if box == nil {
            if model.identityNotice == .signature {
                MailIdentityWarning(notice: .signature)
            }
            MailSignatureBlock(model: model).disabled(model.isEditingDisabled)
        } else if box == .full, let part = model.signature, !model.isChangingIdentity {
            MailSignaturePreview(part: part)
                .accessibilityIdentifier(MailID.composerSignature)
        }
        if box != .docked {
            if let quote = model.quote { MailQuotedBlock(part: quote) }
        }
        if assistant.aiOvernight == nil || assistant.aiDisplay?.isDraft != false {
            MailComposerAIOutcomeSection(session: session, model: model, assistant: assistant)
        }
    }
}

#endif

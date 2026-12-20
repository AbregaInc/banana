#if !BANANA_PUBLIC
import SwiftUI

struct MailComposerView: View {
    enum Frame { case card, sheet }

    let session: MailSession
    @ObservedObject var model: MailComposerModel
    let frame: Frame
    var sharedAssistant: MailComposerAssistantCoordinator? = nil
    @StateObject private var ownedAssistant = MailComposerAssistantCoordinator()

    var body: some View {
        MailComposerViewBody(session: session, model: model, frame: frame, assistant: sharedAssistant ?? ownedAssistant)
    }
}

private struct MailComposerViewBody: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    let frame: MailComposerView.Frame
    @ObservedObject var assistant: MailComposerAssistantCoordinator

    @FocusState private var focused: MailComposerModel.Field?
    @FocusState private var instructing: Bool
    @State private var footerHasRoom = false
    @State private var linking = false
    @State private var confirmingDiscard = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if session.isSample {
                MailSampleChip(text: "Sample \u{2014} nothing is really sent")
                    .accessibilityIdentifier(MailID.composerSampleNote)
            }
            if frame == .sheet {
                Text(model.title).font(.headline)
            }
            if model.isForeign, !model.isResolving, let url = model.gmailDraftsURL {
                Link("Continue in Gmail", destination: url)
            }
            if model.failed {
                MailComposerLoadFailureBanner(retry: { model.retryLoad() })
            }
            if !session.isSample { MailDraftSaveStatus(title: model.syncStatusTitle) }
            MailRecipientsView(model: model, focused: $focused).disabled(model.isEditingDisabled)
            MailSubjectRow(model: model, focused: $focused).disabled(model.isEditingDisabled)
            MailDivider(axis: .horizontal)
            MailComposerBodyArea(session: session, model: model, focused: $focused,
                                 linking: $linking, toolsBelow: !footerHasRoom || pinnedFooter).disabled(model.isEditingDisabled)
            MailSignatureBlock(model: model).disabled(model.isEditingDisabled)
            if let quote = model.quote {
                MailQuotedBlock(part: quote)
            }
            MailComposerAIOutcomeSection(session: session, model: model, assistant: assistant)
            MailDivider(axis: .horizontal)
            if model.allowsScheduling { MailSendLaterPanel(model: model) }
            if assistant.asking {
                MailComposerAssistantBar(session: session, model: model, assistant: assistant, instructing: $instructing) {
                    focused = .body
                }
            } else if !pinnedFooter {
                MailComposerFooter(
                    session: session,
                    model: model,
                    showsTools: footerHasRoom,
                    onAsk: MailDraftAssistant.isAvailable ? {
                        assistant.beginAsking()
                        instructing = true
                    } : nil
                )
            }
            #if os(macOS)
            MailKeyHints()
            #endif
        }
        .disabled(model.isResolving)
        .mailComposerAssistant(session: session, model: model, assistant: assistant)
        .padding(DS.Space.m)
        .onGeometryChange(for: Bool.self) { $0.size.width >= MailComposerTools.footerRoom } action: { footerHasRoom = $0 }
        .modifier(MailComposerChrome(frame: frame))
        .mailAttachmentIntake(model.files)
        .background { MailLeaveComposerButton(action: escape) }
        .onKeyPress(.escape) {
            escape()
            return .handled
        }
        .onChange(of: model.focusRequest, initial: true) { _, request in
            if let request { focused = request.field }
        }
        .onChange(of: assistant.asking) { _, isAsking in
            if isAsking { instructing = true }
        }
        .task(id: model.focusRequest) { await chaseCaret() }
        .onChange(of: focused) { previous, field in
            model.focusLeft(previous, movingTo: field)
            if let field { model.focusLanded(on: field) }
        }
        .onChange(of: model.failed) { _, failed in
            if failed {
                focused = nil
                assistant.closeAsking()
                instructing = false
            }
        }
        .modifier(MailComposerDiscardConfirmation(isPresented: $confirmingDiscard) {
            session.closeComposer()
        })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.composer)
    }

    private var pinnedFooter: Bool {
        #if os(iOS)
        frame == .sheet
        #else
        false
        #endif
    }

    private func escape() {
        if assistant.asking {
            assistant.closeAsking()
            focused = .body
        } else if linking {
            linking = false
            focused = .body
        } else if model.timePicker != nil {
            model.toggleTimePicker()
            focused = .body
        } else {
            requestClose()
        }
    }

    private func requestClose() {
        if model.needsDiscardConfirmation {
            confirmingDiscard = true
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

struct MailComposerLoadFailureBanner: View {
    let retry: () -> Void

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(DS.Palette.warning)
                .accessibilityHidden(true)
            Text("Couldn’t load draft")
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer(minLength: DS.Space.s)
            Button("Retry", action: retry)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier(MailID.composerLoadRetry)
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Palette.warning.opacity(DS.Tint.soft), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.composerLoadFailure)
    }
}

struct MailComposerDiscardConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    let onDiscard: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog("Discard unsaved edits?", isPresented: $isPresented, titleVisibility: .visible) {
            Button("Discard edits", role: .destructive, action: onDiscard)
            Button("Keep open", role: .cancel) {}
        } message: {
            Text("This draft couldn’t load. Closing it will discard what you typed.")
        }
    }
}

struct MailDraftSaveStatus: View {
    let title: String?

    var body: some View {
        Text(title ?? " ")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .accessibilityHidden(title == nil)
    }
}

private struct MailComposerChrome: ViewModifier {
    let frame: MailComposerView.Frame

    func body(content: Content) -> some View {
        switch frame {
        case .card:
            content.dsCard()
        case .sheet:
            content
        }
    }
}

private struct MailLeaveComposerButton: View {
    let action: () -> Void

    var body: some View {
        Button("", action: action)
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }
}

struct MailSampleChip: View {
    let text: String

    var body: some View {
        Label {
            Text(text).font(.caption).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(DS.Palette.warning)
        }
        .padding(.horizontal, DS.Space.s)
        .padding(.vertical, DS.Space.hair)
        .background(DS.Palette.warning.opacity(DS.Tint.soft), in: Capsule())
    }
}

struct MailSubjectRow: View {
    @ObservedObject var model: MailComposerModel
    var focused: FocusState<MailComposerModel.Field?>.Binding

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            MailRowLabel(text: "Subject")
            TextField("", text: $model.subject)
                .textFieldStyle(.plain)
                .focused(focused, equals: .subject)
                .onSubmit { focused.wrappedValue = .body }
                .accessibilityLabel("Subject")
                .accessibilityIdentifier(MailID.composerSubject)
        }
    }
}

struct MailQuotedBlock: View {
    let part: MailDraftPart
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: DS.Space.s) {
                    Text("\u{2022}\u{2022}\u{2022}")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, DS.Space.s)
                        .background(Color.primary.opacity(DS.Tint.soft), in: Capsule())
                    Text(part.attribution)
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isOpen ? "Hide quoted text" : "Show quoted text")
            .accessibilityIdentifier(MailID.composerQuote)
            if isOpen, let text = part.text {
                MailTextView(text: MailText(blocks: Array(text.blocks.dropFirst())))
            }
        }
    }
}

struct MailArchiveOnSendToggle: View {
    @ObservedObject var navigation: MailNavigation

    private var isOn: Binding<Bool> {
        Binding(
            get: { navigation.archiveOnSend },
            set: { navigation.setArchiveOnSend($0) }
        )
    }

    var body: some View {
        #if os(macOS)
        Toggle("Archive", isOn: isOn)
            .toggleStyle(.checkbox)
            .accessibilityIdentifier(MailID.archiveOnSend)
            .help("Archive the conversation when sending")
        #else
        Toggle("Archive", isOn: isOn)
            .toggleStyle(.switch)
            .tint(DS.Palette.accent)
            .font(.subheadline.weight(.medium))
            .fixedSize()
            .accessibilityIdentifier(MailID.archiveOnSend)
            .help("Archive the conversation when sending")
        #endif
    }
}

struct MailComposerFooter: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    let showsTools: Bool
    var onAsk: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Button { session.discardComposer() } label: {
                Image(systemName: "trash")
                    .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .composerShortcut(",", [.command, .shift])
            .accessibilityLabel("Discard draft")
            .accessibilityIdentifier(MailID.discard)
            .help("Discard draft (\u{21E7}\u{2318},)")
            if showsTools { MailComposerTools(files: model.files, chords: model.chords, format: model.format, isReadOnly: model.isEditingDisabled).disabled(model.isEditingDisabled) }
            if let onAsk {
                Button(action: onAsk) {
                    BananaAIIcon(placement: .bottomLeading)
                        .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(model.isEditingDisabled)
                .accessibilityLabel("Write with Banana")
                .accessibilityIdentifier(MailID.composerAssistant)
            }
            Spacer(minLength: DS.Space.s)
            #if os(iOS)
            if model.allowsScheduling { MailSendLaterButton(model: model) }
            if model.canSendAndDone, model.schedule == nil {
                MailArchiveOnSendToggle(navigation: session.navigation)
            }
            sendButton.buttonStyle(.borderedProminent)
            #else
            if model.canSendAndDone, model.schedule == nil {
                MailArchiveOnSendToggle(navigation: session.navigation)
            }
            if model.allowsScheduling { MailSendLaterButton(model: model) }
            sendButton.buttonStyle(.borderedProminent)
            #endif
        }
        .background {
            if model.canSendAndDone, model.schedule == nil {
                Button("") { session.sendComposer(thenDone: true) }
                    .composerShortcut(.return, [.command, .shift])
                    .disabled(!model.isReady)
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
    }

    private var sendButton: some View {
        Button(model.schedule == nil ? "Send" : MailScheduleCopy.schedule) { session.sendComposer() }
            .composerShortcut(.return, .command)
            .disabled(!model.isReady)
            .accessibilityIdentifier(MailID.send)
    }
}

extension View {
    @ViewBuilder func composerShortcut(_ key: KeyEquivalent, _ modifiers: EventModifiers) -> some View {
        #if os(macOS)
        self
        #else
        keyboardShortcut(key, modifiers: modifiers)
        #endif
    }
}

#if os(macOS)
private struct MailKeyHints: View {
    var body: some View {
        Text("\u{2318}Return Send  \u{00B7}  \u{21E7}\u{2318}Return Send and Archive  \u{00B7}  \u{21E7}\u{2318}L Send later  \u{00B7}  \u{21E7}\u{2318}C Cc  \u{21E7}\u{2318}B Bcc  \u{00B7}  Esc Keep draft")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
#endif

struct MailFlowFills: LayoutValueKey {
    static let defaultValue = false
}

struct MailFlowStaysOnLine: LayoutValueKey {
    static let defaultValue = false
}

struct MailFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arranged = arrange(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, arranged.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            var fitted = min(size.width, width)
            if x > 0, x + fitted > width, subview[MailFlowStaysOnLine.self] {
                fitted = max(0, width - x)
            } else if x > 0, x + fitted > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            if subview[MailFlowFills.self], width.isFinite { fitted = max(fitted, width - x) }
            frames.append(CGRect(x: x, y: y, width: fitted, height: size.height))
            x += fitted + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + lineHeight), frames)
    }
}

#endif

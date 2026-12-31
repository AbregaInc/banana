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

    private var actions: MailComposerActions {
        MailComposerActions(session: session, model: model, assistant: assistant, focused: $focused)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            MailComposerFields(session: session, model: model, assistant: assistant,
                               focused: $focused,
                               toolsBelow: pinnedFooter ? model.timePicker != nil : assistant.asking)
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
                    onAsk: MailDraftAssistant.isAvailable ? {
                        assistant.beginAsking()
                        instructing = true
                    } : nil
                )
            }
        }
        .disabled(model.isResolving)
        .mailComposerAssistant(session: session, model: model, assistant: assistant)
        .padding(DS.Space.m)
        .modifier(MailComposerChrome(frame: frame))
        .background { MailLeaveComposerButton(action: { actions.escape() }) }
        .onChange(of: assistant.asking) { _, isAsking in
            if isAsking { instructing = true }
        }
        .mailComposerLifecycle(actions: actions, instructing: $instructing)
    }

    private var pinnedFooter: Bool {
        #if os(iOS)
        frame == .sheet
        #else
        false
        #endif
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
    let title: String
    var lines: Int?

    var body: some View {
        Text(title)
            .font(DS.Mail.composerFieldFont)
            .foregroundStyle(DS.Palette.quietText)
            .lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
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
            Text(text).font(.caption).foregroundStyle(DS.Mail.composerDetail)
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
    var writing = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: DS.Mail.composerColumnGap))
        layout {
            if !writing || model.subject.isEmpty {
                MailRowLabel(text: "Subject")
                    .accessibilityHidden(true)
            }
            TextField("", text: $model.subject)
                .writingDirection(strategy: .contentBased)
                .multilineTextAlignment(strategy: .writingDirectionBased)
                .font(MailRichText.editorFont)
                .textFieldStyle(.plain)
                .focused(focused, equals: .subject)
                .onSubmit { focused.wrappedValue = .body }
                .frame(minHeight: DS.Mail.controlTarget)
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
                    Text(part.attribution.isEmpty ? "Quoted text" : part.attribution)
                        .font(DS.Mail.composerFieldFont).foregroundStyle(DS.Palette.quietText).lineLimit(2)
                    Spacer(minLength: 0)
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                        .font(.caption).foregroundStyle(DS.Palette.quietText)
                }
                .frame(minHeight: DS.Mail.controlTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isOpen ? "Hide quoted text" : "Show quoted text")
            .accessibilityValue(Text(part.attribution))
            .accessibilityIdentifier(MailID.composerQuote)
            if isOpen, let text = part.text {
                MailTextView(text: MailText(blocks: Array(text.blocks.dropFirst())))
            }
        }
    }
}

struct MailComposerFooter: View {
    private static let footerSpace = "mailComposerFooter"
    @Environment(\.mailComposerBox) private var box
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    var onAsk: (() -> Void)? = nil
    #if os(iOS)
    @State private var footerWidth: CGFloat = 0
    @State private var sendWidth: CGFloat = 0
    #endif

    var body: some View {
        let spacing = box == nil ? DS.Space.xs : 0
        #if os(iOS)
        let slots = MailComposerFooterFrames.toolSlots(
            width: footerWidth > 0 ? footerWidth : nil,
            sendWidth: sendWidth,
            gap: DS.Space.xs,
            target: DS.Mail.controlTarget,
            toolSpacing: spacing,
            assistant: onAsk != nil
        )
        #endif
        MailComposerFooterLayout(assistant: onAsk != nil, toolSpacing: spacing) {
            HStack(spacing: spacing) {
                discard
                #if os(iOS)
                writingTools(maxSlots: slots)
                #else
                writingTools(maxSlots: nil)
                #endif
                #if os(macOS)
                MailKeyHints(session: session, model: model, navigation: session.navigation)
                #endif
            }
            MailSendSplitButton(session: session, model: model)
                #if os(iOS)
                .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.up) } action: { width in
                    if width > 0, width != sendWidth { sendWidth = width }
                }
                #endif
        }
        #if os(iOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { width in
            if width > 0, width != footerWidth { footerWidth = width }
        }
        #endif
        .coordinateSpace(name: Self.footerSpace)
        .environment(\.layoutDirection, DS.Mail.composerControlDirection)
        .foregroundStyle(DS.Palette.quietText)
    }

    private var discard: some View {
        Button { session.discardComposer() } label: {
            MailComposerGlyph(artwork: .symbol("trash")).mailSymbolTarget()
        }
        .buttonStyle(.plain)
        .composerShortcut(",", [.command, .shift])
        .accessibilityLabel("Discard draft")
        .accessibilityIdentifier(MailID.discard)
        .disabled(!model.canDiscard)
        .help("Discard draft (⇧⌘,)")
    }

    private func writingTools(maxSlots: Int?) -> some View {
        HStack(spacing: 0) {
            MailComposerTools(model: model, maxSlots: maxSlots)
            if let onAsk {
                Button(action: onAsk) {
                    GeometryReader { proxy in
                        let x = proxy.size.width / 2
                        let bounds = proxy.bounds(of: .named(Self.footerSpace))
                        MailComposerGlyph(artwork: .banana(.bottomEdge(controlX: x, contentBounds: bounds, in: DS.Mail.composerControlDirection)))
                            .position(x: x, y: proxy.size.height / 2)
                    }
                    .mailSymbolTarget()
                }
                .buttonStyle(.plain)
                .help("Write with Banana")
                .accessibilityLabel("Write with Banana")
                .accessibilityIdentifier(MailID.composerAssistant)
            }
        }
        .disabled(model.isEditingDisabled)
    }
}

private struct MailComposerFooterLayout: Layout {
    let assistant: Bool
    let toolSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = frames(width: bounds.width, subviews: subviews)
        for (control, frame) in zip(subviews, [layout.tools, layout.send]) {
            control.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(width: CGFloat?, subviews: Subviews) -> MailComposerFooterFrames {
        #if os(iOS)
        let minimumTools = DS.Mail.controlTarget * (assistant ? 3 : 2) + toolSpacing
        let minimumSend = subviews[1].sizeThatFits(ProposedViewSize(width: 0, height: nil)).width
        let proposal = MailComposerFooterFrames.sendProposal(
            width: width, gap: DS.Space.xs, target: DS.Mail.controlTarget,
            toolSpacing: toolSpacing, assistant: assistant, compactSend: minimumSend)
        #else
        let minimumTools: CGFloat = 0
        let proposal = width
        #endif
        let send = subviews[1].sizeThatFits(ProposedViewSize(width: proposal, height: nil))
        return MailComposerFooterFrames(width: width, gap: DS.Space.xs, send: send, minimumTools: minimumTools) { available in
            subviews[0].sizeThatFits(ProposedViewSize(width: available, height: nil))
        }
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
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    @ObservedObject var navigation: MailNavigation
    @State private var visible = false

    var body: some View {
        Button { visible.toggle() } label: {
            MailComposerGlyph(artwork: .symbol("keyboard"))
                .mailSymbolTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Keyboard shortcuts")
        .accessibilityIdentifier(MailID.composerShortcuts)
        .help("Keyboard shortcuts")
        .popover(isPresented: $visible) {
            let action = session.sendPresentation(model)
            Grid(alignment: .leading, horizontalSpacing: DS.Space.xl, verticalSpacing: DS.Space.s) {
                hint(action.actionTitle, "⌘Return")
                if action.offersArchive && !navigation.archiveOnSend {
                    hint("Send and archive", "⇧⌘Return")
                }
                if model.allowsScheduling { hint(MailScheduleCopy.sendLater, "⇧⌘L") }
                hint("Attach files", "⇧⌘A")
                hint("Cc", "⇧⌘C")
                hint("Bcc", "⇧⌘B")
                hint("Insert or edit link", "⌘K")
                hint("Paste as plain text", "⇧⌘V")
                hint("Increase list indent", "⌘]")
                hint("Decrease list indent", "⌘[")
                hint("Keep draft", "Esc")
            }
            .padding(DS.Space.l)
        }
    }

    private func hint(_ action: String, _ keys: String) -> some View {
        GridRow {
            Text(action)
            Text(keys).foregroundStyle(DS.Palette.quietText).gridColumnAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
#endif

struct MailFlowFills: LayoutValueKey {
    static let defaultValue = false
}

struct MailFlowLayout: Layout {
    var spacing: CGFloat
    var rowSpacing: CGFloat? = nil
    var trailingMinimum: CGFloat = 0

    func makeCache(subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        var width = proposal.width ?? .infinity
        if width == 0, subviews.last?[MailFlowFills.self] == true {
            width = MailRecipientRowFrames.readableWidth(chips: cache.dropLast(), typing: trailingMinimum, gap: spacing)
        }
        return arrange(width: width, subviews: subviews, sizes: cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) {
        let arranged = arrange(width: bounds.width, subviews: subviews, sizes: cache)
        for (subview, frame) in zip(subviews, arranged.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews, sizes: [CGSize]) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        let typing = sizes.last.map { $0.width <= trailingMinimum ? trailingMinimum : 0 } ?? 0
        let chipLimit = MailRecipientRowFrames.lastChipLimit(width: width, typing: typing, gap: spacing)
        let hasEntry = subviews.last?[MailFlowFills.self] == true
        for (index, subview) in subviews.enumerated() {
            let size = sizes[index]
            let limit = sizes.count - index == 2 ? chipLimit : width
            var fitted = min(size.width, limit)
            if x > 0, x + fitted > limit {
                x = 0
                y += lineHeight + (rowSpacing ?? spacing)
                lineHeight = 0
            }
            if subview[MailFlowFills.self], width.isFinite { fitted = max(fitted, width - x) }
            let wraps = hasEntry && index < sizes.count - 1 && fitted < size.width
            let height = wraps ? subview.sizeThatFits(ProposedViewSize(width: fitted, height: nil)).height : size.height
            frames.append(CGRect(x: x, y: y, width: fitted, height: height))
            x += fitted + spacing
            lineHeight = max(lineHeight, height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + lineHeight), frames)
    }
}

#endif

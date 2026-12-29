#if !BANANA_PUBLIC
import SwiftUI

enum MailComposerBoxStyle: Equatable, Sendable {
    case docked, full
    static let dockedLines = 4
    static let lineFragmentPadding: CGFloat = 5
    static let editorInset: CGFloat = 16
    static let corner: CGFloat = 26
}

extension EnvironmentValues {
    @Entry var mailComposerBox: MailComposerBoxStyle? = nil
}

struct MailComposerBox: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    @ObservedObject var navigation: MailNavigation
    var fullHeight: CGFloat?

    @AppStorage(MailFormatBarVisibility.boxKey) private var showsFormatBar = false
    @FocusState private var focused: MailComposerModel.Field?
    private var linking: Bool { model.editingLink }
    @GestureState private var pull: CGFloat = 0
    @State private var dockedContentHeight: CGFloat?
    @State private var footerHeight = DS.Mail.controlTarget
    @State private var handleHeight = DS.Mail.controlTarget
    @StateObject private var assistant = MailComposerAssistantCoordinator()
    @FocusState private var instructing: Bool
    private var hasComposerFocus: Bool { focused != nil || instructing || linking || model.timePicker != nil }

    private var style: MailComposerBoxStyle { navigation.dock?.mode == .full ? .full : .docked }
    private var saveStatusInHeader: Bool { !typeSize.isAccessibilitySize }

    private var actions: MailComposerActions {
        MailComposerActions(session: session, model: model, assistant: assistant, focused: $focused)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: rowSpacing) {
            if layout.pinsHandle { measuredHandle }
            content
            if layout.pinsFooter { actionsRow }
        }
        .disabled(model.isResolving)
        .mailComposerAssistant(session: session, model: model, assistant: assistant)
        .padding(.bottom, DS.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: style == .full ? fullHeight : nil, alignment: .top)
        .frame(maxHeight: style == .full && fullHeight == nil ? .infinity : nil, alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: MailComposerBoxStyle.corner, style: .continuous)
                .fill(MailComposerBox.surface)
                .shadow(color: .black.opacity(0.08), radius: 12, y: -2)
        }
        .overlay {
            RoundedRectangle(cornerRadius: MailComposerBoxStyle.corner, style: .continuous)
                .strokeBorder(DS.Palette.separator.opacity(0.6))
        }
        .offset(y: max(0, pull))
        .environment(\.mailComposerBox, style)
        .background { keys }
        .onChange(of: hasComposerFocus, initial: true) { _, active in
            model.hasFocus = active
        }
        .onDisappear {
            focused = nil
            instructing = false
            model.hasFocus = false
            #if os(iOS)
            if session.composer == nil { ShellChrome.keyWindow?.endEditing(false) }
            #endif
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: style)
        .mailComposerLifecycle(actions: actions, instructing: $instructing)
    }

    private var rowSpacing: CGFloat { DS.Space.xs }

    private var actionsRow: some View {
        VStack(spacing: rowSpacing) {
            MailDivider(axis: .horizontal)
                .padding(.horizontal, DS.Space.l)
            footer
        }
        .fixedSize(horizontal: false, vertical: true)
        .layoutPriority(1)
        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { footerHeight = $0 }
    }

    private var measuredHandle: some View {
        handle
            .environment(\.layoutDirection, DS.Mail.composerControlDirection)
            .padding(.horizontal, DS.Space.l)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { handleHeight = $0 }
    }

    private var layout: MailComposerDock.Layout {
        .init(limit: fullHeight, header: handleHeight, footer: footerHeight, spacing: rowSpacing,
              bottom: DS.Space.s, target: DS.Mail.controlTarget, reading: style == .docked && model.host != nil)
    }

    private var dockedViewport: CGFloat? {
        guard style == .docked else { return nil }
        return MailComposerDock.viewportHeight(content: dockedContentHeight, limit: layout.fieldLimit, reserved: 0)
    }

    private var content: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: rowSpacing) {
                        if !layout.pinsHandle { measuredHandle }
                        fields
                        if !layout.pinsFooter { actionsRow }
                    }
                    .frame(maxWidth: .infinity, minHeight: style == .full ? viewport.size.height : nil, alignment: .topLeading)
                    .onGeometryChange(for: CGFloat?.self) { [style] geometry in
                        style == .docked ? geometry.size.height.rounded(.up) : nil
                    } action: { height in
                        dockedContentHeight = height
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                #if os(iOS)
                .scrollDismissesKeyboard(.never)
                #endif
                .defaultScrollAnchor(style == .docked && layout.pinsFooter && focused == .body && model.timePicker == nil && !linking ? .bottom : nil,
                                     for: .sizeChanges)
                .onChange(of: focused, initial: true) { _, field in
                    if let field { proxy.scrollTo(field) }
                }
                .onChange(of: layout) { previous, next in
                    guard previous.pinsHandle != next.pinsHandle || previous.pinsFooter != next.pinsFooter else { return }
                    if linking { proxy.scrollTo(MailID.formatLinkField) }
                    else if model.timePicker != nil { proxy.scrollTo(MailID.timePicker, anchor: .top) }
                    else if let focused { proxy.scrollTo(focused) }
                }
                .onChange(of: model.timePicker != nil) { _, open in
                    if open { proxy.scrollTo(MailID.timePicker, anchor: .top) }
                    else if let focused { proxy.scrollTo(focused) }
                }
                .onChange(of: showsFormatBar) { _, shown in
                    if shown && !linking && model.timePicker == nil { proxy.scrollTo(MailID.formatBar) }
                }
                .onChange(of: linking) { _, open in
                    if open { proxy.scrollTo(MailID.formatLinkField) }
                    else if let focused { proxy.scrollTo(focused) }
                }
            }
        }
        .frame(idealHeight: dockedViewport, maxHeight: dockedViewport ?? .infinity)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: rowSpacing) {
            MailComposerFields(session: session, model: model, assistant: assistant,
                               focused: $focused)
            if model.allowsScheduling { MailSendLaterPanel(model: model).id(MailID.timePicker) }
        }
        .padding(.horizontal, DS.Space.l)
    }

    static var surface: Color {
        #if os(iOS)
        Color(uiColor: .systemBackground)
        #else
        Color(nsColor: .textBackgroundColor)
        #endif
    }

    private var handle: some View {
        HStack(spacing: DS.Space.xs) {
            ZStack(alignment: .leading) {
                Color.clear
                    .frame(height: 1)
                    .accessibilityHidden(true)
                if model.showsFromInHeader(accessibilitySize: typeSize.isAccessibilitySize) {
                    senderMenu
                } else if saveStatusInHeader, !session.isSample, let title = model.syncStatusTitle {
                    MailDraftSaveStatus(title: title, lines: 2)
                        .padding(.vertical, DS.Space.xs)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            dragHandle
            HStack(spacing: 0) {
                MailSignatureBlock(model: model, compact: true)
                    .disabled(model.isEditingDisabled)
                expandButton
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var dragHandle: some View {
        Capsule()
            .fill(Color.secondary.opacity(0.45))
            .frame(width: 36, height: 5)
            .frame(width: DS.Row.minHeight, height: DS.Mail.controlTarget)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .updating($pull) { value, state, _ in
                        state = MailComposerDock.verticalTravel(value.translation)
                    }
                    .onEnded { value in
                        session.dock(.dragEnded(translation: Double(MailComposerDock.verticalTravel(value.translation))))
                    }
            )
            .onTapGesture { session.dock(style == .full ? .collapse : .minimize) }
            .accessibilityElement()
            .accessibilityLabel("Resize")
            .accessibilityIdentifier(MailID.composerHandle)
            .accessibilityValue(style == .full ? "Full height" : "Docked")
            .accessibilityHint(style == .full ? "Double-tap to make smaller" : "Double-tap to minimize the draft")
            .accessibilityAction { session.dock(style == .full ? .collapse : .minimize) }
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: session.dock(.expand)
                case .decrement: session.dock(style == .full ? .collapse : .minimize)
                @unknown default: break
                }
            }
            .accessibilityAction(named: style == .full ? "Make smaller" : "Full height") {
                session.dock(style == .full ? .collapse : .expand)
            }
            .accessibilityAction(named: "Put away") { actions.requestClose() }
    }

    private var expandButton: some View {
        Button { session.dock(style == .full ? .collapse : .expand) } label: {
            Image(systemName: style == .full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .foregroundStyle(DS.Palette.quietText)
                .mailComposerTool()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style == .full ? "Make smaller" : "Full height")
        .accessibilityIdentifier(MailID.composerExpand)
        .help(style == .full ? "Make smaller" : "Full height")
    }

    private var senderMenu: some View {
        Menu {
            Section("From") {
                ForEach(model.identities, id: \.address) { identity in
                    Button { model.changeFrom(to: identity) } label: {
                        if identity == model.from {
                            Label(identity.address, systemImage: "checkmark")
                        } else {
                            Text(identity.address)
                        }
                    }
                    .accessibilityIdentifier(MailID.composerFromChoice(identity.address))
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                MailComposerHeaderLabel {
                    if let from = model.from {
                        Text(verbatim: MailAddressLines(name: nil, address: from.address).wrappingAddress)
                            .typesettingLanguage(Locale.Language(identifier: "zxx"))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .truncationMode(.middle)
                    }
                }
                if !session.isSample, let title = model.syncStatusTitle {
                    MailDraftSaveStatus(title: title, lines: 2)
                }
            }
            .padding(.vertical, DS.Space.xs)
            .foregroundStyle(DS.Palette.quietText)
            .frame(minWidth: DS.Mail.controlTarget, minHeight: DS.Mail.controlTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .mailComposerMenu()
        .buttonStyle(.plain)
        .disabled(model.isEditingDisabled || !model.isReady || model.isSwitchingReply)
        .accessibilityLabel(model.from.map { "From \($0.address)" } ?? "From")
        .accessibilityValue(Text(session.isSample ? "" : model.syncStatusTitle ?? ""))
        .accessibilityIdentifier(MailID.composerFrom)
        .help(model.from.map { "From \($0.address)" } ?? "From")
    }

    @ViewBuilder private var footer: some View {
        if assistant.asking {
            MailComposerAssistantBar(session: session, model: model, assistant: assistant, instructing: $instructing) {
                focused = .body
            }
            .padding(.horizontal, DS.Space.l)
        } else {
            MailComposerFooter(
                session: session,
                model: model,
                onAsk: MailDraftAssistant.isAvailable ? {
                    assistant.beginAsking()
                    instructing = true
                } : nil
            )
            .padding(.leading, DS.Mail.footerLeading)
            .padding(.trailing, DS.Mail.footerTrailing)
            .environment(\.layoutDirection, DS.Mail.composerControlDirection)
            .foregroundStyle(DS.Palette.quietText)
        }
    }

    private var keys: some View {
        Button("", action: { actions.escape() })
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }
}

struct MailSendSplitButton: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    @ObservedObject private var navigation: MailNavigation
    @ObservedObject private var attachments: MailComposerFiles
    let sendIdentifier: String
    let laterIdentifier: String

    init(session: MailSession, model: MailComposerModel, sendIdentifier: String = MailID.send,
         laterIdentifier: String = MailID.composerSendLater) {
        self.session = session
        _model = ObservedObject(wrappedValue: model)
        _navigation = ObservedObject(wrappedValue: session.navigation)
        _attachments = ObservedObject(wrappedValue: model.files)
        self.sendIdentifier = sendIdentifier
        self.laterIdentifier = laterIdentifier
    }

    private let buttonHeight = DS.Mail.controlTarget

    private func schedule() {
        if session.composer === model { session.perform(.sendLater) }
    }

    var body: some View {
        let canSend = model.isSendButtonEnabled
        let presentation = session.sendPresentation(model)
        let canChooseArchive = presentation.offersArchive
        let sendTitle = presentation.actionTitle
        let colors = DS.FilledControl.action
        let arrow = canSend ? colors.foreground : model.isReady ? Color.primary : DS.Palette.quietText
        HStack(spacing: 0) {
            Button { if session.composer === model { session.sendComposer() } } label: {
                ViewThatFits(in: .horizontal) {
                    sendLabel(presentation, compact: false)
                    sendLabel(presentation, compact: true)
                }
                .font(.callout.weight(.semibold))
                .padding(.vertical, buttonInset + DS.Space.hair)
                .frame(minHeight: buttonHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(MailSendCapsulePartStyle())
            .composerShortcut(.return, .command)
            .disabled(!canSend)
            .accessibilityLabel(Text(sendTitle))
            .accessibilityValue(attachments.pending.isEmpty ? "" : MailAttachmentText.attaching.text)
            .accessibilityIdentifier(sendIdentifier)
            .help("\(sendTitle) (⌘Return)")
            if canChooseArchive || model.allowsScheduling {
                Rectangle().fill(canSend ? colors.foreground.opacity(0.6) : Color.primary.opacity(DS.Tint.soft)).frame(width: 1, height: buttonHeight / 2)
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
                    } label: { chevron(arrow) }
                    .mailComposerMenu()
                    .buttonStyle(MailSendCapsulePartStyle())
                    .disabled(!model.isReady)
                    .accessibilityLabel("Send options")
                    .accessibilityValue(Text(sendTitle))
                    .accessibilityIdentifier(sendIdentifier + ".options")
                    .help("Send options")
                } else {
                    Button(action: schedule) { chevron(arrow) }
                        .buttonStyle(.plain)
                        .disabled(!model.isReady)
                        .accessibilityLabel(MailScheduleCopy.sendLater)
                        .accessibilityIdentifier(laterIdentifier)
                        .help(MailScheduleCopy.sendLater + " (⇧⌘L)")
                }
            }
        }
        .foregroundStyle(canSend ? colors.foreground : DS.Palette.quietText)
        .background {
            Capsule()
                .fill(canSend ? colors.background : Color.primary.opacity(DS.Tint.subtle))
                .padding(.vertical, buttonInset)
        }
        .background {
            if canChooseArchive {
                Button("") { if session.composer === model { session.sendComposer(thenDone: true) } }
                    .composerShortcut(.return, [.command, .shift])
                    .disabled(!canSend)
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            if model.allowsScheduling {
                Button("", action: schedule)
                    .composerShortcut("l", [.command, .shift])
                    .disabled(!model.isReady)
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var buttonInset: CGFloat { max(0, (buttonHeight - DS.Row.iconTile) / 4) }

    private func sendLabel(_ presentation: MailSendPresentation, compact: Bool) -> some View {
        HStack(spacing: DS.Space.xs) {
            if compact {
                Image(systemName: presentation.scheduled ? "calendar.badge.clock" : "paperplane.fill")
                    .dynamicTypeSize(...DS.Typeface.gridLargest)
            } else {
                Text(presentation.buttonTitle)
            }
            if presentation.archives {
                Image(systemName: "archivebox")
                    .imageScale(.small)
                    .dynamicTypeSize(...DS.Typeface.gridLargest)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, compact || presentation.archives ? DS.Space.s : DS.Space.m)
        .frame(minWidth: buttonHeight)
        .fixedSize()
    }

    private func chevron(_ ink: Color) -> some View {
        Image(systemName: "chevron.down")
            .font(.footnote.weight(.bold))
            .foregroundStyle(ink)
            .mailSymbolTarget()
    }
}

private struct MailSendCapsulePartStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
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
                    .foregroundStyle(MailPlainText.isBlank(model.body) ? DS.Palette.quietText : Color.primary)
                    .lineLimit(1)
                    .frame(minWidth: DS.Row.minHeight, maxWidth: .infinity, minHeight: height, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(DragGesture(minimumDistance: 12, coordinateSpace: .global).onEnded { value in
                session.dock(.dragEnded(translation: Double(MailComposerDock.verticalTravel(value.translation))))
            })
            .accessibilityLabel("Draft: \(line)")
            .accessibilityHint("Resumes writing")
            .accessibilityIdentifier(MailID.composerFolded)
            .accessibilityAction(named: "Put away") { session.requestCloseComposer() }
            MailSendSplitButton(session: session, model: model, sendIdentifier: MailID.composerFoldedSend,
                                laterIdentifier: MailID.composerFoldedSendLater)
                .layoutPriority(1)
        }
        .padding(.leading, DS.Space.l)
        .padding(.trailing, DS.Space.xs + 2)
        .frame(maxWidth: .infinity, minHeight: height)
        .background(MailComposerBox.surface, in: Capsule())
        .overlay { Capsule().strokeBorder(DS.Palette.separator) }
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
        if state.hasComposer, let composer = session.composer {
            MailDiscardEditorButton(session: session, model: composer)
        } else if let preview = state.draftPreview {
            Button(role: .destructive) { session.discardKept(preview) } label: {
                Label("Discard draft", systemImage: "trash")
            }
            .disabled(preview.format != .banana)
            .accessibilityIdentifier(MailID.discardDraft)
        }
    }
}

private struct MailDiscardEditorButton: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel

    var body: some View {
        Button(role: .destructive) {
            if session.composer === model { session.discardComposer() }
        } label: { Label("Discard draft", systemImage: "trash") }
            .disabled(!model.canDiscard)
            .accessibilityIdentifier(MailID.discardDraft)
    }
}

#endif

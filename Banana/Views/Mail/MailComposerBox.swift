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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    @ObservedObject var navigation: MailNavigation
    var fullHeight: CGFloat?

    @FocusState private var focused: MailComposerModel.Field?
    @State private var linking = false
    @State private var confirmingDiscard = false
    @State private var pull: CGFloat = 0
    @StateObject private var assistant = MailComposerAssistantCoordinator()
    @FocusState private var instructing: Bool
    private var hasComposerFocus: Bool { focused != nil || instructing || linking || model.timePicker != nil }

    private var style: MailComposerBoxStyle { navigation.dock?.mode == .full ? .full : .docked }

    private var actions: MailComposerActions {
        MailComposerActions(session: session, model: model, assistant: assistant,
                            focused: $focused, linking: $linking, confirmingDiscard: $confirmingDiscard)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: rowSpacing) {
            handle
            VStack(alignment: .leading, spacing: rowSpacing) {
                MailComposerFields(session: session, model: model, assistant: assistant,
                                   focused: $focused, linking: $linking,
                                   compactRecipients: true, showsSubject: model.host == nil,
                                   showsSignatureAndQuote: style == .full)
                if model.allowsScheduling { MailSendLaterPanel(model: model) }
            }
                .frame(minHeight: style == .full ? 0 : nil, maxHeight: style == .full ? .infinity : nil, alignment: .top)
                .clipShape(MailComposerFieldsBounds(clips: style == .full))
            MailDivider(axis: .horizontal)
            footer
        }
        .disabled(model.isResolving)
        .mailComposerAssistant(session: session, model: model, assistant: assistant)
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

    private var rowSpacing: CGFloat { style == .docked ? DS.Space.xs : DS.Space.s }

    static var surface: Color {
        #if os(iOS)
        Color(uiColor: .systemBackground)
        #else
        Color(nsColor: .textBackgroundColor)
        #endif
    }

    private var handle: some View {
        HStack(spacing: DS.Space.s) {
            ZStack(alignment: .leading) {
                Color.clear
                    .frame(height: 1)
                    .accessibilityHidden(true)
                if style == .docked, model.showsFrom {
                    dockedFromMenu
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            dragHandle
            expandButton
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.top, DS.Space.s)
    }

    private var dragHandle: some View {
        Capsule()
            .fill(Color.secondary.opacity(0.45))
            .frame(width: 36, height: 5)
            .frame(width: 44, height: 22)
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
            .accessibilityAction(named: "Put away") { actions.requestClose() }
    }

    private var expandButton: some View {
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

    private var dockedFromMenu: some View {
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
            HStack(spacing: DS.Space.hair) {
                Text(model.from?.address ?? "")
                    .font(.footnote)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(.secondary)
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .disabled(model.isEditingDisabled)
        .accessibilityLabel(model.from.map { "From \($0.address)" } ?? "From")
        .accessibilityIdentifier(MailID.composerFrom)
        .help(model.from.map { "From \($0.address)" } ?? "From")
    }

    @ViewBuilder private var footer: some View {
        Group {
            if assistant.asking {
                MailComposerAssistantBar(session: session, model: model, assistant: assistant, instructing: $instructing) {
                    focused = .body
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DS.Space.xs) {
                        discardButton
                        writingTools
                        Spacer(minLength: DS.Space.s)
                        MailSendSplitButton(session: session, model: model)
                    }
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        HStack(spacing: 0) { writingTools; Spacer(minLength: 0) }
                        HStack(spacing: DS.Space.s) {
                            discardButton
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
        MailComposerTools(files: model.files, chords: model.chords, format: model.format, isReadOnly: model.isEditingDisabled).disabled(model.isEditingDisabled)
        if MailDraftAssistant.isAvailable {
            Button {
                assistant.beginAsking()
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
            .disabled(model.isEditingDisabled)
            .accessibilityLabel("Write with Banana")
            .accessibilityIdentifier(MailID.composerAssistant)
        }
    }

    private var discardButton: some View {
        Button { session.discardComposer() } label: {
            Image(systemName: "trash")
                .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .composerShortcut(",", [.command, .shift])
        .accessibilityLabel("Discard draft")
        .accessibilityIdentifier(MailID.discard)
        .disabled(!model.canDiscard)
        .help("Discard draft (\u{21E7}\u{2318},)")
    }

    private var keys: some View {
        Button("", action: { actions.escape() })
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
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
        session.sendWillArchive(model, thenDone: true)
    }

    private var sendTitle: String {
        if model.schedule != nil { return MailScheduleCopy.schedule }
        return archives ? "Send and archive" : "Send"
    }

    private func schedule() {
        beforeLater?()
        model.toggleTimePicker()
    }

    private var canSend: Bool { model.isReady && !model.hasNothingToSay }

    private var archives: Bool { session.sendWillArchive(model, thenDone: navigation.archiveOnSend) }

    var body: some View {
        HStack(spacing: 0) {
            Button { session.sendComposer() } label: {
                HStack(spacing: DS.Space.xs) {
                    Text(model.schedule == nil ? "Send" : MailScheduleCopy.schedule)
                        .font(.body.weight(.semibold))
                    if archives {
                        Image(systemName: "archivebox")
                            .font(.body.weight(.semibold))
                            .imageScale(.small)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, DS.Space.l)
                .padding(.trailing, canChooseArchive || model.allowsScheduling ? DS.Space.m : DS.Space.l)
                .frame(minHeight: DS.Mail.header)
                .contentShape(Rectangle())
            }
            .buttonStyle(MailSendCapsulePartStyle())
            .composerShortcut(.return, .command)
            .disabled(!canSend)
            .accessibilityLabel(Text(sendTitle))
            .accessibilityIdentifier(sendIdentifier)
            .help("\(sendTitle) (⌘Return)")
            if canChooseArchive || model.allowsScheduling {
                Rectangle().fill(canSend ? Color.white.opacity(0.6) : Color.primary.opacity(DS.Tint.soft)).frame(width: 1, height: 22)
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
                    .disabled(!model.isReady)
                    .accessibilityLabel("Send options")
                    .accessibilityValue(Text(sendTitle))
                    .accessibilityIdentifier(sendIdentifier + ".options")
                } else {
                    Button(action: schedule) { chevron }
                        .buttonStyle(.plain)
                        .disabled(!model.isReady)
                        .accessibilityLabel(MailScheduleCopy.sendLater)
                        .accessibilityIdentifier(laterIdentifier)
                }
            }
        }
        .foregroundStyle(canSend ? Color.white : DS.Palette.quietText)
        .background(canSend ? DS.Palette.accent : Color.primary.opacity(DS.Tint.wash), in: Capsule())
        .overlay {
            if !canSend { Capsule().strokeBorder(Color.primary.opacity(DS.Tint.soft)) }
        }
        .background {
            if canChooseArchive {
                Button("") { session.sendComposer(thenDone: true) }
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
        .fixedSize()
    }

    private var chevronForeground: Color {
        if canSend { return .white }
        return model.isReady ? .primary : DS.Palette.quietText
    }

    private var chevron: some View {
        Image(systemName: "chevron.down")
            .font(.footnote.weight(.bold))
            .foregroundStyle(chevronForeground)
            .frame(minWidth: DS.Row.minHeight, minHeight: DS.Mail.header)
            .contentShape(Rectangle())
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

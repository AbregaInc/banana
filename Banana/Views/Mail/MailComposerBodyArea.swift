#if !BANANA_PUBLIC
import SwiftUI
import QuickLook
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct MailComposerBodyArea: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    @ObservedObject private var formatModel: MailComposerFormat
    var focused: FocusState<MailComposerModel.Field?>.Binding
    let toolsBelow: Bool

    @State private var selection = AttributedTextSelection()
    @State private var format = MailFormatState()
    @State private var lines = 1
    @MailFormatBarVisibility private var showsBar: Bool
    @Binding var linking: Bool
    @State private var chordOwner = UUID()

    init(session: MailSession, model: MailComposerModel, focused: FocusState<MailComposerModel.Field?>.Binding,
         linking: Binding<Bool>, toolsBelow: Bool) {
        self.session = session
        self.model = model
        self.focused = focused
        _linking = linking
        self.toolsBelow = toolsBelow
        _formatModel = ObservedObject(wrappedValue: model.format)
        _selection = State(initialValue: model.format.bodySelection)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            MailRichEditor(model: model, focused: focused, selection: $selection, lines: lines, direction: formatModel.direction)
                .id(MailComposerModel.Field.body)
            MailAttachmentChips(session: session, model: model, files: model.files)
            if toolsBelow {
                HStack(spacing: 0) {
                    MailComposerTools(model: model)
                    Spacer(minLength: 0)
                }
            }
            if showsBar || linking {
                MailFormatBar(state: format, linking: linking, linkText: $formatModel.linkText,
                              linkLabel: $formatModel.linkLabel, inserting: formatModel.insertingLink,
                              existing: formatModel.originalLink != nil, direction: $formatModel.direction,
                              act: act, applyLink: applyLink, removeLink: removeLink, cancelLink: cancelLink)
                    .id(MailID.formatBar)
            }
        }
        .background { keys }
        .modifier(MailFilePreview(files: model.files))
        .onChange(of: selection) { _, next in
            model.format.bodySelection = next
            refresh()
        }
        .onChange(of: model.rich) { _, _ in refresh() }
        .onChange(of: focused.wrappedValue) { _, field in
            model.format.bodyFocused = field == .body
        }
        .onChange(of: model.caretToEnd) { _, _ in
            guard focused.wrappedValue == .body else { return }
            selection = AttributedTextSelection(insertionPoint: model.rich.endIndex)
        }
        .sheet(item: $formatModel.scheduling, onDismiss: {
            formatModel.isPresentingSheet = false
            if !model.isEditingDisabled { focused.wrappedValue = .body }
        }) { choice in
            switch choice {
            case .link:
                NavigationStack {
                    BookingSettingsView().toolbar { SheetClose { formatModel.scheduling = nil } }
                }
                .toastHost()
            case .times:
                MailOfferTimesSheet(account: model.from?.account ?? model.draft?.account ?? "", sample: session.isSample) { text in
                    guard !model.isEditingDisabled else { return false }
                    if linking { selection = formatModel.linkTarget }
                    MailFormatting.insertTimes(text, in: &model.rich, selection: &selection)
                    linking = false
                    refresh()
                    return true
                }
            }
        }

        .onChange(of: formatModel.linkRequest) { _, _ in beginLink() }
        .onChange(of: formatModel.linkInsertion) { _, request in
            guard !model.isEditingDisabled, let request else { return }
            if linking { selection = formatModel.linkTarget }
            guard MailFormatting.insertLink(request.url, in: &model.rich, selection: &selection) else { return }
            linking = false
            refresh()
            focused.wrappedValue = .body
        }
        .onAppear {
            model.format.bodyFocused = focused.wrappedValue == .body
            refresh()
            #if os(macOS)
            registerChords()
            #endif
        }
        #if os(macOS)
        .onDisappear { model.chords.unregister(owner: chordOwner) }
        #endif
    }

    private var keys: some View {
        let inBody = focused.wrappedValue == .body
        return Group {
            Button("") { beginLink() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(!inBody || linking)
            #if os(iOS)
            Button("") { act(.paragraph(.number)) }
                .keyboardShortcut("7", modifiers: [.command, .shift]).disabled(!inBody)
            Button("") { act(.paragraph(.bullet)) }
                .keyboardShortcut("8", modifiers: [.command, .shift]).disabled(!inBody)
            Button("") { act(.paragraph(.quote)) }
                .keyboardShortcut("9", modifiers: [.command, .shift]).disabled(!inBody)
            Button("") { act(.listMove(.outdent)) }
                .keyboardShortcut("[", modifiers: .command).disabled(!inBody || !format.canOutdent)
            Button("") { act(.listMove(.indent)) }
                .keyboardShortcut("]", modifiers: .command).disabled(!inBody || !format.canIndent)
            Button("") { pastePlain() }
                .keyboardShortcut("v", modifiers: [.command, .shift]).disabled(!inBody)
            #endif
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    #if os(macOS)
    private func registerChords() {
        let chords = model.chords, owner = chordOwner
        func register(_ chord: MailComposerChord, _ run: @escaping () -> Void) {
            chords.register(chord, owner: owner) { if focused.wrappedValue == .body { run() } }
        }
        for trait in MailFormatting.Trait.allCases {
            register(.format(trait)) { act(.trait(trait)) }
        }
        for kind in [MailParagraphKind.number, .bullet, .quote] {
            register(.paragraph(kind)) { act(.paragraph(kind)) }
        }
        chords.register(.listMove(.indent), owner: owner, enabled: {
            focused.wrappedValue == .body && format.canIndent
        }) { act(.listMove(.indent)) }
        chords.register(.listMove(.outdent), owner: owner, enabled: {
            focused.wrappedValue == .body && format.canOutdent
        }) { act(.listMove(.outdent)) }
        register(.pastePlain) { pastePlain() }
    }
    #endif

    enum Action {
        case trait(MailFormatting.Trait)
        case paragraph(MailParagraphKind)
        case listMove(MailFormatting.ListMove)
        case link, clear, paste
    }

    private func act(_ action: Action) {
        switch action {
        case .trait(let trait):
            MailFormatting.toggle(trait, in: &model.rich, selection: &selection)
        case .listMove(let move):
            MailFormatting.moveList(move, in: &model.rich, selection: &selection)
        case .paragraph(let kind):
            MailFormatting.toggle(kind, in: &model.rich, selection: &selection)
        case .clear:
            MailFormatting.clearFormatting(in: &model.rich, selection: &selection)
        case .paste:
            pastePlain()
            return
        case .link:
            beginLink()
            return
        }
        refresh()
        focused.wrappedValue = .body
    }

    private func refresh() {
        format = MailFormatting.state(of: model.rich, in: selection)
        lines = model.rich.characters.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
    }

    private func beginLink() {
        guard !linking, !model.isEditingDisabled else { return }
        let target = MailFormatting.linkTarget(in: model.rich, selection: selection)
        let words = MailFormatting.selectedText(model.rich, target)
        formatModel.linkTarget = target
        formatModel.linkSource = model.rich
        formatModel.linkLabel = ""
        formatModel.insertingLink = !MailFormatting.hasSelectedText(model.rich, target)
        formatModel.originalLink = MailFormatting.state(of: model.rich, in: target).link
        if let existing = formatModel.originalLink {
            formatModel.linkText = existing.absoluteString
            linking = true
        } else if MailFormatting.looksLikeAnAddress(words), let url = MailFormatting.link(from: words) {
            MailFormatting.setLink(url, in: &model.rich, selection: &selection)
            refresh()
        } else {
            formatModel.linkText = ""
            linking = true
        }
    }

    private func applyLink() {
        guard let url = MailFormatting.link(from: formatModel.linkText) else { return }
        finishLink(url)
    }

    private func removeLink() {
        finishLink(nil)
    }

    private func finishLink(_ url: URL?) {
        defer {
            linking = false
            focused.wrappedValue = .body
        }
        guard model.rich == formatModel.linkSource, !model.isEditingDisabled,
              url != nil || formatModel.originalLink != nil else { return }
        var target = formatModel.linkTarget
        MailFormatting.applyLink(url, label: formatModel.linkLabel, in: &model.rich, selection: &target)
        selection = target
        refresh()
    }

    private func cancelLink() {
        linking = false
        focused.wrappedValue = .body
    }

    private func pastePlain() {
        #if os(iOS)
        guard let text = UIPasteboard.general.string else { return }
        #else
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        #endif
        MailFormatting.pastePlain(text, in: &model.rich, selection: &selection)
        focused.wrappedValue = .body
        refresh()
    }
}

private struct MailRichEditor: View {
    @ObservedObject var model: MailComposerModel
    var focused: FocusState<MailComposerModel.Field?>.Binding
    @Binding var selection: AttributedTextSelection
    let lines: Int
    let direction: MailComposerFormat.Direction
    @Environment(\.layoutDirection) private var interface
    @ScaledMetric(relativeTo: MailRichText.editorStyle) private var lineHeight = DS.Space.xl
    @Environment(\.mailComposerBox) private var box
    @State private var written: CGFloat = 0

    private var text: Binding<AttributedString> {
        Binding(get: { model.rich }, set: { new in if new != model.rich { model.rich = new } })
    }

    private var height: CGFloat {
        min(max(DS.Mail.composerBodyMin, lineHeight * CGFloat(lines + 1)), DS.Mail.composerBodyMax)
    }

    private var minimumHeight: CGFloat {
        #if os(iOS)
        let minimumLines = box == .full ? MailComposerBoxStyle.dockedLines : 2
        return lineHeight * CGFloat(minimumLines) + MailComposerBoxStyle.editorInset
        #else
        return lineHeight + MailComposerBoxStyle.editorInset
        #endif
    }

    private var measuredText: String {
        #if os(iOS)
        String(model.rich.characters) + " \n "
        #else
        String(model.rich.characters) + " "
        #endif
    }

    var body: some View {
        sized(TextEditor(text: text, selection: $selection)
            .attributedTextFormattingDefinition(MailBodyFormatting())
            .focused(focused, equals: .body)
            .font(MailRichText.editorFont)
            .writingDirection(strategy: direction == .automatic ? .contentBased : .layoutBased)
            .multilineTextAlignment(strategy: .writingDirectionBased)
            .environment(\.layoutDirection, direction.layout(in: interface))
            .scrollContentBackground(.hidden)
            .background {
                MailListLayout(text: model.rich)
                    .environment(\.layoutDirection, direction.layout(in: interface))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, -MailComposerBoxStyle.lineFragmentPadding))
            .accessibilityLabel("Message")
            .accessibilityIdentifier(MailID.composerBody)
            .onChange(of: model.rich) { old, _ in
                MailFormatting.continueAfterReturn(from: old, text: &model.rich, selection: &selection)
            }
    }

    @ViewBuilder private func sized(_ editor: some View) -> some View {
        switch box {
        case nil:
            editor.frame(minHeight: height, maxHeight: DS.Mail.composerBodyMax)
        case .full?:
            editor.frame(minHeight: minimumHeight, maxHeight: .infinity)
        case .docked?:
            editor
                .frame(height: max(minimumHeight, written))
                .background(alignment: .topLeading) {
                    Text(measuredText)
                        .font(MailRichText.editorFont)
                        .lineLimit(MailComposerBoxStyle.dockedLines)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, MailComposerBoxStyle.editorInset / 2)
                        .hidden()
                        .accessibilityHidden(true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { written = $0 }
                }
        }
    }
}

private struct MailFilePreview: ViewModifier {
    @ObservedObject var files: MailComposerFiles

    func body(content: Content) -> some View {
        content.quickLookPreview($files.preview)
    }
}

private struct MailFormatBar: View {
    let state: MailFormatState
    let linking: Bool
    @Binding var linkText: String
    @Binding var linkLabel: String
    let inserting: Bool
    let existing: Bool
    @Binding var direction: MailComposerFormat.Direction
    let act: (MailComposerBodyArea.Action) -> Void
    let applyLink: () -> Void
    let removeLink: () -> Void
    let cancelLink: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            if linking {
                MailLinkEditor(linkText: $linkText, linkLabel: $linkLabel, inserting: inserting, existing: existing,
                               applyLink: applyLink, removeLink: removeLink, cancelLink: cancelLink)
                    .id(MailID.formatLinkField)
            } else {
                MailFlowLayout(spacing: 0) {
                    HStack(spacing: 0) {
                        tool("bold", "Bold (\u{2318}B)", on: state.bold, MailID.formatBold) { act(.trait(.bold)) }
                        tool("italic", "Italic (\u{2318}I)", on: state.italic, MailID.formatItalic) { act(.trait(.italic)) }
                        tool("underline", "Underline (\u{2318}U)", on: state.underline, MailID.formatUnderline) {
                            act(.trait(.underline))
                        }
                        tool("link", "Link (\u{2318}K)", on: state.link != nil, MailID.formatLink) { act(.link) }
                        if isList { quoteTool }
                    }
                    HStack(spacing: 0) {
                        listTools
                        if !isList { quoteTool }
                        formattingMenu
                    }
                }
                .environment(\.layoutDirection, DS.Mail.composerControlDirection)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.formatBar)
    }

    private var isList: Bool { state.paragraph == .bullet || state.paragraph == .number }

    private var listTools: some View {
        HStack(spacing: 0) {
            tool("list.bullet", "Bulleted list (\u{21E7}\u{2318}8)", on: state.paragraph == .bullet,
                 MailID.formatBullets) { act(.paragraph(.bullet)) }
            tool("list.number", "Numbered list (\u{21E7}\u{2318}7)", on: state.paragraph == .number,
                 MailID.formatNumbers) { act(.paragraph(.number)) }
            if isList {
                tool("decrease.indent", "Decrease indent (\u{2318}[)", on: false,
                     MailID.formatOutdent) { act(.listMove(.outdent)) }
                    .disabled(!state.canOutdent)
                tool("increase.indent", "Increase indent (\u{2318}])", on: false,
                     MailID.formatIndent) { act(.listMove(.indent)) }
                    .disabled(!state.canIndent)
            }
        }
        .contentShape(Rectangle())
        #if os(iOS)
        .highPriorityGesture(DragGesture(minimumDistance: 24).onEnded { value in
            guard let move = MailFormatting.ListMove.swipe(value.translation),
                  move == .indent ? state.canIndent : state.canOutdent else { return }
            act(.listMove(move))
        }, isEnabled: isList)
        #endif
    }

    private var quoteTool: some View {
        tool("text.quote", "Quote (\u{21E7}\u{2318}9)", on: state.paragraph == .quote,
             MailID.formatQuote) { act(.paragraph(.quote)) }
    }

    private func tool(_ symbol: String, _ label: String, on: Bool, _ identifier: String,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            MailComposerGlyph(artwork: .symbol(symbol))
                .dynamicTypeSize(...DS.Typeface.gridLargest)
                .foregroundStyle(on ? Color.primary : DS.Palette.quietText)
                .frame(width: DS.Row.iconTile, height: DS.Row.iconTile)
                .background(on ? Color.primary.opacity(DS.Tint.subtle) : .clear,
                            in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                .frame(minWidth: DS.Mail.oneLineRow, minHeight: DS.Mail.oneLineRow)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(identifier)
        .help(label)
    }

    private var formattingMenu: some View {
        Menu {
            Button { act(.clear) } label: {
                Label("Clear formatting", systemImage: "eraser")
            }
            .disabled(!state.hasSelection)
            Button { act(.paste) } label: {
                Label("Paste as plain text", systemImage: "doc.on.clipboard")
            }
            Section("Writing direction") {
                directionPicker
            }
        } label: {
            MailComposerGlyph(artwork: .symbol("ellipsis.circle"))
                .dynamicTypeSize(...DS.Typeface.gridLargest)
                .foregroundStyle(DS.Palette.quietText)
                .frame(minWidth: DS.Mail.oneLineRow, minHeight: DS.Mail.oneLineRow)
                .contentShape(Rectangle())
        }
        .mailComposerMenu()
        .buttonStyle(.plain)
        .accessibilityLabel("More formatting")
        .accessibilityValue(Text(direction.rawValue))
        .help("Clear formatting, paste plain text or change writing direction")
    }

    private var directionPicker: some View {
        Picker("Writing direction", selection: $direction) {
            ForEach(MailComposerFormat.Direction.allCases, id: \.self) { choice in
                Text(choice.rawValue).tag(choice)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

private struct MailLinkEditor: View {
    @Binding var linkText: String
    @Binding var linkLabel: String
    let inserting: Bool
    let existing: Bool
    let applyLink: () -> Void
    let removeLink: () -> Void
    let cancelLink: () -> Void
    @State private var confirming = false
    @State private var overridingMissing = false
    @State private var checking: URL?
    @State private var status: MailLinkStatus?
    @FocusState private var linkFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSize
    #endif

    var body: some View {
        let url = MailFormatting.link(from: linkText)
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            if inserting {
                TextField("Display text (optional)", text: $linkLabel)
                    .textFieldStyle(.plain)
                    .font(MailRichText.editorFont)
                    .padding(.horizontal, DS.Space.s)
                    .frame(minHeight: DS.Mail.oneLineRow)
                    .background(Color.primary.opacity(DS.Tint.subtle),
                                in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                    .onSubmit { linkFocused = true }
                    .accessibilityIdentifier(MailID.formatLinkField + ".label")
            }
            field(url)
            if url == nil && !linkText.isEmpty {
                notice("Enter a web or email address.", symbol: "exclamationmark.circle")
            } else if let status {
                notice(status.title, symbol: status == .missing ? "exclamationmark.triangle" : "info.circle")
            }
        }
        .onChange(of: linkText) { _, _ in
            checking = nil
            status = nil
            confirming = false
            overridingMissing = false
        }
        .alert("Check this link?", isPresented: $confirming, presenting: url) { target in
            Button("Cancel", role: .cancel) {}
            Button("Check") { checking = target }
        } message: { target in
            Text("This contacts \(target.host() ?? "") without signing in. One-time links may be used up.")
        }
        .alert("Use this link anyway?", isPresented: $overridingMissing) {
            Button("Edit link", role: .cancel) { linkFocused = true }
            Button("Use anyway", action: applyLink)
        } message: {
            Text("The site reported that the page couldn’t be found.")
        }
        .task(id: checking) {
            guard let target = checking, target == url else { return }
            status = nil
            let result = await MailLinkProbe.check(target)
            guard !Task.isCancelled, checking == target, MailFormatting.link(from: linkText) == target else { return }
            checking = nil
            status = result
            AccessibilityNotification.Announcement(result.title).post()
        }
    }

    private func submit() {
        guard checking == nil else { return }
        if status == .missing {
            overridingMissing = true
        } else {
            applyLink()
        }
    }

    private func notice(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(DS.Mail.composerFieldFont)
            .foregroundStyle(DS.Mail.composerDetail)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(MailID.formatLinkField + ".status")
    }

    private func field(_ url: URL?) -> some View {
        #if os(iOS)
        let stacked = horizontalSize == .compact || typeSize >= .xxLarge
        #else
        let stacked = typeSize >= .xxLarge
        #endif
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .trailing, spacing: DS.Space.xs))
                             : AnyLayout(HStackLayout(spacing: DS.Space.s))
        return layout {
            TextField("Link address", text: $linkText)
                .textFieldStyle(.plain)
                .focused($linkFocused)
                .onSubmit(submit)
                .font(MailRichText.editorFont)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .autocorrectionDisabled()
                .padding(.horizontal, DS.Space.s)
                .frame(minHeight: DS.Mail.oneLineRow)
                .background(Color.primary.opacity(DS.Tint.subtle),
                            in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                .accessibilityIdentifier(MailID.formatLinkField)
            HStack(spacing: DS.Space.xs) {
                Button(action: cancelLink) {
                    Image(systemName: "xmark").foregroundStyle(DS.Palette.quietText).mailSymbolTarget()
                }
                    .accessibilityLabel("Cancel")
                    .accessibilityIdentifier(MailID.formatLinkField + ".cancel")
                if stacked { Spacer(minLength: 0) }
                if let url, url.scheme?.lowercased() != "mailto" {
                    Button { confirming = true } label: {
                        if checking != nil {
                            ProgressView().controlSize(.small).mailSymbolTarget()
                        } else if typeSize >= .xxLarge {
                            Image(systemName: "globe").mailSymbolTarget()
                        } else {
                            Text("Check").frame(minWidth: DS.Mail.controlTarget, minHeight: DS.Mail.controlTarget)
                                .contentShape(Rectangle())
                        }
                    }
                    .accessibilityLabel(checking == nil ? "Check link" : "Checking link")
                    .accessibilityIdentifier(MailID.formatLinkField + ".check")
                    .help("Check link")
                    .disabled(checking != nil)
                }
                if existing {
                    Button(action: removeLink) {
                        if typeSize >= .xxLarge || stacked {
                            Image(systemName: "minus.circle").mailSymbolTarget()
                        } else {
                            Text("Remove").frame(minHeight: DS.Mail.controlTarget).contentShape(Rectangle())
                        }
                    }
                    .accessibilityLabel("Remove link")
                }
                Button(action: submit) {
                    Text(existing ? "Save" : "Add").fontWeight(.semibold)
                        .foregroundStyle(.tint)
                        .frame(minWidth: DS.Mail.controlTarget, minHeight: DS.Mail.controlTarget)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(existing ? "Save link" : "Add link")
                .disabled(url == nil || checking != nil)
            }
            .font(.callout)
            .fixedSize(horizontal: !stacked, vertical: true)
        }
        .buttonStyle(.plain)
        .task {
            linkFocused = true
            await MailCaretChase.run(isWanted: { !Task.isCancelled }, isThere: { linkFocused },
                                     ask: { linkFocused = true }, landed: {})
        }
    }
}

final class MailLinkProbe: NSObject, URLSessionTaskDelegate {
    static func check(_ url: URL) async -> MailLinkStatus {
        guard let request = MailFormatting.linkCheckRequest(for: url) else { return .unknown }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 8
        let session = URLSession(configuration: config, delegate: MailLinkProbe(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return .unknown }
        return MailLinkStatus(code: http.statusCode)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
#endif

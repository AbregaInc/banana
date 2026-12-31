#if !BANANA_PUBLIC
import SwiftUI
#if os(macOS)
import AppKit
#endif

struct MailRecipientsView: View {
    @ObservedObject var model: MailComposerModel
    var focused: FocusState<MailComposerModel.Field?>.Binding
    var compact = false
    var writing: MailRecipientSummary? = nil
    @Environment(\.mailComposerBox) private var box
    @Environment(\.dynamicTypeSize) private var typeSize

    private var summary: MailRecipientSummary? {
        if let writing { return writing }
        #if os(iOS)
        guard compact, box == .docked, model.host != nil, model.replyStyle != .forward else { return nil }
        return model.recipientSummary(focused: focused.wrappedValue)
        #else
        return nil
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Mail.composerFieldSpacing(typeSize)) {
            if model.showsFrom, box == nil || !model.showsFromInHeader(accessibilitySize: typeSize.isAccessibilitySize) {
                MailFromRow(model: model)
            } else if model.identityNotice == .sender {
                MailIdentityWarning(notice: .sender)
            }
            if let summary {
                MailRecipientSummaryRow(model: model, summary: summary, writing: writing != nil)
            } else {
                MailRecipientRowLayout(stacked: typeSize >= .xxLarge) {
                    ForEach(MailRecipientField.all, id: \.self) { field in
                        if model.shows(field) {
                            MailRecipientRow(model: model, field: field, focused: focused, compact: compact)
                            if model.suggestionField == field, !model.suggestions.isEmpty {
                                MailSuggestionList(model: model)
                                    .layoutValue(key: MailRecipientCell.self, value: .suggestions)
                            }
                        }
                    }
                }
            }
        }
        .background { MailRecipientShortcuts(model: model) }
        #if os(macOS)
        .onChange(of: model.caretToEnd) { _, _ in
            guard focused.wrappedValue == .to || focused.wrappedValue == .cc || focused.wrappedValue == .bcc else { return }
            DispatchQueue.main.async {
                guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
                let end = (editor.string as NSString).length
                editor.setSelectedRange(NSRange(location: end, length: 0))
            }
        }
        #endif
    }
}

private struct MailCopyReveal: View {
    @ObservedObject var model: MailComposerModel
    var summarized = false

    var body: some View {
        let missing = model.hiddenCopies(summarized: summarized)
        if let first = missing.first {
            Button { model.revealCopies(summarized: summarized) } label: {
                HStack(spacing: DS.Space.hair) {
                    Image(systemName: "plus").imageScale(.small)
                    Text(missing.map(\.label).joined(separator: "/"))
                }
                    .font(DS.Mail.composerFieldFont)
                    .foregroundStyle(DS.Palette.quietText)
                    .fixedSize()
                    .frame(minWidth: DS.Mail.controlTarget, minHeight: DS.Mail.controlTarget, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add " + missing.map(\.label).joined(separator: " and "))
            .accessibilityIdentifier(MailID.composerReveal(first.label))
            .help(missing.map { "\($0.label) (⇧⌘\($0 == .cc ? "C" : "B"))" }.joined(separator: ", "))
        }
    }
}

private enum MailRecipientCell: LayoutValueKey {
    case label, empty, addresses, summary, copies, suggestions
    static let defaultValue = Self.label
}

private struct MailRecipientRowLayout: Layout {
    private struct Row {
        let label: LayoutSubview
        let entry: LayoutSubview
        let copies: LayoutSubview?
        let suggestions: LayoutSubview?
        var title: CGSize
        let end: CGSize
        let minimum: CGFloat
        let gap: CGFloat
    }

    let stacked: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width, subviews: subviews, origin: nil)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = arrange(width: bounds.width, subviews: subviews, origin: bounds.origin)
    }

    private func arrange(width: CGFloat?, subviews: Subviews, origin: CGPoint?) -> CGSize {
        var columns = MailRecipientRowFrames.Columns()
        var rows = [Row]()
        for index in subviews.indices where subviews[index][MailRecipientCell.self] == .label {
            let label = subviews[index]
            let cells = subviews.dropFirst(index + 1).prefix { $0[MailRecipientCell.self] != .label }
            guard let entry = cells.first else { continue }
            let copies = cells.first { $0[MailRecipientCell.self] == .copies }
            let suggestions = cells.first { $0[MailRecipientCell.self] == .suggestions }
            let intrinsic = label.sizeThatFits(.unspecified)
            let title = intrinsic.width > (width ?? .infinity)
                ? label.sizeThatFits(ProposedViewSize(width: width, height: nil)) : intrinsic
            let end = copies?.sizeThatFits(.unspecified) ?? .zero
            let content = entry[MailRecipientCell.self]
            let gap = content == .summary ? DS.Space.s : DS.Mail.composerColumnGap
            var minimum = DS.Mail.composerTyping
            if !stacked {
                if content == .summary { minimum = min(minimum, entry.sizeThatFits(.unspecified).width) }
                if content == .addresses {
                    minimum = MailRecipientRowFrames.inlineMinimum(
                        ideal: entry.sizeThatFits(.zero).width, typing: minimum,
                        target: DS.Mail.controlTarget, gap: DS.Space.xs
                    )
                }
            }
            columns.include(label: title.width, minimum: minimum, copies: end.width, gap: gap)
            rows.append(Row(label: label, entry: entry, copies: copies, suggestions: suggestions,
                            title: title, end: end, minimum: minimum, gap: gap))
        }
        let below = stacked || columns.stacks(in: width)
        var size = CGSize.zero
        for var row in rows {
            if below && size.height > 0 { size.height += DS.Space.xs }
            if !below { row.title.width = columns.label }
            let frames = MailRecipientRowFrames(width: width, label: row.title, copies: row.end,
                                                minimum: row.minimum, target: DS.Mail.controlTarget, gap: row.gap,
                                                stacked: below) { space in
                row.entry.sizeThatFits(ProposedViewSize(width: space, height: nil))
            }
            func place(_ view: LayoutSubview?, at frame: CGRect) {
                guard let origin else { return }
                view?.place(at: CGPoint(x: origin.x + frame.minX, y: origin.y + size.height + frame.minY),
                            proposal: ProposedViewSize(frame.size))
            }
            place(row.label, at: frames.label)
            place(row.entry, at: frames.entry)
            place(row.copies, at: frames.copies)
            size.width = max(size.width, frames.size.width)
            size.height += frames.size.height
            if let suggestions = row.suggestions {
                let indent = max(0, frames.entry.minX - (stacked ? 0 : DS.Mail.suggestionInset))
                let measured = suggestions.sizeThatFits(ProposedViewSize(width: width.map { max(0, $0 - indent) }, height: nil))
                place(suggestions, at: CGRect(origin: CGPoint(x: indent, y: 0), size: measured))
                size.width = max(size.width, indent + measured.width)
                size.height += measured.height
            }
        }
        return size
    }
}

private struct MailRecipientSummaryRow: View {
    @ObservedObject var model: MailComposerModel
    let summary: MailRecipientSummary
    let writing: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        MailRecipientRowLayout(stacked: typeSize >= .xxLarge) {
            if model.replyStyle != nil {
                MailReplyStyleMenu(model: model)
            } else if writing {
                Text("To")
                    .font(DS.Mail.composerFieldFont)
                    .foregroundStyle(DS.Palette.quietText)
                    .fixedSize()
            } else {
                MailRowLabel(text: "To")
            }
            Button { model.askForFocus(.to) } label: {
                HStack(spacing: DS.Space.xs) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: DS.Space.s) {
                            name.lineLimit(1).fixedSize()
                            if !summary.counts.isEmpty { counts.fixedSize() }
                        }
                        VStack(alignment: .leading, spacing: DS.Space.hair) {
                            name.lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            if !summary.counts.isEmpty { counts.fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                    #if !os(macOS)
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DS.Palette.quietText)
                    #endif
                }
                .frame(maxWidth: .infinity, minHeight: DS.Mail.controlTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit recipients")
            .accessibilityValue(Text(summary.spoken))
            .accessibilityIdentifier(MailID.composerRecipients)
            .layoutValue(key: MailRecipientCell.self, value: .summary)
            if !writing {
                MailCopyReveal(model: model, summarized: true)
                    .layoutValue(key: MailRecipientCell.self, value: .copies)
            }
        }
    }

    private var name: some View {
        summary.first.chipLines.primaryText.font(DS.Mail.composerFieldFont).truncationMode(.middle)
    }

    private var counts: some View {
        Text(summary.counts).font(DS.Mail.composerFieldFont).foregroundStyle(DS.Palette.quietText)
    }
}

private struct MailRecipientShortcuts: View {
    @ObservedObject var model: MailComposerModel

    var body: some View {
        Group {
            Button("") { model.reveal(.to) }.composerShortcut("o", [.command, .shift])
            Button("") { model.reveal(.cc) }.composerShortcut("c", [.command, .shift])
            Button("") { model.reveal(.bcc) }.composerShortcut("b", [.command, .shift])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

struct MailRowLabel: View {
    let text: String
    @ScaledMetric(relativeTo: .footnote) private var width = DS.Mail.composerLabel

    var body: some View {
        Text(text)
            .font(DS.Mail.composerFieldFont)
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(DS.Palette.quietText)
            .frame(minWidth: width, alignment: .leading)
    }
}

struct MailRowIndent: ViewModifier {
    @ScaledMetric(relativeTo: .footnote) private var width = DS.Mail.composerLabel
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content.padding(.leading, typeSize >= .xxLarge ? 0 : width + DS.Mail.composerColumnGap)
    }
}

private struct MailRecipientRow: View {
    @ObservedObject var model: MailComposerModel
    let field: MailRecipientField
    var focused: FocusState<MailComposerModel.Field?>.Binding
    var compact = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .footnote) private var labelWidth = DS.Mail.composerLabel

    var body: some View {
        let people = model.people(in: field)
        Group {
            if compact, field == .to, model.replyStyle != nil {
                MailReplyStyleMenu(model: model)
                    .frame(minWidth: typeSize >= .xxLarge ? nil : labelWidth, alignment: .leading)
            } else {
                MailRowLabel(text: field.label)
            }
            MailFlowLayout(spacing: 0, rowSpacing: DS.Mail.recipientRowSpacing, trailingMinimum: compact && !typeSize.isAccessibilitySize ? typingWidth : 0) {
                ForEach(people, id: \.address) { person in
                    MailRecipientChip(model: model, person: person)
                }
                typing.id(field.field)
            }
            .layoutValue(key: MailRecipientCell.self, value: people.isEmpty ? .empty : .addresses)
            if field == model.copyRevealRow {
                if compact {
                    MailCopyReveal(model: model)
                        .layoutValue(key: MailRecipientCell.self, value: .copies)
                } else {
                    MailRevealWords(model: model)
                        .layoutValue(key: MailRecipientCell.self, value: .copies)
                }
            }
        }
    }

    private var typingWidth: CGFloat {
        compact ? max(DS.Mail.composerTypingCompact, DS.Mail.controlTarget) : DS.Mail.composerTyping
    }

    private var textBinding: Binding<String> {
        switch field {
        case .to: $model.toText
        case .cc: $model.ccText
        case .bcc: $model.bccText
        }
    }

    private var typing: some View {
        TextField(field == .to && model.people(in: .to).isEmpty ? "Add recipient" : "", text: textBinding)
            .textFieldStyle(.plain)
            .font(DS.Mail.composerFieldFont)
            .autocorrectionDisabled(true)
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.emailAddress)
            #endif
            .focused(focused, equals: field.field)
            .frame(minWidth: typingWidth, idealWidth: compact && model.text(of: field).isEmpty ? typingWidth : nil,
                   minHeight: DS.Mail.controlTarget)
            .contentShape(Rectangle())
            .layoutValue(key: MailFlowFills.self, value: true)
            .onSubmit { model.acceptHighlightedOrCommit(field) }
            .onKeyPress(.downArrow) {
                guard model.suggestionField == field, !model.suggestions.isEmpty else { return .ignored }
                model.moveHighlight(by: 1)
                return .handled
            }
            .onKeyPress(.upArrow) {
                guard model.suggestionField == field, !model.suggestions.isEmpty else { return .ignored }
                model.moveHighlight(by: -1)
                return .handled
            }
            .onKeyPress(.tab) {
                guard !model.suggestions.isEmpty, model.suggestionField == field else { return .ignored }
                model.acceptHighlightedOrCommit(field)
                return .handled
            }
            .onKeyPress(.delete) {
                guard model.text(of: field).isEmpty, !model.people(in: field).isEmpty else { return .ignored }
                model.removeLastRecipient(from: field)
                return .handled
            }
            .accessibilityLabel(field.label)
            .accessibilityIdentifier(identifier)
    }

    private var identifier: String {
        switch field {
        case .to: MailID.composerTo
        case .cc: MailID.composerCc
        case .bcc: MailID.composerBcc
        }
    }
}

struct MailReplyStyleMenu: View {
    @ObservedObject var model: MailComposerModel

    static func label(_ style: MailReplyStyle, same: Bool) -> String { style.label(sameAsReply: same) }

    var body: some View {
        let style = model.replyStyle ?? .replyAll
        let same = model.replyAllIsReply
        Menu {
            if !same {
                choice("Reply all", .replyAll, current: style)
                choice("Reply", .reply, current: style)
            } else {
                choice("Reply", style == .forward ? .replyAll : style, current: style == .forward ? .forward : style)
            }
            choice("Forward", .forward, current: style)
        } label: {
            HStack(spacing: DS.Space.hair) {
                Text(Self.label(style, same: same))
                    .font(DS.Mail.composerFieldFont)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .imageScale(.small)
            }
            .foregroundStyle(DS.Palette.quietText)
            .frame(minWidth: DS.Mail.controlTarget, minHeight: DS.Mail.controlTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .mailComposerMenu()
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: true)
        .disabled(!model.isReady || model.isChangingIdentity || model.isSwitchingReply)
        .accessibilityLabel(Self.label(style, same: same))
        .accessibilityIdentifier(MailID.composerReplyStyle)
    }

    private func choice(_ title: String, _ value: MailReplyStyle, current: MailReplyStyle) -> some View {
        Toggle(title, isOn: Binding(
            get: { value == current },
            set: { if $0 { model.switchReply(to: value) } }
        ))
        .accessibilityIdentifier(MailID.composerReplyStyleChoice(title))
    }
}

private struct MailRevealWords: View {
    @ObservedObject var model: MailComposerModel

    var body: some View {
        HStack(spacing: DS.Space.s) {
            ForEach(model.hiddenRows, id: \.self) { field in
                Button { model.reveal(field) } label: {
                    Text(field.label)
                        .frame(minWidth: DS.Mail.controlTarget, minHeight: DS.Mail.controlTarget)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .font(DS.Mail.composerFieldFont)
                    .foregroundStyle(DS.Palette.quietText)
                    .accessibilityIdentifier(MailID.composerReveal(field.label))
                    .help("\(field.label) (\u{21E7}\u{2318}\(field == .cc ? "C" : "B"))")
            }
        }
        .fixedSize()
    }
}

private struct MailRecipientChip: View {
    @ObservedObject var model: MailComposerModel
    let person: MailPerson
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 0) {
            Button { model.edit(person) } label: {
                person.chipLines.primaryText
                    .font(DS.Mail.composerFieldFont)
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 3)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, DS.Space.xs)
                    .padding(.vertical, DS.Mail.recipientTextPadding)
                    .frame(minWidth: DS.Mail.controlTarget, minHeight: DS.Mail.controlTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(person.chipLines.spoken))
            .accessibilityHint("Edit address")
            Button { model.remove(person) } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.medium))
                    .imageScale(.small)
                    .foregroundStyle(DS.Palette.quietText)
                    .padding(.trailing, DS.Mail.recipientRemoveInset)
                    .mailSymbolTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(person.chipLines.spoken)")
        }
        .background { MailComposerTokenBackground(recipient: true, outlined: !person.isKnown) }
        .help(person.isKnown ? person.address : "\(person.address): not someone you have written to")
        .contextMenu {
            Button("Edit") { model.edit(person) }
            ForEach(MailRecipientField.all.filter { $0 != model.field(of: person) }, id: \.self) { field in
                Button("Move to \(field.label)") { model.move(person, to: field) }
            }
            Button("Copy address") { MailClipboard.copy(person.address) }
            Button("Remove", role: .destructive) { model.remove(person) }
        }
        .accessibilityIdentifier(MailID.chip(person.address))
    }
}

private extension MailAddressLines {
    var primaryText: Text { text(primary) }

    func text(_ value: String, query: String = "") -> Text {
        let result: Text
        if !query.isEmpty, let match = Self.match(in: value, query: query) {
            var marked = AttributedString(value)
            if let range = Range(match, in: marked) {
                marked[range].inlinePresentationIntent = .stronglyEmphasized
            }
            if value == address, let domain = marked.range(of: "@", options: .backwards) {
                marked.insert(AttributedString("\u{200B}"), at: domain.lowerBound)
            }
            result = Text(marked)
        } else {
            result = Text(verbatim: value == address ? wrappingAddress : value)
        }
        return value == address ? result.typesettingLanguage(Locale.Language(identifier: "zxx")) : result
    }
}

private struct MailAddressLabel: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let lines: MailAddressLines
    var suggestion = false
    var query = ""
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSize
    #endif

    private var stacked: Bool {
        #if os(iOS)
        if suggestion && horizontalSize == .compact { return true }
        #endif
        return typeSize.isAccessibilitySize
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !stacked {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) { parts }
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: DS.Space.hair) { parts }
                .fixedSize(horizontal: false, vertical: true)
        }
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(lines.spoken))
    }

    @ViewBuilder private var parts: some View {
        lines.text(lines.primary, query: query).font(DS.Mail.composerFieldFont)
        if let detail = lines.detail {
            lines.text(detail, query: detail == lines.address ? query : "")
                .font(DS.Mail.composerFieldFont)
                .foregroundStyle(DS.Mail.composerDetail)
        }
    }
}

private struct MailSuggestionList: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var model: MailComposerModel

    var body: some View {
        let query = model.text(of: model.suggestionField)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.suggestions.enumerated()), id: \.element.address) { index, person in
                let highlighted = index == model.highlighted
                let lines = MailAddressLines(name: person.name, address: person.address, fromTheirMail: person.fromTheirMail)
                Button { model.accept(person) } label: {
                    HStack(spacing: DS.Space.s) {
                        if typeSize < .xxLarge {
                            Monogram(initial: MailFace.initial(name: person.fromTheirMail ? nil : person.name, address: person.address),
                                     hue: MailFace.hue(person.address), size: DS.Mail.suggestionInitial)
                                .saturation(0.5)
                        }
                        MailAddressLabel(lines: lines, suggestion: true, query: query)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "return")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DS.Mail.composerDetail)
                            .opacity(highlighted && model.navigatingSuggestions ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, DS.Space.xs)
                    .padding(.horizontal, DS.Space.s)
                    .frame(minHeight: DS.Mail.oneLineRow)
                    .background(highlighted ? DS.Palette.selection : .clear,
                                in: RoundedRectangle(cornerRadius: DS.Radius.chip, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(lines.spoken))
                .accessibilityValue(highlighted ? "Highlighted" : "")
                .accessibilityIdentifier(MailID.suggestion(person.address))
                .padding(.horizontal, -DS.Space.s)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.composerSuggestions)
    }
}

private struct MailFromRow: View {
    @ObservedObject var model: MailComposerModel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: DS.Mail.composerColumnGap))
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            layout {
                MailRowLabel(text: "From")
                    .accessibilityHidden(true)
                Button { model.isChoosingFrom.toggle() } label: {
                    HStack(spacing: DS.Space.xs) {
                        if let from = model.from {
                            MailAddressLabel(lines: .init(name: from.name, address: from.address))
                        }
                        Spacer(minLength: 0)
                        Image(systemName: model.isChoosingFrom ? "chevron.up" : "chevron.down")
                            .font(.caption).foregroundStyle(DS.Palette.quietText)
                    }
                    .padding(.vertical, DS.Space.xs)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: DS.Mail.controlTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(model.from.map { "From \($0.address)" } ?? "From")
                .accessibilityValue(model.isChoosingFrom ? "Expanded" : "Collapsed")
                .accessibilityAddTraits(model.isChoosingFrom && model.from != nil ? .isSelected : [])
                .accessibilityIdentifier(MailID.composerFrom)
            }
            if model.identityNotice == .sender {
                MailIdentityWarning(notice: .sender)
                    .modifier(MailRowIndent())
            }
            if model.isChoosingFrom {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.alternateSenders, id: \.address) { identity in
                        Button { model.changeFrom(to: identity) } label: {
                            HStack(spacing: DS.Space.s) {
                                MailAddressLabel(lines: .init(name: identity.name, address: identity.address))
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, DS.Space.xs)
                            .frame(minHeight: DS.Mail.oneLineRow)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(MailID.composerFromChoice(identity.address))
                    }
                }
                .modifier(MailRowIndent())
            }
        }
        .disabled(!model.isReady || model.isSwitchingReply)
    }
}

enum MailClipboard {
    @discardableResult static func copy(_ text: String) -> Bool {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        return true
        #endif
    }
}

#endif

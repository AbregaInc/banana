#if !BANANA_PUBLIC
import SwiftUI
#if os(macOS)
import AppKit
#endif

struct MailRecipientsView: View {
    @ObservedObject var model: MailComposerModel
    var focused: FocusState<MailComposerModel.Field?>.Binding
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            ForEach(MailRecipientField.all, id: \.self) { field in
                if model.shows(field) {
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        MailRecipientRow(model: model, field: field, focused: focused, compact: compact)
                        if model.suggestionField == field, !model.suggestions.isEmpty {
                            MailSuggestionList(model: model)
                        }
                    }
                }
            }
            if model.showsFrom, !compact {
                MailFromRow(model: model)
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
    @ScaledMetric(relativeTo: .subheadline) private var width = DS.Mail.composerLabel

    var body: some View {
        Text(text)
            .font(.subheadline)
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .frame(width: width, alignment: .leading)
    }
}

struct MailRowIndent: ViewModifier {
    @ScaledMetric(relativeTo: .subheadline) private var width = DS.Mail.composerLabel

    func body(content: Content) -> some View {
        content.padding(.leading, width + DS.Space.s)
    }
}

private struct MailRecipientRow: View {
    @ObservedObject var model: MailComposerModel
    let field: MailRecipientField
    var focused: FocusState<MailComposerModel.Field?>.Binding
    var compact = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            if compact, field == .to, model.replyStyle != nil {
                MailReplyStyleMenu(model: model)
            } else if compact, field == .to, model.showsFrom {
                MailFromInToMenu(model: model)
            } else {
                MailRowLabel(text: field.label)
            }
            MailFlowLayout(spacing: DS.Space.xs) {
                ForEach(model.people(in: field), id: \.address) { person in
                    MailRecipientChip(model: model, person: person)
                }
                typing
            }
            if field == .to, !model.hiddenRows.isEmpty {
                if compact {
                    Button("Cc") { model.revealCopies() }
                        .buttonStyle(.plain)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityLabel("Add Cc and Bcc")
                        .accessibilityIdentifier(MailID.composerReveal("Cc"))
                        .help("Cc and Bcc (\u{21E7}\u{2318}C)")
                } else {
                    MailRevealWords(model: model)
                }
            }
        }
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
            .autocorrectionDisabled(true)
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.emailAddress)
            #endif
            .focused(focused, equals: field.field)
            .frame(minWidth: compact ? DS.Mail.composerTypingCompact : DS.Mail.composerTyping)
            .layoutValue(key: MailFlowFills.self, value: true)
            .layoutValue(key: MailFlowStaysOnLine.self,
                         value: compact && model.text(of: field).isEmpty && focused.wrappedValue != field.field)
            .onSubmit { model.acceptHighlightedOrCommit(field) }
            .onKeyPress(.downArrow) {
                model.moveHighlight(by: 1)
                return .handled
            }
            .onKeyPress(.upArrow) {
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
            Section {
                if !same {
                    choice("Reply all", .replyAll, current: style)
                    choice("Reply", .reply, current: style)
                } else {
                    choice("Reply", style == .forward ? .replyAll : style, current: style == .forward ? .forward : style)
                }
                choice("Forward", .forward, current: style)
            }
            if model.showsFrom {
                Section("From") {
                    ForEach(model.identities, id: \.address) { identity in
                        Button { model.changeFrom(to: identity) } label: {
                            if identity == model.from { Label(identity.address, systemImage: "checkmark") }
                            else { Text(identity.address) }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: DS.Space.hair) {
                Text(Self.label(style, same: same)).font(.subheadline.weight(.medium))
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .foregroundStyle(.secondary)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!model.isReady)
        .accessibilityLabel(Self.label(style, same: same))
        .accessibilityIdentifier(MailID.composerReplyStyle)
    }

    private func choice(_ title: String, _ value: MailReplyStyle, current: MailReplyStyle) -> some View {
        Button { model.switchReply(to: value) } label: {
            if value == current { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
        .accessibilityIdentifier(MailID.composerReplyStyleChoice(title))
    }
}

private struct MailFromInToMenu: View {
    @ObservedObject var model: MailComposerModel

    var body: some View {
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
                }
            }
        } label: {
            HStack(spacing: DS.Space.hair) {
                Text("To").font(.subheadline).foregroundStyle(.secondary)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(model.from.map { "From \($0.address)" } ?? "From")
        .accessibilityIdentifier(MailID.composerFrom)
    }
}

private struct MailRevealWords: View {
    @ObservedObject var model: MailComposerModel

    var body: some View {
        HStack(spacing: DS.Space.s) {
            ForEach(model.hiddenRows, id: \.self) { field in
                Button(field.label) { model.reveal(field) }
                    .buttonStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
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

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            Button { model.edit(person) } label: {
                Text(person.chipLabel).font(.callout).lineLimit(1)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edit")
            Button { model.remove(person) } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(person.chipLabel)")
        }
        .padding(.horizontal, DS.Space.s)
        .padding(.vertical, DS.Space.hair)
        .background(Color.primary.opacity(DS.Tint.soft), in: Capsule())
        .overlay {
            if !person.isKnown {
                Capsule().strokeBorder(Color.secondary.opacity(DS.Tint.strong), lineWidth: 1)
            }
        }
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

private struct MailSuggestionList: View {
    @ObservedObject var model: MailComposerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.suggestions.enumerated()), id: \.element.address) { index, person in
                Button { model.accept(person) } label: {
                    HStack(spacing: DS.Space.s) {
                        Text(person.fromTheirMail ? person.address : (person.name ?? person.address))
                            .font(.callout).lineLimit(1)
                        Text(person.fromTheirMail ? "from their mail" : person.address)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, DS.Space.s)
                    .frame(height: DS.Mail.oneLineRow)
                    .background(index == model.highlighted ? DS.Palette.selection : .clear,
                                in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(MailID.suggestion(person.address))
            }
        }
        .modifier(MailRowIndent())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.composerSuggestions)
    }
}

private struct MailFromRow: View {
    @ObservedObject var model: MailComposerModel

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                MailRowLabel(text: "From")
                Button { model.isChoosingFrom.toggle() } label: {
                    HStack(spacing: DS.Space.xs) {
                        if let from = model.from {
                            Text(from.name ?? from.address).font(.callout)
                            if from.name != nil {
                                Text(from.address).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        Image(systemName: model.isChoosingFrom ? "chevron.up" : "chevron.down")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .lineLimit(1)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("From")
                .accessibilityIdentifier(MailID.composerFrom)
            }
            if model.isChoosingFrom {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.identities, id: \.address) { identity in
                        Button { model.changeFrom(to: identity) } label: {
                            HStack(spacing: DS.Space.s) {
                                Image(systemName: "checkmark")
                                    .font(.caption.weight(.semibold))
                                    .opacity(identity == model.from ? 1 : 0)
                                    .frame(width: DS.Mail.glyphSlot)
                                Text(identity.name ?? identity.address).font(.callout).lineLimit(1)
                                Text(identity.address).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, DS.Space.s)
                            .frame(height: DS.Mail.oneLineRow)
                            .background(identity == model.from ? DS.Palette.selection : .clear,
                                        in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(MailID.composerFromChoice(identity.address))
                    }
                }
                .modifier(MailRowIndent())
            }
        }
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

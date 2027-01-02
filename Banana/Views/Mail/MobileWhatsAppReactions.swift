#if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import SwiftUI
import UIKit

private struct MobileWhatsAppReplyPan: UIGestureRecognizerRepresentable {
    @Binding var shift: CGFloat
    let onReply: (() -> Void)?

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: nil)
            return pan.location(in: nil).x > 28 && velocity.x > abs(velocity.y) * 1.4
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.isEnabled = onReply != nil
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        pan.isEnabled = onReply != nil
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let distance = pan.translation(in: nil).x
        switch pan.state {
        case .began, .changed:
            shift = min(62, max(0, distance * 0.75))
        default:
            withAnimation(.snappy) { shift = 0 }
            guard pan.state == .ended, distance >= 64 else { return }
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            onReply?()
        }
    }
}

struct MobileWhatsAppReactions: ViewModifier {
    let message: WhatsAppText
    let reactions: [String: String]
    let pending: WhatsAppPendingReaction?
    var readsAsOne = true
    let name: (String) -> String
    let react: (String) -> Void
    let retry: (WhatsAppPendingReaction) -> Void
    let dismiss: (WhatsAppPendingReaction) -> Void
    var onReply: (() -> Void)? = nil
    var onReplyPrivately: (() -> Void)? = nil
    var onForward: (() -> Void)? = nil
    var onEdit: (() -> Void)? = nil
    var onDeleteForEveryone: (() -> Void)? = nil
    @State private var showsBar = false
    @State private var showsReactors = false
    @State private var choosingEmoji = false
    @State private var replyDrag: CGFloat = 0

    private var summary: WhatsAppReactionSummary { WhatsAppReactionSummary(reactions) }
    private var copyText: String? {
        guard let text = message.content?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    func body(content: Content) -> some View {
        let summary = summary
        VStack(alignment: message.FromMe ? .trailing : .leading, spacing: 2) {
            VStack(alignment: message.FromMe ? .trailing : .leading, spacing: summary.isEmpty ? 0 : -16) {
                content
                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14))
                    .contextMenu { menu(summary) }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { if message.canInteract { showsBar = true } }, including: readsAsOne ? .all : .none)
                    .offset(x: replyDrag)
                    .background(alignment: .leading) {
                        if replyDrag > 0 {
                            Image(systemName: "arrowshape.turn.up.left.fill")
                                .foregroundStyle(DS.Palette.quietText)
                                .opacity(min(1, Double(replyDrag / 52)))
                                .accessibilityHidden(true)
                        }
                    }
                    .gesture(MobileWhatsAppReplyPan(shift: $replyDrag, onReply: onReply))
                    .popover(isPresented: $showsBar, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                        MobileWhatsAppReactionBar(mine: summary.mine) { emoji in
                            showsBar = false
                            react(emoji)
                        } more: {
                            showsBar = false
                            choosingEmoji = true
                        }
                        .presentationCompactAdaptation(.popover)
                    }
                    .accessibilityElement(children: readsAsOne ? .combine : .contain)
                    .accessibilityActions { actions(summary) }
                    .accessibilityIdentifier("whatsapp.bubble." + message.id)
                if !summary.isEmpty {
                    MobileWhatsAppReactionPill(summary: summary, pending: pending) { showsReactors = true }
                        .padding(.horizontal, DS.Space.s)
                }
            }
            if let pending, pending.canRetry {
                WhatsAppReactionFooter(pending: pending, onRetry: { retry(pending) }, onDismiss: { dismiss(pending) })
            }
        }
        .sheet(isPresented: $showsReactors) {
            MobileWhatsAppReactors(summary: summary, name: name) { react("") }
        }
        .sheet(isPresented: $choosingEmoji) {
            MobileWhatsAppEmojiChoice { react($0) }
        }
    }

    @ViewBuilder private func menu(_ summary: WhatsAppReactionSummary) -> some View {
        if message.canInteract {
            ControlGroup {
                ForEach(WhatsAppReactionSummary.choices(mine: summary.mine, room: WhatsAppReactionSummary.quick.count), id: \.self) { emoji in
                    Toggle(isOn: Binding(get: { summary.mine == emoji }, set: { react($0 ? emoji : "") })) {
                        Text(emoji)
                    }
                    .accessibilityIdentifier("whatsapp.react." + emoji)
                }
            }
            .controlGroupStyle(.palette)
            .menuActionDismissBehavior(.enabled)
            Button { choosingEmoji = true } label: { Label("More Reactions", systemImage: "face.smiling") }
                .accessibilityIdentifier("whatsapp.react.more")
            if let onReply {
                Button(action: onReply) { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                    .accessibilityIdentifier("whatsapp.action.reply")
            }
            if let onReplyPrivately {
                Button(action: onReplyPrivately) { Label("Reply Privately", systemImage: "arrowshape.turn.up.left.2") }
                    .accessibilityIdentifier("whatsapp.action.replyPrivately")
            }
            if let onForward {
                Button(action: onForward) { Label("Forward", systemImage: "arrowshape.turn.up.right") }
                    .accessibilityIdentifier("whatsapp.action.forward")
            }
        }
        if let copyText {
            Button { UIPasteboard.general.string = copyText } label: { Label("Copy", systemImage: "doc.on.doc") }
                .accessibilityIdentifier("whatsapp.copy")
        }
        if message.canInteract, let onEdit {
            Button(action: onEdit) { Label("Edit", systemImage: "pencil") }
                .accessibilityIdentifier("whatsapp.action.edit")
        }
        if message.canInteract, let onDeleteForEveryone {
            Divider()
            Button(role: .destructive, action: onDeleteForEveryone) { Label("Delete for Everyone", systemImage: "trash") }
                .accessibilityIdentifier("whatsapp.action.delete")
        }
    }

    @ViewBuilder private func actions(_ summary: WhatsAppReactionSummary) -> some View {
        if message.canInteract {
            Button("React") { showsBar = true }
            if let onReply { Button("Reply", action: onReply) }
            if let onReplyPrivately { Button("Reply Privately", action: onReplyPrivately) }
            if let onForward { Button("Forward", action: onForward) }
        }
        if let copyText {
            Button("Copy") { UIPasteboard.general.string = copyText }
        }
        if message.canInteract, let onEdit {
            Button("Edit", action: onEdit)
        }
        if message.canInteract, let onDeleteForEveryone {
            Button("Delete for Everyone", action: onDeleteForEveryone)
        }
        if !summary.isEmpty {
            Button("Show reactions") { showsReactors = true }
        }
    }
}

struct MobileWhatsAppReactionPill: View {
    let summary: WhatsAppReactionSummary
    let pending: WhatsAppPendingReaction?
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: DS.Space.xs) {
                Text(summary.shown.joined())
                if summary.total > 1 {
                    Text(summary.total, format: .number).monospacedDigit().foregroundStyle(.secondary)
                }
                if let pending { WhatsAppReactionProgress(pending: pending) }
            }
            .font(.subheadline)
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, 2)
            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            .overlay {
                Capsule().strokeBorder(summary.mine == nil ? Color(uiColor: .systemBackground) : Color.accentColor.opacity(0.6),
                                       lineWidth: summary.mine == nil ? 2 : 1)
            }
            .fixedSize()
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reactions: " + summary.spoken)
        .accessibilityValue(pending.map(WhatsAppReactionProgress.spoken) ?? "")
        .accessibilityHint("Shows who reacted")
        .accessibilityIdentifier("whatsapp.reactions")
    }
}

struct MobileWhatsAppReactionBar: View {
    let mine: String?
    let choose: (String) -> Void
    let more: () -> Void
    @ScaledMetric(relativeTo: .title2) private var size: CGFloat = 44

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row
            ScrollView(.horizontal, showsIndicators: false) { row }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reactions")
        .accessibilityIdentifier("whatsapp.reactionBar")
    }

    private var row: some View {
        HStack(spacing: DS.Space.xs) {
            ForEach(WhatsAppReactionSummary.choices(mine: mine), id: \.self) { emoji in
                let chosen = mine == emoji
                Button { choose(chosen ? "" : emoji) } label: {
                    Text(emoji)
                        .font(.title2)
                        .frame(minWidth: size, minHeight: size)
                        .background(chosen ? Color.accentColor.opacity(0.25) : .clear, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .accessibilityHint(chosen ? "Removes your reaction" : "")
                .accessibilityIdentifier("whatsapp.bar." + emoji)
            }
            Button(action: more) {
                Image(systemName: "plus")
                    .font(.title3.weight(.semibold))
                    .frame(minWidth: size, minHeight: size)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("More reactions")
            .accessibilityIdentifier("whatsapp.bar.more")
        }
        .padding(.horizontal, DS.Space.s)
        .padding(.vertical, DS.Space.xs)
        .fixedSize()
    }
}

struct MobileWhatsAppReactors: View {
    let summary: WhatsAppReactionSummary
    let name: (String) -> String
    let remove: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(summary.reactors, id: \.actor) { reactor in
                if reactor.isMine {
                    Button {
                        remove()
                        dismiss()
                    } label: { row(reactor, detail: "Tap to remove") }
                    .accessibilityHint("Removes your reaction")
                    .accessibilityIdentifier("whatsapp.reactors.mine")
                } else {
                    row(reactor, detail: nil)
                }
            }
            .navigationTitle(summary.total == 1 ? "1 reaction" : "\(summary.total) reactions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { SheetClose { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ reactor: WhatsAppReactionSummary.Reactor, detail: String?) -> some View {
        let title = reactor.isMine ? "You" : name(reactor.actor)
        return HStack(spacing: DS.Space.m) {
            Group {
                if reactor.isMine {
                    Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
                } else {
                    MobileWhatsAppPortrait(jid: reactor.actor, size: DS.Row.iconTile) {
                        Monogram(initial: MailFace.initial(name: title, address: reactor.actor), hue: MailFace.hue(reactor.actor),
                                 size: DS.Row.iconTile)
                    }
                }
            }
            .frame(width: DS.Row.iconTile, height: DS.Row.iconTile)
            .clipShape(Circle())
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: DS.Space.s)
            Text(reactor.emoji).font(.title3)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct MobileWhatsAppEmojiChoice: View {
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                EmojiField(text: $text)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Reaction")
                    .accessibilityIdentifier("whatsapp.react.emoji")
            }
            .navigationTitle("Choose a reaction")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium])
        .onChange(of: text) { _, typed in
            guard let emoji = typed.last.map(String.init), WhatsAppInbox.isReactionEmoji(emoji) else { return }
            choose(emoji)
            dismiss()
        }
    }

    private struct EmojiField: UIViewRepresentable {
        @Binding var text: String

        final class Field: UITextField {
            override var textInputMode: UITextInputMode? {
                UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode
            }
        }

        func makeUIView(context: Context) -> Field {
            let field = Field()
            field.placeholder = "Emoji"
            field.font = .preferredFont(forTextStyle: .title2)
            field.adjustsFontForContentSizeCategory = true
            field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
            DispatchQueue.main.async { field.becomeFirstResponder() }
            return field
        }

        func updateUIView(_ field: Field, context: Context) {
            if field.text != text { field.text = text }
        }

        func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

        final class Coordinator: NSObject {
            let text: Binding<String>
            init(text: Binding<String>) { self.text = text }
            @objc func changed(_ field: UITextField) { text.wrappedValue = field.text ?? "" }
        }
    }
}
#endif

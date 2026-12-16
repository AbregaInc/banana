#if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import SwiftUI
import UIKit

struct MobileWhatsAppReactions: ViewModifier {
    let message: WhatsAppText
    let reactions: [String: String]
    let pending: WhatsAppPendingReaction?
    var readsAsOne = true
    let name: (String) -> String
    let react: (String) -> Void
    let retry: (WhatsAppPendingReaction) -> Void
    let dismiss: (WhatsAppPendingReaction) -> Void
    @State private var showsBar = false
    @State private var showsReactors = false
    @State private var choosingEmoji = false
    @ScaledMetric(relativeTo: .subheadline) private var overlap: CGFloat = 8

    private var summary: WhatsAppReactionSummary { WhatsAppReactionSummary(reactions) }
    private var copyText: String? {
        guard let text = message.content?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    func body(content: Content) -> some View {
        let summary = summary
        VStack(alignment: message.FromMe ? .trailing : .leading, spacing: 2) {
            VStack(alignment: message.FromMe ? .trailing : .leading, spacing: summary.isEmpty ? 0 : -overlap) {
                content
                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14))
                    .contextMenu { menu(summary) }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { if message.canInteract { showsBar = true } })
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
                ForEach(MobileWhatsAppReactionBar.choices(mine: summary.mine), id: \.self) { emoji in
                    Toggle(isOn: Binding(get: { summary.mine == emoji }, set: { react($0 ? emoji : "") })) {
                        Text(emoji)
                    }
                    .accessibilityIdentifier("whatsapp.react." + emoji)
                }
                Button { choosingEmoji = true } label: { Label("More reactions", systemImage: "plus") }
                    .accessibilityIdentifier("whatsapp.react.more")
            }
            .controlGroupStyle(.palette)
        }
        if let copyText {
            Button { UIPasteboard.general.string = copyText } label: { Label("Copy", systemImage: "doc.on.doc") }
                .accessibilityIdentifier("whatsapp.copy")
        }
    }

    @ViewBuilder private func actions(_ summary: WhatsAppReactionSummary) -> some View {
        if message.canInteract {
            Button("React") { showsBar = true }
        }
        if let copyText {
            Button("Copy") { UIPasteboard.general.string = copyText }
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
            .background(Color(.secondarySystemBackground), in: Capsule())
            .overlay {
                Capsule().strokeBorder(summary.mine == nil ? Color(.systemBackground) : Color.accentColor.opacity(0.6),
                                       lineWidth: summary.mine == nil ? 2 : 1)
            }
            .fixedSize()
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

    static func choices(mine: String?) -> [String] {
        guard let mine, !WhatsAppReactionSummary.quick.contains(mine) else { return WhatsAppReactionSummary.quick }
        return WhatsAppReactionSummary.quick + [mine]
    }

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
            ForEach(Self.choices(mine: mine), id: \.self) { emoji in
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
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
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

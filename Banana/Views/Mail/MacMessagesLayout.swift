#if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import SwiftUI

struct MacMessagesSplit<Conversations: View, Reader: View>: View {
    @ViewBuilder let conversations: Conversations
    @ViewBuilder let reader: Reader

    var body: some View {
        GeometryReader { viewport in
            HSplitView {
                conversations
                    .frame(minWidth: 190, idealWidth: MailArrangement.listWidth, maxWidth: .infinity)
                    .frame(height: viewport.size.height)
                reader
                    .frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
                    .frame(height: viewport.size.height)
            }
            .frame(width: viewport.size.width, height: viewport.size.height)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}

struct MacConversationRow: View {
    let title: String
    let subject: String?
    let preview: String
    let date: Date
    let unread: Bool
    let isEmail: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isEmail ? "envelope" : "message")
                .font(.callout).foregroundStyle(.secondary).frame(width: 17)
                .accessibilityLabel(isEmail ? "Email" : "WhatsApp")
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.callout.weight(unread ? .semibold : .regular))
                    Spacer(minLength: 4)
                    Text(date, style: Calendar.current.isDateInToday(date) ? .time : .date)
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
                if let subject { Text(subject).font(.subheadline) }
                if !preview.isEmpty { Text(preview).font(.subheadline).foregroundStyle(.secondary) }
            }
        }
        .lineLimit(1).padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct MacMessageBubble: View {
    let message: WhatsAppText
    let sender: String
    var quote: WhatsAppInbox.Quote? = nil
    let reactions: [String: String]
    let canReact: Bool
    let react: (String) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if message.FromMe { Spacer(minLength: 36) }
            VStack(alignment: message.FromMe ? .trailing : .leading, spacing: 4) {
                Text(sender).font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    if let quote {
                        HStack(spacing: 7) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(quote.author ?? "Quoted message").font(.caption.weight(.semibold))
                                Text(quote.excerpt).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                            }
                            .padding(.leading, 8)
                        }
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.accentColor).frame(width: 3)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if let content = message.content {
                        Text(content).textSelection(.enabled)
                    } else {
                        Text(message.body).italic().foregroundStyle(.secondary)
                    }
                }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(message.FromMe ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 10))
                if !message.Revoked {
                    HStack(spacing: 5) {
                        let counts = reactions.values.filter { !$0.isEmpty }.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
                        ForEach(counts.keys.sorted(), id: \.self) { emoji in
                            Button { react(reactions["me"] == emoji ? "" : emoji) } label: {
                                Text("\(emoji) \(counts[emoji] ?? 0)").font(.caption).monospacedDigit()
                            }
                            .accessibilityLabel("\(emoji), \(counts[emoji] ?? 0) reactions")
                            .disabled(!canReact)
                        }
                        Menu {
                            ForEach(["👍", "❤️", "😂", "😮", "😢", "🙏"], id: \.self) { emoji in
                                Button(emoji) { react(emoji) }
                            }
                            if let mine = reactions["me"], !mine.isEmpty {
                                Divider()
                                Button("Remove my reaction") { react("") }
                            }
                        } label: { Image(systemName: "face.smiling") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("React to message").help("React to message").disabled(!canReact)
                    }
                }
            }
            if !message.FromMe { Spacer(minLength: 36) }
        }
        .frame(maxWidth: .infinity, alignment: message.FromMe ? .trailing : .leading)
    }
}
#endif

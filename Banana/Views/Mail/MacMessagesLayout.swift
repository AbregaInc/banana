#if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import SwiftUI

struct MessagesInboxControls: View {
    @Binding var lane: MessagesInboxLane
    let showsMail: Bool
    @Binding var unreadMail: Bool
    @Binding var unreadWhatsApp: Bool

    private var filtered: Bool { unreadWhatsApp || (showsMail && unreadMail) }

    var body: some View {
        HStack(spacing: 8) {
            Picker("Inbox", selection: $lane) {
                ForEach(MessagesInboxLane.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            Menu {
                if showsMail { Toggle("Hide read email", isOn: $unreadMail) }
                Toggle("Hide read WhatsApp chats", isOn: $unreadWhatsApp)
            } label: {
                Label("Inbox filters", systemImage: filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
            .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
            .help("Inbox filters")
        }.controlSize(.small).padding(.horizontal, 8).padding(.vertical, 6)
    }
}

struct MacMessagesSplit<Conversations: View, Reader: View>: View {
    @ViewBuilder let conversations: Conversations
    @ViewBuilder let reader: Reader

    var body: some View {
        GeometryReader { viewport in
            HSplitView {
                Color.clear.overlay { conversations }
                    .frame(minWidth: min(190, viewport.size.width * 0.4), idealWidth: MailArrangement.listWidth, maxWidth: max(1, viewport.size.width * 0.52))
                    .frame(height: viewport.size.height)
                Color.clear.overlay { reader.frame(maxWidth: .infinity, maxHeight: .infinity) }.clipped()
                    .frame(minWidth: max(0, viewport.size.width * 0.48 - 1), maxWidth: .infinity, maxHeight: .infinity)
                    .frame(height: viewport.size.height)
            }
            .frame(width: viewport.size.width, height: viewport.size.height)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}

struct MacConversationRow<Portrait: View>: View {
    let title: String
    let subject: String?
    let preview: String
    let date: Date
    let unread: Bool
    @ViewBuilder let portrait: () -> Portrait

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            portrait().frame(width: 20, height: 20)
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
        .accessibilityElement(children: .contain)
    }
}

struct MacPollUpdateNotice: View {
    let description: String
    let open: () -> Void

    var body: some View {
        Button("Poll updated", action: open)
            .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
            .help(description).accessibilityLabel(description).accessibilityHint("Opens original poll")
            .frame(maxWidth: .infinity)
    }
}

struct WhatsAppRecoveryLabel: View {
    let notice: WhatsAppRecovery.Notice
    let online: Bool
    var body: some View {
        TimelineView(.explicit([notice.observed, notice.observed.addingTimeInterval(120)])) { tick in
            Text(notice.label(online: online, now: tick.date)).italic().foregroundStyle(.secondary)
        }
    }
}

struct MacPollView: View {
    let poll: WhatsAppPoll
    let mine: Set<String>
    let online: Bool
    let submit: ([String]) async throws -> Void
    @State private var draft: Set<String>?
    @State private var submitting = false
    @AppStorage private var pending: Data?

    init(poll: WhatsAppPoll, mine: Set<String>, online: Bool, ballotKey: String,
         submit: @escaping ([String]) async throws -> Void) {
        self.poll = poll
        self.mine = mine
        self.online = online
        self.submit = submit
        _pending = AppStorage(ballotKey)
    }

    private func reconcile() {
        guard let pending, let selection = try? JSONDecoder().decode([String].self, from: pending),
              Set(selection) == mine else { return }
        self.pending = nil
        draft = nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Poll", systemImage: "chart.bar").font(.caption).foregroundStyle(.secondary)
            Text(verbatim: poll.question).font(.headline)
            ForEach(Array(poll.options.enumerated()), id: \.offset) { _, option in
                let selected = draft ?? mine
                Button {
                    var next = selected
                    if next.contains(option) { next.remove(option) }
                    else if poll.limit == 1 { next = [option] }
                    else { next.insert(option) }
                    draft = next
                } label: {
                    HStack {
                        Image(systemName: selected.contains(option) ? "checkmark.circle.fill" : "circle")
                        Text(verbatim: option)
                        Spacer(minLength: 10)
                        Text(String(poll.count(for: option))).monospacedDigit().foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue("\(poll.count(for: option)) votes")
                .accessibilityAddTraits(selected.contains(option) ? .isSelected : [])
                .disabled(!online || pending != nil || submitting || (poll.limit > 1 && selected.count >= poll.limit && !selected.contains(option)))
            }
            if poll.incomplete { Text("Some votes could not be decoded").font(.caption).foregroundStyle(.secondary) }
            if pending != nil && !submitting {
                Text("Vote awaiting confirmation").font(.caption)
                Button("I’ve checked the results") { pending = nil }
            }
            if let draft, draft != mine, pending == nil || submitting {
                Button(submitting ? "Submitting…" : (draft.isEmpty ? "Remove vote" : "Submit vote")) {
                    submitting = true
                    let choices = poll.options.filter(draft.contains)
                    pending = try? JSONEncoder().encode(choices)
                    Task {
                        defer { submitting = false }
                        do {
                            try await submit(choices)
                            self.draft = nil
                        } catch { return }
                    }
                }.disabled(!online || submitting)
            }
        }.frame(idealWidth: 240, maxWidth: 300, alignment: .leading)
        .onChange(of: mine, initial: true) { reconcile() }
    }
}

struct MacWhatsAppPendingFooter: View {
    let pending: WhatsAppPendingMessage
    let onRetry: () -> Void
    let onCheck: () -> Void
    let onDismiss: () -> Void
    @State private var showSpinner = false

    var body: some View {
        HStack(spacing: 6) {
            Text(pending.createdAt.formatted(date: .omitted, time: .shortened))
                .font(.caption2)
                .foregroundStyle(.secondary)
            switch pending.status {
            case .sending:
                if showSpinner {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel("Sending")
                }
            case .sent:
                EmptyView()
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
                Text(pending.errorMessage ?? "Not sent")
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                Button("Retry", action: onRetry)
                    .buttonStyle(.plain)
                    .font(.caption2.weight(.semibold))
                Button("Dismiss", action: onDismiss)
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            case .unconfirmed:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                Text("Unconfirmed")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                Button("Check", action: onCheck)
                    .buttonStyle(.plain)
                    .font(.caption2.weight(.semibold))
                Button("Retry", action: onRetry)
                    .buttonStyle(.plain)
                    .font(.caption2.weight(.semibold))
                Button("Dismiss", action: onDismiss)
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: pending.status) {
            showSpinner = false
            guard pending.status == .sending else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            if pending.status == .sending { showSpinner = true }
        }
    }
}

struct MacMessageBubble: View {
    let message: WhatsAppText
    let sender: String
    var senderReference: EntityReference? = nil
    var showsSender = true
    var showsTime = true
    var quote: WhatsAppInbox.Quote? = nil
    let reactions: [String: String]
    let canReact: Bool
    var recoveryLabel: WhatsAppRecovery.Notice? = nil
    var online = false
    var actions: AnyView? = nil
    var controls: AnyView? = nil
    var ballot: AnyView? = nil
    var album: AnyView? = nil
    var statusFooter: AnyView? = nil
    var tile = false
    var loadMedia: ((Bool) async throws -> URL)? = nil
    let react: (String) -> Void
    @State private var hovering = false
    @FocusState private var reactionFocused: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var choosingEmoji = false
    @State private var customEmoji = ""

    private var choices: some View {
        Group {
            ForEach(["👍", "❤️", "😂", "😮", "😢", "🙏"], id: \.self) { emoji in
                Button(emoji) { react(emoji) }
            }
            Button("Choose emoji…") { customEmoji = ""; choosingEmoji = true }
            if let mine = reactions["me"], !mine.isEmpty {
                Divider()
                Button("Remove my reaction") { react("") }
            }
        }
    }

    private var counts: [String: Int] {
        reactions.values.filter { !$0.isEmpty }.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    private var hasReactions: Bool { !message.Revoked && reactions.values.contains { !$0.isEmpty } }

    private var reactionBadge: some View {
        let totals = counts
        let emojis = totals.keys.sorted()
        let count = totals.values.reduce(0, +)
        let label = HStack(spacing: 2) {
            Text(emojis.prefix(3).joined())
            if count > 1 { Text("\(count)").monospacedDigit() }
        }
        .font(.caption).padding(.horizontal, 5).padding(.vertical, 1)
        .background(.background, in: Capsule())
        .overlay { Capsule().strokeBorder(Color.secondary.opacity(0.4), lineWidth: 0.5) }

        return Group {
            if emojis.count == 1, let emoji = emojis.first {
                Button { react(reactions["me"] == emoji ? "" : emoji) } label: { label }
                    .buttonStyle(.plain)
            } else {
                Menu {
                    ForEach(emojis, id: \.self) { emoji in
                        Button("\(emoji)  \(totals[emoji] ?? 0)") { react(reactions["me"] == emoji ? "" : emoji) }
                    }
                } label: { label }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
            }
        }
        .fixedSize()
        .accessibilityLabel(totals.keys.sorted().map { "\($0), \(totals[$0] ?? 0) reactions" }.joined(separator: ", "))
        .disabled(!canReact)
    }

    @ViewBuilder private var reactionMenu: some View {
        if statusFooter == nil && !tile && message.canInteract && message.content != nil {
            Menu { choices } label: {
                Image(systemName: "face.smiling").frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .focused($reactionFocused)
            .opacity(hovering || reactionFocused || voiceOver || choosingEmoji ? 1 : 0)
            .accessibilityLabel("React to message").help("React to message").disabled(!canReact)
            .popover(isPresented: $choosingEmoji) {
                VStack {
                    TextField("Emoji", text: $customEmoji).frame(width: 110)
                    Button("Emoji picker…") { NSApp.orderFrontCharacterPalette(nil) }
                    Button("React") { react(customEmoji); choosingEmoji = false }
                        .disabled(!canReact || !WhatsAppInbox.isReactionEmoji(customEmoji))
                }.padding()
            }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if !tile && message.FromMe { Spacer(minLength: 8) }
            VStack(alignment: message.FromMe ? .trailing : .leading, spacing: 4) {
                if !tile && showsSender {
                    if let senderReference, case let .whatsApp(jid) = senderReference.endpoint {
                        EntityNameButton(reference: senderReference) {
                            HStack(spacing: 4) {
                                WhatsAppProfilePhoto(jid: jid, thumbnailSize: 20) { Color.clear.frame(width: 0, height: 1) }
                                    .clipShape(Circle()).accessibilityHidden(true)
                                Text(verbatim: sender)
                            }.font(.caption).foregroundStyle(.secondary).contentShape(Rectangle())
                        }
                    } else { Text(verbatim: sender).font(.caption).foregroundStyle(.secondary) }
                }
                HStack(alignment: .center, spacing: 2) {
                    if message.FromMe { reactionMenu }
                    VStack(alignment: .leading, spacing: 6) {
                        if message.IsForwarded == true { Label("Forwarded",systemImage: "arrowshape.turn.up.right").font(.caption).foregroundStyle(.secondary) }
                        if let quote {
                            HStack(spacing: 7) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(quote.author ?? "Quoted message").font(.caption.weight(.semibold))
                                    MacWhatsAppRichText(text: quote.excerpt, mentions: quote.mentions).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                                }
                                .padding(.leading, 8)
                            }
                            .overlay(alignment: .leading) {
                                Capsule().fill(Color.accentColor).frame(width: 3)
                            }
                            .accessibilityElement(children: quote.mentions.isEmpty ? .combine : .contain)
                        }
                        if let ballot { ballot }
                        else if let album {
                            album
                        } else if message.isPhoto, let loadMedia {
                            MacWhatsAppPhoto(load: loadMedia, tile: tile)
                                .overlay(alignment: .bottomTrailing) {
                                    if tile && hasReactions { reactionBadge.padding(3) }
                                }
                            if let caption = message.MediaCaption, !caption.isEmpty { MacWhatsAppRichText(text: caption, mentions: message.mentions ?? []) }
                        } else if message.canInteract, let location = message.BananaLocation, let url = location.mapsURL {
                            Link(destination: url) {
                                Label(location.name.isEmpty ? "Open in Maps" : location.name, systemImage: "mappin.and.ellipse")
                            }
                            if !location.address.isEmpty { Text(verbatim: location.address).font(.caption).textSelection(.enabled) }
                            if location.live { Text("View live updates on your phone").font(.caption).foregroundStyle(.secondary) }
                            if location.live, let date = message.Timestamp {
                                Text("Location shared \(date.formatted())").font(.caption).foregroundStyle(.secondary)
                            }
                        } else if message.canOpenAttachment, let loadMedia {
                            MacWhatsAppAttachment(message: message, load: loadMedia)
                        } else if message.isSticker, let loadMedia {
                            MacWhatsAppSticker(load: loadMedia)
                        } else if let title = message.albumTitle {
                            Label(title, systemImage: "photo.stack")
                                .font(.callout).foregroundStyle(.secondary)
                        } else if let content = message.content {
                            MacWhatsAppRichText(text: content, mentions: message.mentions ?? [])
                        } else if let recoveryLabel {
                            WhatsAppRecoveryLabel(notice: recoveryLabel, online: online)
                        } else {
                            Text(message.body).italic().foregroundStyle(.secondary)
                        }
                        if !tile {
                            if let controls { controls }
                            if let statusFooter {
                                statusFooter
                            } else if (showsTime && message.Timestamp != nil) || message.Edited == true || message.receiptLabel != nil {
                                Text([message.Timestamp?.formatted(date: .omitted, time: .shortened),message.Edited == true ? "Edited" : nil,message.receiptLabel].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.horizontal, tile ? 0 : (album == nil ? 10 : 4)).padding(.vertical, tile ? 0 : (album == nil ? 7 : 4))
                    .background(message.isSticker || tile || (message.isPhoto && (message.MediaCaption ?? "").isEmpty) ? Color.clear : (message.FromMe ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12)),
                                in: RoundedRectangle(cornerRadius: 10))
                    .padding(.bottom, hasReactions && !tile ? 8 : 0)
                    .overlay(alignment: message.FromMe ? .bottomTrailing : .bottomLeading) {
                        if hasReactions && !tile { reactionBadge.padding(.horizontal, 4) }
                    }
                    if !message.FromMe { reactionMenu }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(sender)
                .help(message.Timestamp?.formatted() ?? sender)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .contextMenu { if statusFooter == nil { if let actions { actions }; if canReact && !message.Revoked && message.content != nil { choices } } }

            }
            if !tile && !message.FromMe { Spacer(minLength: 8) }
        }
        .frame(maxWidth: .infinity, alignment: message.FromMe ? .trailing : .leading)
    }
}
#endif

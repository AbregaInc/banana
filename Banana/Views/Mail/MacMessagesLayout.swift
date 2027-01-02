#if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import AppKit
import SwiftUI
import UniformTypeIdentifiers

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
        HStack(alignment: .top, spacing: 10) {
            portrait().frame(width: 34, height: 34).clipShape(Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.callout.weight(unread ? .semibold : .medium)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(date, style: Calendar.current.isDateInToday(date) ? .time : .date)
                        .font(.caption).monospacedDigit().foregroundStyle(DS.Palette.quietText).fixedSize()
                }
                if let subject { Text(subject).font(.subheadline).lineLimit(1) }
                if !preview.isEmpty { Text(preview).font(.subheadline).foregroundStyle(DS.Palette.quietText).lineLimit(subject == nil ? 2 : 1) }
            }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

struct MacPollUpdateNotice: View {
    let description: String
    let open: () -> Void

    var body: some View {
        WhatsAppSystemNoticePill(text: "Poll updated", action: open)
            .help(description).accessibilityLabel(description).accessibilityHint("Opens original poll")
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
    @Environment(\.colorScheme) private var colorScheme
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
        let totalVotes = max(1, poll.options.map { poll.count(for: $0) }.reduce(0, +))
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: poll.question).font(.headline)
                Text(poll.limit == 1 ? "Select one" : "Select one or more")
                    .font(.caption)
                    .foregroundStyle(DS.Palette.quietText)
            }
            ForEach(Array(poll.options.enumerated()), id: \.offset) { _, option in
                let selected = draft ?? mine
                let votes = poll.count(for: option)
                let fraction = CGFloat(votes) / CGFloat(totalVotes)
                Button {
                    var next = selected
                    if next.contains(option) { next.remove(option) }
                    else if poll.limit == 1 { next = [option] }
                    else { next.insert(option) }
                    draft = next
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Image(systemName: selected.contains(option) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected.contains(option) ? DS.Palette.success : DS.Palette.quietText)
                            Text(verbatim: option)
                            Spacer(minLength: 10)
                            Text(String(votes)).font(.caption).monospacedDigit().foregroundStyle(DS.Palette.quietText)
                        }
                        GeometryReader { bar in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.08))
                                Capsule()
                                    .fill(WhatsAppTheme.sendButtonFill(colorScheme))
                                    .frame(width: votes > 0 ? max(6, bar.size.width * fraction) : 0)
                            }
                        }
                        .frame(height: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue("\(votes) votes")
                .accessibilityAddTraits(selected.contains(option) ? .isSelected : [])
                .disabled(!online || pending != nil || submitting || (poll.limit > 1 && selected.count >= poll.limit && !selected.contains(option)))
            }
            if poll.incomplete { Text("Some votes could not be decoded").font(.caption).foregroundStyle(DS.Palette.quietText) }
            if pending != nil && !submitting {
                Text("Vote awaiting confirmation").font(.caption).foregroundStyle(DS.Palette.quietText)
                Button("I’ve checked the results") { pending = nil }
                    .buttonStyle(.secondarySmall)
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
                }
                .buttonStyle(.primary)
                .disabled(!online || submitting)
            }
        }.frame(idealWidth: 250, maxWidth: 310, alignment: .leading)
        .onChange(of: mine, initial: true) { reconcile() }
    }
}

private struct MacWhatsAppTrailingContent: LayoutValueKey {
    static let defaultValue = false
}

private struct MacWhatsAppInlineText: LayoutValueKey {
    static let defaultValue = false
}

private struct MacWhatsAppBubbleContent: Layout {
    let maxWidth: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = sizes(for: proposal, subviews: subviews)
        let visible = sizes.indices.filter { sizes[$0].height > 0 }
        if let (text, meta) = inlinePair(visible, sizes: sizes, subviews: subviews, width: availableWidth(proposal)) {
            return CGSize(width: sizes[text].width + 8 + sizes[meta].width, height: max(sizes[text].height, sizes[meta].height))
        }
        return CGSize(
            width: sizes.map(\.width).max() ?? 0,
            height: sizes.map(\.height).reduce(0, +) + CGFloat(max(0, visible.count - 1)) * 4
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = sizes(for: ProposedViewSize(width: bounds.width, height: nil), subviews: subviews)
        let visible = sizes.indices.filter { sizes[$0].height > 0 }
        let inline = inlinePair(visible, sizes: sizes, subviews: subviews, width: bounds.width)
        var y = bounds.minY
        for index in visible {
            let view = subviews[index]
            let size = sizes[index]
            let trailing = view[MacWhatsAppTrailingContent.self]
            view.place(
                at: CGPoint(x: trailing ? bounds.maxX - size.width : bounds.minX, y: inline == nil ? y : bounds.maxY - size.height),
                proposal: ProposedViewSize(size)
            )
            y += size.height + 4
        }
    }

    private func availableWidth(_ proposal: ProposedViewSize) -> CGFloat {
        min(proposal.width ?? .infinity, maxWidth ?? .infinity)
    }

    private func inlinePair(_ visible: [Int], sizes: [CGSize], subviews: Subviews, width: CGFloat) -> (Int, Int)? {
        guard visible.count == 2, let text = visible.first, let meta = visible.last,
              subviews[text][MacWhatsAppInlineText.self], subviews[meta][MacWhatsAppTrailingContent.self],
              sizes[text].width + 8 + sizes[meta].width <= width else { return nil }
        return (text, meta)
    }

    private func sizes(for proposal: ProposedViewSize, subviews: Subviews) -> [CGSize] {
        subviews.map { view in
            let ideal = view.sizeThatFits(.unspecified)
            let width = min(ideal.width, availableWidth(proposal))
            return view.sizeThatFits(ProposedViewSize(width: width, height: nil))
        }
    }
}

struct MacMessageBubble: View {
    let message: WhatsAppText
    let sender: String
    var senderReference: EntityReference? = nil
    var showsSender = true
    var showsTime = true
    var startsSenderRun = true
    var endsSenderRun = true
    var isGroup = false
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
    var pendingReaction: WhatsAppPendingReaction? = nil
    var reactorName: (String) -> String = { $0 == WhatsAppReactionSummary.mine ? "You" : $0 }
    var onReply: (() -> Void)? = nil
    var onJumpToQuote: ((String) -> Void)? = nil
    var highlighted = false
    var onRetryReaction: (() -> Void)? = nil
    var onDismissReaction: (() -> Void)? = nil
    let react: (String) -> Void
    @State private var hovering = false
    @FocusState private var reactionFocused: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorScheme) private var colorScheme
    @State private var choosingEmoji = false
    @State private var customEmoji = ""
    @State private var showsReactors = false

    private var summary: WhatsAppReactionSummary { WhatsAppReactionSummary(reactions) }

    private var isFramelessMedia: Bool {
        if tile { return true }
        if message.isSticker { return true }
        if album != nil { return (message.MediaCaption ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if message.isPhoto { return (message.MediaCaption ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return false
    }

    private var bubbleShape: UnevenRoundedRectangle {
        WhatsAppTheme.bubbleShape(
            fromMe: message.FromMe,
            startsRun: startsSenderRun,
            endsRun: endsSenderRun,
            outerRadius: WhatsAppTheme.macOuterRadius
        )
    }

    private var bubbleFill: Color {
        if isFramelessMedia { return .clear }
        return message.FromMe ? WhatsAppTheme.outgoingFill(colorScheme) : WhatsAppTheme.incomingFill(colorScheme)
    }

    private var senderKey: String {
        if let senderReference, case let .whatsApp(jid) = senderReference.endpoint { return jid }
        return message.SenderJID.isEmpty ? sender : message.SenderJID
    }

    private var copyText: String? {
        guard let text = message.content?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private func copy() {
        guard let copyText else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(copyText, forType: .string)
    }

    @ViewBuilder private var choices: some View {
        let mine = summary.mine
        ControlGroup {
            ForEach(WhatsAppReactionSummary.choices(mine: mine), id: \.self) { emoji in
                Toggle(isOn: Binding(get: { mine == emoji }, set: { react($0 ? emoji : "") })) { Text(emoji) }
            }
        }
        .controlGroupStyle(.palette)
        .menuActionDismissBehavior(.enabled)
        Button("Choose Emoji…") { customEmoji = ""; choosingEmoji = true }
        if mine != nil {
            Button("Remove Reaction") { react("") }
        }
    }

    private var hasReactions: Bool { !message.Revoked && !summary.isEmpty }

    private var reactionBadge: some View {
        let summary = summary
        return Button { showsReactors = true } label: {
            HStack(spacing: 3) {
                Text(summary.shown.joined())
                if summary.total > 1 { Text("\(summary.total)").monospacedDigit().foregroundStyle(DS.Palette.quietText) }
                if let pendingReaction { WhatsAppReactionProgress(pending: pendingReaction) }
            }
            .font(.caption)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                summary.mine != nil
                    ? WhatsAppTheme.unreadPillFill(colorScheme)
                    : Color(nsColor: .controlBackgroundColor),
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(
                    summary.mine == nil ? Color.primary.opacity(0.14) : WhatsAppTheme.sendButtonFill(colorScheme).opacity(0.75),
                    lineWidth: summary.mine == nil ? 0.5 : 1.25
                )
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.10), radius: 2, y: 1)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Show who reacted")
        .accessibilityLabel("Reactions: " + summary.spoken)
        .accessibilityValue(pendingReaction.map(WhatsAppReactionProgress.spoken) ?? "")
        .popover(isPresented: $showsReactors, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(summary.reactors, id: \.actor) { reactor in
                    HStack(spacing: 8) {
                        Text(reactor.emoji)
                        Text(verbatim: reactorName(reactor.actor))
                        Spacer(minLength: 12)
                        if reactor.isMine && canReact {
                            Button("Remove") { react(""); showsReactors = false }
                                .buttonStyle(.secondarySmall)
                        }
                    }
                }
            }
            .padding(DS.Space.m)
            .frame(minWidth: 220, alignment: .leading)
        }
    }

    @ViewBuilder private var reactionMenu: some View {
        if statusFooter == nil && !tile && message.canInteract && message.content != nil {
            HStack(spacing: 2) {
                Menu { choices } label: {
                    Image(systemName: "face.smiling")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DS.Palette.quietText)
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .focused($reactionFocused)
                .accessibilityLabel("React").help("React").disabled(!canReact)
                .popover(isPresented: $choosingEmoji) {
                    VStack(spacing: 10) {
                        TextField("Emoji", text: $customEmoji).frame(width: 120)
                        HStack(spacing: 8) {
                            Button("Picker…") { NSApp.orderFrontCharacterPalette(nil) }
                                .buttonStyle(.secondarySmall)
                            Button("React") { react(customEmoji); choosingEmoji = false }
                                .buttonStyle(.primary)
                                .disabled(!canReact || !WhatsAppInbox.isReactionEmoji(customEmoji))
                        }
                    }.padding(DS.Space.m)
                }
                if let onReply {
                    Button(action: onReply) {
                        Image(systemName: "arrowshape.turn.up.left")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(DS.Palette.quietText)
                            .frame(width: 24, height: 24)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reply")
                    .help("Reply")
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
            .opacity(hovering || reactionFocused || voiceOver || choosingEmoji ? 1 : 0)
        }
    }

    @ViewBuilder private var groupGutterAvatar: some View {
        if !tile && isGroup && !message.FromMe {
            if endsSenderRun {
                let avatarView = WhatsAppProfilePhoto(jid: senderKey, thumbnailSize: 28) {
                    ZStack {
                        Circle().fill(WhatsAppTheme.senderColor(for: senderKey, scheme: colorScheme).opacity(0.18))
                        Text(String(sender.prefix(1)).uppercased())
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(WhatsAppTheme.senderColor(for: senderKey, scheme: colorScheme))
                    }
                }
                .frame(width: 28, height: 28)
                .clipShape(Circle())
                if let senderReference {
                    EntityNameButton(reference: senderReference) { avatarView }
                        .accessibilityLabel(sender)
                } else {
                    avatarView.accessibilityHidden(true)
                }
            } else {
                Color.clear.frame(width: 28, height: 1)
            }
        }
    }

    var body: some View {
        let delivery = statusFooter != nil ? WhatsAppDeliveryVisual.sending : WhatsAppDeliveryVisual(message: message)
        let horizontalInset: CGFloat = isFramelessMedia ? 0 : (album != nil || message.isPhoto ? 4 : 12)
        let hasMetadata = statusFooter == nil && (message.Timestamp != nil || message.Edited == true || delivery != .none)
        HStack(alignment: .bottom, spacing: 8) {
            if !tile && message.FromMe { Spacer(minLength: 48) }
            groupGutterAvatar
                .padding(.bottom, hasReactions && !tile ? 14 : 0)
            VStack(alignment: message.FromMe ? .trailing : .leading, spacing: 3) {
                if !tile && showsSender && !message.FromMe {
                    let nameColor = WhatsAppTheme.senderColor(for: senderKey, scheme: colorScheme)
                    if let senderReference {
                        EntityNameButton(reference: senderReference) {
                            Text(verbatim: sender)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(nameColor)
                                .padding(.leading, 4)
                                .contentShape(Rectangle())
                        }
                    } else {
                        Text(verbatim: sender)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(nameColor)
                            .padding(.leading, 4)
                    }
                }
                HStack(alignment: .center, spacing: 6) {
                    if message.FromMe { reactionMenu }
                    MacWhatsAppBubbleContent(maxWidth: tile ? nil : WhatsAppTheme.macMaxBubbleWidth - 2 * horizontalInset) {
                        if message.IsForwarded == true {
                            Label("Forwarded", systemImage: "arrowshape.turn.up.right")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(message.FromMe ? WhatsAppTheme.outgoingMetaInk(colorScheme) : DS.Palette.quietText)
                        }
                        if let quote {
                            let quoteView = WhatsAppQuoteCard(
                                author: quote.author ?? "Quoted message",
                                excerpt: quote.excerpt,
                                fromMe: message.FromMe,
                                accentKey: message.quoted_sender_jid ?? quote.author ?? ""
                            )
                            if !quote.messageID.isEmpty, let onJumpToQuote {
                                Button { onJumpToQuote(quote.messageID) } label: {
                                    quoteView.contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Jump to quoted message")
                                .accessibilityLabel("\(quote.author ?? "Quoted message"): \(quote.excerpt)")
                                .accessibilityHint("Scrolls to quoted message")
                            } else {
                                quoteView
                            }
                        }
                        if message.Revoked {
                            WhatsAppDeletedMessageLabel(fromMe: message.FromMe)
                        } else if let ballot {
                            ballot
                        } else if let album {
                            album
                            if !tile, let caption = message.MediaCaption, !caption.isEmpty {
                                MacWhatsAppRichText(text: caption, mentions: message.mentions ?? [])
                                    .padding(.horizontal, 8)
                                    .padding(.top, 2)
                            }
                        } else if message.isPhoto, let loadMedia {
                            MacWhatsAppPhoto(load: loadMedia, tile: tile)
                                .overlay(alignment: .bottomTrailing) {
                                    if tile && hasReactions { reactionBadge.padding(3) }
                                }
                            if let caption = message.MediaCaption, !caption.isEmpty {
                                MacWhatsAppRichText(text: caption, mentions: message.mentions ?? [])
                                    .padding(.horizontal, 8)
                                    .padding(.top, 2)
                            }
                        } else if message.canInteract, let location = message.BananaLocation, let url = location.mapsURL {
                            Link(destination: url) {
                                Label(location.name.isEmpty ? "Open in Maps" : location.name, systemImage: "mappin.and.ellipse")
                            }
                            if !location.address.isEmpty { Text(verbatim: location.address).font(.caption).textSelection(.enabled) }
                            if location.live { Text("View live updates on your phone").font(.caption).foregroundStyle(DS.Palette.quietText) }
                            if location.live, let date = message.Timestamp {
                                Text("Location shared \(date.formatted())").font(.caption).foregroundStyle(DS.Palette.quietText)
                            }
                        } else if message.canOpenAttachment, let loadMedia {
                            MacWhatsAppAttachment(message: message, load: loadMedia)
                        } else if message.isSticker, let loadMedia {
                            MacWhatsAppSticker(load: loadMedia)
                        } else if let title = message.albumTitle {
                            Label(title, systemImage: "photo.stack")
                                .font(.callout).foregroundStyle(DS.Palette.quietText)
                        } else if let content = message.content {
                            MacWhatsAppRichText(text: content, mentions: message.mentions ?? [])
                                .layoutValue(key: MacWhatsAppInlineText.self, value: !content.contains(where: \.isNewline))
                        } else if let recoveryLabel {
                            WhatsAppRecoveryLabel(notice: recoveryLabel, online: online)
                        } else {
                            Text(message.body).italic().foregroundStyle(DS.Palette.quietText)
                        }
                        if !tile {
                            if let controls { controls }
                            if !isFramelessMedia && hasMetadata {
                                WhatsAppBubbleMeta(
                                    timestamp: message.Timestamp,
                                    edited: message.Edited == true,
                                    delivery: delivery,
                                    receiptSpoken: message.receiptLabel,
                                    fromMe: message.FromMe
                                )
                                .layoutValue(key: MacWhatsAppTrailingContent.self, value: true)
                            }
                        }
                    }
                    .foregroundStyle(message.FromMe && !isFramelessMedia ? WhatsAppTheme.outgoingPrimaryInk(colorScheme) : .primary)
                    .padding(.horizontal, horizontalInset)
                    .padding(.vertical, isFramelessMedia ? 0 : (album != nil || message.isPhoto ? 4 : 8))
                    .background(bubbleFill, in: bubbleShape)
                    .overlay(alignment: .bottomTrailing) {
                        if !tile && isFramelessMedia && hasMetadata {
                            WhatsAppBubbleMeta(
                                timestamp: message.Timestamp,
                                edited: message.Edited == true,
                                delivery: delivery,
                                receiptSpoken: message.receiptLabel,
                                fromMe: message.FromMe,
                                overMedia: true
                            )
                            .padding(6)
                        }
                    }
                    .overlay {
                        if highlighted {
                            bubbleShape
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                                .background(Color.accentColor.opacity(0.1), in: bubbleShape)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: message.FromMe ? .bottomTrailing : .bottomLeading) {
                        if hasReactions && !tile {
                            reactionBadge
                                .padding(.horizontal, 6)
                                .offset(y: 12)
                        }
                    }
                    .padding(.bottom, hasReactions && !tile ? 14 : 0)
                    if !message.FromMe { reactionMenu }
                }
                if !tile, let statusFooter {
                    statusFooter
                        .padding(.horizontal, 4)
                        .padding(.top, 2)
                }
                if !tile, let pendingReaction, pendingReaction.canRetry, let onRetryReaction, let onDismissReaction {
                    WhatsAppReactionFooter(pending: pendingReaction, onRetry: onRetryReaction, onDismiss: onDismissReaction)
                        .padding(.horizontal, 4)
                }
            }
            if !tile && !message.FromMe { Spacer(minLength: 48) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(sender)
        .accessibilityActions {
            if statusFooter == nil && canReact && message.content != nil { Button("React") { choosingEmoji = true } }
            if let onReply { Button("Reply", action: onReply) }
            if copyText != nil { Button("Copy", action: copy) }
            if hasReactions { Button("Show reactions") { showsReactors = true } }
        }
        .help(message.Timestamp?.formatted() ?? sender)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            if statusFooter == nil {
                if canReact && !message.Revoked && message.content != nil {
                    choices
                    Divider()
                }
                if let onReply { Button("Reply", action: onReply) }
                if copyText != nil { Button("Copy", action: copy) }
                if let actions { actions }
            }
        }
        .frame(maxWidth: .infinity, alignment: message.FromMe ? .trailing : .leading)
    }
}

final class MacWhatsAppInputTextView: NSTextView {
    var placeholderText = "" {
        didSet {
            if placeholderText != oldValue {
                setAccessibilityPlaceholderValue(placeholderText)
                needsDisplay = true
            }
        }
    }
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var onNavigateSuggestions: ((Int) -> Bool)? = nil
    var onPasteFile: ((URL) -> Void)? {
        didSet { updateDraggedTypes() }
    }
    var onDropTargetChange: ((Bool) -> Void)?
    var pendingFocusOnWindow = false
    private var registeredFileDrop = false

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        updateDraggedTypes()
    }

    required init?(coder: NSCoder) {
        nil
    }

    private func updateDraggedTypes() {
        let shouldRegister = onPasteFile != nil
        guard shouldRegister != registeredFileDrop else { return }
        registeredFileDrop = shouldRegister
        unregisterDraggedTypes()
        if shouldRegister {
            registerForDraggedTypes([.fileURL])
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard pendingFocusOnWindow, let window, isEditable else { return }
        pendingFocusOnWindow = false
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window, self.isEditable else { return }
            if window.makeFirstResponder(self) {
                let end = (self.string as NSString).length
                self.setSelectedRange(NSRange(location: end, length: 0))
            }
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocusChange?(false) }
        return resigned
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        needsDisplay = true
    }

    override func unmarkText() {
        super.unmarkText()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholderText.isEmpty else { return }
        let padding = textContainer?.lineFragmentPadding ?? 0
        let x = textContainerOrigin.x + padding
        let y = textContainerOrigin.y
        let rect = NSRect(
            x: x,
            y: y,
            width: max(0, bounds.width - x * 2),
            height: max(0, bounds.height - y * 2)
        )
        let activeFont = font ?? NSFont.preferredFont(forTextStyle: .body)
        (placeholderText as NSString).draw(
            in: rect,
            withAttributes: [
                .font: activeFont,
                .foregroundColor: NSColor.placeholderTextColor,
            ]
        )
    }

    override func keyDown(with event: NSEvent) {
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }
        let mods = event.modifierFlags.intersection([.shift, .option, .control, .command])
        if mods.isEmpty, event.keyCode == 125 || event.keyCode == 126,
           onNavigateSuggestions?(event.keyCode == 125 ? 1 : -1) == true { return }
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn {
            if mods == .shift || mods == .option || mods == [.shift, .option] {
                insertNewlineIgnoringFieldEditor(nil)
                scrollRangeToVisible(selectedRange())
                return
            }
            if mods.isEmpty || mods == .command {
                onSubmit?()
                return
            }
        }
        if event.keyCode == 53, mods.isEmpty, let onCancel {
            onCancel()
            return
        }
        super.keyDown(with: event)
    }

    override func insertTab(_ sender: Any?) {
        window?.selectNextKeyView(self)
    }

    override func insertBacktab(_ sender: Any?) {
        window?.selectPreviousKeyView(self)
    }

    override func paste(_ sender: Any?) {
        if let onPasteFile, let url = Self.pastedFileURL(from: NSPasteboard.general) {
            onPasteFile(url)
            return
        }
        pasteAsPlainText(sender)
    }

    private static func readableFileURL(from pasteboard: NSPasteboard) -> URL? {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else {
            return nil
        }
        return urls.first { url in
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return !isDirectory && FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false))
        }
    }

    private static func pastedFileURL(from pasteboard: NSPasteboard) -> URL? {
        if let fileURL = readableFileURL(from: pasteboard) {
            return fileURL
        }
        let plainText = pasteboard.string(forType: .string)
        guard plainText == nil || plainText?.isEmpty == true else { return nil }
        guard let pngData = pastedPNGData(from: pasteboard) else { return nil }
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "whatsapp-paste", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString.lowercased(), directoryHint: .isDirectory)
        let target = directory.appending(path: "Pasted Image.png")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try pngData.write(to: target, options: .atomic)
            return target
        } catch {
            return nil
        }
    }

    private static func pastedPNGData(from pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png), !png.isEmpty {
            return png
        }
        if let tiff = pasteboard.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return png
        }
        return nil
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if onPasteFile != nil, Self.readableFileURL(from: sender.draggingPasteboard) != nil {
            onDropTargetChange?(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDropTargetChange?(false)
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onDropTargetChange?(false)
        super.draggingEnded(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onDropTargetChange?(false)
        if let onPasteFile, let url = Self.readableFileURL(from: sender.draggingPasteboard) {
            onPasteFile(url)
            return true
        }
        return super.performDragOperation(sender)
    }
}

final class MacWhatsAppScrollView: NSScrollView {
    let textView: MacWhatsAppInputTextView
    var minLines = 1
    var maxLines = 8
    private(set) var measuredHeight: CGFloat = 28

    override init(frame frameRect: NSRect) {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 260, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 2
        layoutManager.addTextContainer(container)

        let editor = MacWhatsAppInputTextView(frame: NSRect(x: 0, y: 0, width: 260, height: 28), textContainer: container)
        editor.drawsBackground = false
        editor.backgroundColor = .clear
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isContinuousSpellCheckingEnabled = true
        editor.isAutomaticQuoteSubstitutionEnabled = true
        editor.isAutomaticDashSubstitutionEnabled = true
        editor.isAutomaticTextReplacementEnabled = true
        let bodyFont = NSFont.preferredFont(forTextStyle: .body)
        editor.font = bodyFont
        editor.typingAttributes = [
            .font: bodyFont,
            .foregroundColor: NSColor.labelColor,
        ]
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.minSize = NSSize(width: 0, height: 28)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = NSSize(width: 4, height: 6)

        self.textView = editor
        super.init(frame: frameRect)

        drawsBackground = false
        contentView.drawsBackground = false
        borderType = .noBorder
        hasHorizontalScroller = false
        hasVerticalScroller = false
        autohidesScrollers = true
        scrollerStyle = .overlay
        documentView = editor
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        refreshHeight(force: true)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func computeHeight(forWidth width: CGFloat) -> (height: CGFloat, overflows: Bool) {
        let activeFont = textView.font ?? NSFont.preferredFont(forTextStyle: .body)
        let fallbackLineHeight = ceil(activeFont.ascender - activeFont.descender + activeFont.leading)
        let lineHeight = max(
            16,
            textView.layoutManager?.defaultLineHeight(for: activeFont) ?? fallbackLineHeight
        )
        let verticalInset = textView.textContainerInset.height * 2
        let minimum = max(28, ceil(lineHeight * CGFloat(max(1, minLines)) + verticalInset))
        let maximum = max(minimum, ceil(lineHeight * CGFloat(max(minLines, maxLines)) + verticalInset))
        guard let container = textView.textContainer, let layoutManager = textView.layoutManager else {
            return (minimum, false)
        }
        let targetWidth = max(40, width - textView.textContainerInset.width * 2)
        let previousSize = container.size
        let previousTracks = container.widthTracksTextView
        if abs(previousSize.width - targetWidth) > 0.5 || previousTracks {
            container.widthTracksTextView = false
            container.size = NSSize(width: targetWidth, height: .greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container)
        let extra = layoutManager.extraLineFragmentRect
        let textHeight = max(used.height, extra.height > 0 ? extra.maxY : 0)
        if abs(previousSize.width - targetWidth) > 0.5 || previousTracks {
            container.size = previousSize
            container.widthTracksTextView = previousTracks
        }
        let raw = ceil(textHeight + verticalInset)
        return (min(max(raw, minimum), maximum), raw > maximum + 0.5)
    }

    func refreshHeight(force: Bool = false) {
        let probeWidth = contentView.bounds.width > 0 ? contentView.bounds.width : (bounds.width > 0 ? bounds.width : 260)
        let (height, overflows) = computeHeight(forWidth: probeWidth)
        if hasVerticalScroller != overflows {
            hasVerticalScroller = overflows
        }
        if abs(textView.minSize.height - height) > 0.5 {
            textView.minSize = NSSize(width: 0, height: height)
        }
        if force || abs(height - measuredHeight) > 0.5 {
            measuredHeight = height
            invalidateIntrinsicContentSize()
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: measuredHeight)
    }

    override func layout() {
        super.layout()
        let contentWidth = contentView.bounds.width
        if contentWidth > 0, abs(textView.frame.width - contentWidth) > 0.5 {
            textView.frame.size.width = contentWidth
        }
        refreshHeight()
    }
}

struct MacWhatsAppTextEditor: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    var minLines: Int = 1
    var maxLines: Int = 8
    var isDisabled: Bool = false
    var isFocused: Binding<Bool>? = nil
    var isDropTargeted: Binding<Bool>? = nil
    var focusRequest: Int = 0
    var accessibilityLabel: String = "Message"
    var accessibilityIdentifier: String? = nil
    var onSubmit: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil
    var onPasteFile: ((URL) -> Void)? = nil
    var onNavigateSuggestions: ((Int) -> Bool)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> MacWhatsAppScrollView {
        let scrollView = MacWhatsAppScrollView()
        let textView = scrollView.textView
        textView.delegate = context.coordinator
        applyConfiguration(to: scrollView, context: context)
        textView.string = text
        scrollView.refreshHeight(force: true)
        if focusRequest > 0 {
            context.coordinator.lastFocusRequest = focusRequest
            requestFocus(for: textView)
        }
        return scrollView
    }

    func updateNSView(_ nsView: MacWhatsAppScrollView, context: Context) {
        context.coordinator.parent = self
        applyConfiguration(to: nsView, context: context)
        let textView = nsView.textView
        if !textView.hasMarkedText(), textView.string != text {
            textView.string = text
            let end = (text as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))
            if text.isEmpty {
                textView.undoManager?.removeAllActions()
            }
            textView.needsDisplay = true
            nsView.refreshHeight(force: true)
            textView.scrollRangeToVisible(textView.selectedRange())
        }
        if focusRequest != context.coordinator.lastFocusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            requestFocus(for: textView)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MacWhatsAppScrollView, context: Context) -> CGSize? {
        guard let proposedWidth = proposal.width, proposedWidth.isFinite, proposedWidth > 0 else {
            return nil
        }
        let (height, overflows) = nsView.computeHeight(forWidth: proposedWidth)
        if nsView.hasVerticalScroller != overflows {
            nsView.hasVerticalScroller = overflows
        }
        return CGSize(width: proposedWidth, height: height)
    }

    private func applyConfiguration(to scrollView: MacWhatsAppScrollView, context: Context) {
        scrollView.minLines = minLines
        scrollView.maxLines = maxLines
        let textView = scrollView.textView
        textView.placeholderText = placeholder
        textView.isEditable = !isDisabled
        textView.textColor = isDisabled ? .disabledControlTextColor : .labelColor
        textView.setAccessibilityLabel(accessibilityLabel)
        textView.setAccessibilityIdentifier(accessibilityIdentifier)
        textView.onSubmit = onSubmit
        textView.onCancel = onCancel
        textView.onPasteFile = onPasteFile
        textView.onNavigateSuggestions = onNavigateSuggestions
        let coordinator = context.coordinator
        textView.onFocusChange = { [weak coordinator] focused in
            coordinator?.updateFocus(focused)
        }
        textView.onDropTargetChange = { [weak coordinator] targeted in
            coordinator?.updateDropTarget(targeted)
        }
    }

    private func requestFocus(for textView: MacWhatsAppInputTextView) {
        guard !isDisabled else { return }
        guard let window = textView.window else {
            textView.pendingFocusOnWindow = true
            return
        }
        textView.pendingFocusOnWindow = false
        DispatchQueue.main.async { [weak textView, weak window] in
            guard let textView, let window, textView.window === window, textView.isEditable else { return }
            if window.makeFirstResponder(textView) {
                let end = (textView.string as NSString).length
                textView.setSelectedRange(NSRange(location: end, length: 0))
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MacWhatsAppTextEditor
        var lastFocusRequest = 0

        init(_ parent: MacWhatsAppTextEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? MacWhatsAppInputTextView else { return }
            let updated = textView.string
            if parent.text != updated {
                parent.text = updated
            }
            textView.needsDisplay = true
            if let scrollView = textView.enclosingScrollView as? MacWhatsAppScrollView {
                scrollView.refreshHeight()
            }
            textView.scrollRangeToVisible(textView.selectedRange())
        }

        func updateFocus(_ focused: Bool) {
            guard let binding = parent.isFocused, binding.wrappedValue != focused else { return }
            DispatchQueue.main.async {
                if binding.wrappedValue != focused {
                    binding.wrappedValue = focused
                }
            }
        }

        func updateDropTarget(_ targeted: Bool) {
            guard let binding = parent.isDropTargeted, binding.wrappedValue != targeted else { return }
            DispatchQueue.main.async {
                if binding.wrappedValue != targeted {
                    binding.wrappedValue = targeted
                }
            }
        }
    }
}

struct MacWhatsAppEditorSurface<Content: View>: View {
    let isFocused: Bool
    var isDropTargeted = false
    var cornerRadius: CGFloat = 12
    @ViewBuilder let content: () -> Content

    private var strokeColor: Color {
        if isDropTargeted { return Color.accentColor }
        if isFocused { return Color.accentColor.opacity(0.75) }
        return Color(nsColor: .separatorColor)
    }

    private var strokeWidth: CGFloat {
        if isDropTargeted { return 2 }
        if isFocused { return 1.5 }
        return 1
    }

    var body: some View {
        content()
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(strokeColor, lineWidth: strokeWidth)
                    .allowsHitTesting(false)
            }
    }
}

@MainActor
final class MacWhatsAppDraftHolder: ObservableObject {
    let controller: MacWhatsAppDraftController

    init(draftKey: String, defaults: UserDefaults = .standard) {
        self.controller = MacWhatsAppDraftController(draftKey: draftKey, defaults: defaults)
    }
}

@MainActor
final class MacWhatsAppDraftController: ObservableObject {
    @Published var text = ""
    @Published var mentions: [WhatsAppMention] = []
    @Published var quoteID = ""
    @Published var quoteName = ""
    @Published var quoteSender = ""
    @Published var quotePreview = ""
    @Published var attachment: URL?
    @Published var focusRequest = 0

    let draftKey: String
    private let defaults: UserDefaults
    private var onPresenceChange: ((Bool) -> Void)?
    private var loaded = false
    private var lastReportedPresence: Bool?
    private var persistTask: Task<Void, Never>?
    private var terminationObserver: (any NSObjectProtocol)?

    init(draftKey: String, defaults: UserDefaults = .standard, onPresenceChange: ((Bool) -> Void)? = nil) {
        self.draftKey = draftKey
        self.defaults = defaults
        self.onPresenceChange = onPresenceChange
        loadIfNeeded()
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.flush()
            }
        }
    }

    deinit {
        persistTask?.cancel()
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
    }

    func setPresenceHandler(_ handler: ((Bool) -> Void)?) {
        onPresenceChange = handler
    }

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        text = defaults.string(forKey: draftKey) ?? ""
        if let data = defaults.data(forKey: draftKey + ".mentions"),
           let decoded = try? JSONDecoder().decode([WhatsAppMention].self, from: data) {
            mentions = decoded
        }
        quoteID = defaults.string(forKey: draftKey + ".quote") ?? ""
        quoteName = defaults.string(forKey: draftKey + ".quoteName") ?? ""
        quoteSender = defaults.string(forKey: draftKey + ".quoteSender") ?? ""
        quotePreview = defaults.string(forKey: draftKey + ".quotePreview") ?? ""
        lastReportedPresence = !text.isEmpty
    }

    func applyEdit(_ newText: String, isGroup: Bool) -> Bool {
        loadIfNeeded()
        let beginsMention = isGroup && attachment == nil && newText == text + "@" &&
            (text.isEmpty || text.last?.isWhitespace == true)
        if !mentions.isEmpty {
            mentions = WhatsAppMention.afterEditing(text, to: newText, mentions: mentions)
        }
        text = newText
        schedulePersist()
        notifyPresenceIfChanged()
        return beginsMention
    }

    func setQuote(id: String, sender: String, name: String, preview: String) {
        loadIfNeeded()
        quoteID = id
        quoteSender = sender
        quoteName = name
        quotePreview = preview
        persistQuote()
        requestFocus()
    }

    func clearQuote() {
        loadIfNeeded()
        quoteID = ""
        quoteSender = ""
        quoteName = ""
        quotePreview = ""
        persistQuote()
    }

    func beginMention() {
        loadIfNeeded()
        if !text.hasSuffix("@") {
            let separator = text.isEmpty || text.last?.isWhitespace == true ? "" : " "
            _ = applyEdit(text + separator + "@", isGroup: true)
        }
        requestFocus()
    }

    func insertMention(jid: String, name: String) {
        loadIfNeeded()
        (text, mentions) = WhatsAppMention.picking(jid: jid, name: name, in: text, mentions: mentions)
        flush()
        notifyPresenceIfChanged()
        requestFocus()
    }

    func applySuggestion(_ suggestion: String) {
        loadIfNeeded()
        guard text.isEmpty else { return }
        text = suggestion
        flush()
        notifyPresenceIfChanged()
        requestFocus()
    }

    func setAttachment(_ url: URL?) {
        loadIfNeeded()
        attachment = url
        if url != nil {
            requestFocus()
        }
    }

    func requestFocus() {
        focusRequest += 1
    }

    func flush() {
        persistTask?.cancel()
        persistTask = nil
        guard loaded else { return }
        if text.isEmpty {
            defaults.removeObject(forKey: draftKey)
        } else {
            defaults.set(text, forKey: draftKey)
        }
        if mentions.isEmpty {
            defaults.removeObject(forKey: draftKey + ".mentions")
        } else if let encoded = try? JSONEncoder().encode(mentions) {
            defaults.set(encoded, forKey: draftKey + ".mentions")
        }
    }

    func clearAfterSend() {
        loadIfNeeded()
        persistTask?.cancel()
        persistTask = nil
        text = ""
        mentions = []
        quoteID = ""
        quoteName = ""
        quoteSender = ""
        quotePreview = ""
        attachment = nil
        defaults.removeObject(forKey: draftKey)
        defaults.removeObject(forKey: draftKey + ".mentions")
        defaults.removeObject(forKey: draftKey + ".quote")
        defaults.removeObject(forKey: draftKey + ".quoteName")
        defaults.removeObject(forKey: draftKey + ".quoteSender")
        defaults.removeObject(forKey: draftKey + ".quotePreview")
        notifyPresenceIfChanged()
    }

    private func schedulePersist() {
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            self?.flush()
        }
    }

    private func persistQuote() {
        if quoteID.isEmpty {
            defaults.removeObject(forKey: draftKey + ".quote")
            defaults.removeObject(forKey: draftKey + ".quoteName")
            defaults.removeObject(forKey: draftKey + ".quoteSender")
            defaults.removeObject(forKey: draftKey + ".quotePreview")
        } else {
            defaults.set(quoteID, forKey: draftKey + ".quote")
            defaults.set(quoteName, forKey: draftKey + ".quoteName")
            defaults.set(quoteSender, forKey: draftKey + ".quoteSender")
            defaults.set(quotePreview, forKey: draftKey + ".quotePreview")
        }
    }

    private func notifyPresenceIfChanged() {
        let hasText = !text.isEmpty
        if lastReportedPresence != hasText {
            lastReportedPresence = hasText
            onPresenceChange?(hasText)
        }
    }
}

struct MacWhatsAppComposer<MenuItems: View>: View {
    @ObservedObject var controller: MacWhatsAppDraftController
    let isGroup: Bool
    let online: Bool
    let sending: Bool
    let unconfirmed: Bool
    let drafting: Bool
    let onTriggerMention: () -> Void
    let onSend: () -> Void
    let onAttachmentBlockedByMentions: () -> Void
    var privateReply: WhatsAppPrivateReplyContext? = nil
    var onCancelPrivateReply: () -> Void = {}
    var mentionCandidates: [(id: String, name: String)] = []
    var mentionsLoading = false
    var showsMentions = false
    var onDismissMentions: () -> Void = {}
    @ViewBuilder let menuItems: (MacWhatsAppDraftController) -> MenuItems
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedMention = 0
    @State private var isFocused = false
    @State private var isDropTargeted = false

    private var canSend: Bool {
        online && !sending && !unconfirmed &&
            (controller.attachment != nil || !controller.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var borderColor: Color {
        if isDropTargeted { return Color.accentColor }
        if isFocused { return Color.accentColor.opacity(0.75) }
        return WhatsAppTheme.composerBorder(colorScheme)
    }

    private var borderWidth: CGFloat {
        if isDropTargeted { return 2 }
        if isFocused { return 1.5 }
        return 1
    }

    private func attachmentSymbol(for url: URL) -> String {
        if let type = UTType(filenameExtension: url.pathExtension) {
            if type.conforms(to: .image) { return "photo" }
            if type.conforms(to: .movie) || type.conforms(to: .video) { return "film" }
            if type.conforms(to: .audio) { return "waveform" }
            if type.conforms(to: .pdf) || type.conforms(to: .text) { return "doc" }
        }
        return "paperclip"
    }

    private func handleIncomingFile(_ url: URL) {
        if controller.mentions.isEmpty {
            controller.setAttachment(url)
        } else {
            onAttachmentBlockedByMentions()
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !sending else { return false }
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: URL.self) }) else {
            return false
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url, url.isFileURL else { return }
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard !isDirectory else { return }
            Task { @MainActor in
                handleIncomingFile(url)
            }
        }
        return true
    }

    private var matches: [(id: String, name: String)] {
        let query = WhatsAppMention.query(in: controller.text) ?? ""
        return mentionCandidates.filter { query.isEmpty || $0.name.range(of: query, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }
    }

    private func pickMention(_ member: (id: String, name: String)) {
        controller.insertMention(jid: member.id, name: member.name)
        onDismissMentions()
    }

    private var mentionBar: some View {
        let options = matches
        return Group {
            if options.isEmpty {
                HStack {
                    if mentionsLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("No matching participants").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(options.enumerated()), id: \.element.id) { index, member in
                                Button { pickMention(member) } label: {
                                    Text(member.name)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 8)
                                        .frame(height: 24)
                                        .background(Color.accentColor.opacity(index == selectedMention ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 5))
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(index == selectedMention ? .isSelected : [])
                            }
                        }
                    }
                    .frame(height: CGFloat(min(options.count, 5)) * 24)
                    .onChange(of: selectedMention) { _, index in
                        if options.indices.contains(index) { scroll.scrollTo(options[index].id) }
                    }
                }
            }
        }
        .padding(6)
        .onChange(of: options.map(\.id)) { _, _ in selectedMention = 0 }
        .onAppear { selectedMention = 0 }
    }

    private func quoteBanner(author: String, excerpt: String, key: String, cancelLabel: String, cancel: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            WhatsAppQuoteCard(author: author, excerpt: excerpt, fromMe: false, accentKey: key, fillsWidth: true)
            Button(action: cancel) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(cancelLabel)
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsMentions {
                mentionBar
            }
            if let privateReply {
                quoteBanner(
                    author: "Replying privately to \(privateReply.senderName)",
                    excerpt: privateReply.excerpt,
                    key: privateReply.senderJID,
                    cancelLabel: "Cancel private reply",
                    cancel: onCancelPrivateReply
                )
            } else if !controller.quoteID.isEmpty {
                quoteBanner(
                    author: controller.quoteName,
                    excerpt: controller.quotePreview,
                    key: controller.quoteSender,
                    cancelLabel: "Cancel reply",
                    cancel: controller.clearQuote
                )
            }
            if let attachment = controller.attachment {
                HStack(spacing: 8) {
                    Image(systemName: attachmentSymbol(for: attachment))
                        .foregroundStyle(.secondary)
                    Text(attachment.lastPathComponent)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button { controller.setAttachment(nil) } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove attachment")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 8)
                .padding(.top, 8)
            }
            HStack(alignment: .bottom, spacing: 6) {
                Menu {
                    menuItems(controller)
                } label: {
                    Color.clear
                        .frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.08), in: Circle())
                .overlay {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(sending ? .tertiary : .secondary)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .contentShape(Circle())
                .accessibilityLabel("Add to message")
                .disabled(sending)

                MacWhatsAppTextEditor(
                    text: Binding(
                        get: { controller.text },
                        set: { value in
                            if controller.applyEdit(value, isGroup: isGroup) {
                                onTriggerMention()
                            } else if showsMentions && WhatsAppMention.query(in: value) == nil {
                                onDismissMentions()
                            }
                        }
                    ),
                    placeholder: "Message via WhatsApp",
                    minLines: 1,
                    maxLines: 8,
                    isDisabled: sending,
                    isFocused: $isFocused,
                    isDropTargeted: $isDropTargeted,
                    focusRequest: controller.focusRequest,
                    accessibilityLabel: "Message via WhatsApp",
                    accessibilityIdentifier: "mail.whatsApp.composer",
                    onSubmit: {
                        if showsMentions && matches.indices.contains(selectedMention) {
                            pickMention(matches[selectedMention])
                        } else if canSend { onSend() }
                    },
                    onCancel: {
                        if showsMentions {
                            onDismissMentions()
                        } else if privateReply != nil {
                            onCancelPrivateReply()
                        } else if !controller.quoteID.isEmpty {
                            controller.clearQuote()
                        } else {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                        }
                    },
                    onPasteFile: handleIncomingFile,
                    onNavigateSuggestions: { direction in
                        guard showsMentions, !matches.isEmpty else { return false }
                        selectedMention = (selectedMention + direction + matches.count) % matches.count
                        return true
                    }
                )
                .frame(maxWidth: .infinity)

                if drafting {
                    ProgressView("Drafting reply")
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 28, height: 28)
                }

                Button {
                    if canSend { onSend() }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(canSend ? Color.white : Color.secondary)
                        .frame(width: 28, height: 28)
                        .background(
                            canSend ? WhatsAppTheme.sendButtonFill(colorScheme) : Color.primary.opacity(0.08),
                            in: Circle()
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(sending ? "Sending" : "Send")
                .help("Send (Return)")
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSend)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(WhatsAppTheme.composerSurface(colorScheme))
                .onTapGesture {
                    if !isFocused && !sending {
                        controller.requestFocus()
                    }
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(borderColor, lineWidth: borderWidth)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.06), radius: 4, y: 1)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleDrop)
    }
}
#endif

#if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import AppKit
import SwiftUI
import UniformTypeIdentifiers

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
            return !isDirectory && FileManager.default.isReadableFile(atPath: url.path)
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

    func insertMention(jid: String, name: String) {
        loadIfNeeded()
        let prefix = text.hasSuffix("@")
            ? String(text.dropLast())
            : text + (text.isEmpty || text.last?.isWhitespace == true ? "" : " ")
        let token = "@" + name
        let updated = prefix + token + " "
        let adjusted = mentions.isEmpty ? [] : WhatsAppMention.afterEditing(text, to: updated, mentions: mentions)
        let item = WhatsAppMention(
            range: NSRange(location: prefix.utf16.count, length: token.utf16.count),
            jid: jid,
            name: name
        )
        text = updated
        mentions = adjusted + [item]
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
    @ViewBuilder let menuItems: (MacWhatsAppDraftController) -> MenuItems
    @State private var isFocused = false
    @State private var isDropTargeted = false

    private var canSend: Bool {
        online && !sending && !unconfirmed &&
            (controller.attachment != nil || !controller.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var borderColor: Color {
        if isDropTargeted { return Color.accentColor }
        if isFocused { return Color.accentColor.opacity(0.75) }
        return Color(nsColor: .separatorColor)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !controller.quoteID.isEmpty {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(controller.quoteName)
                            .font(.caption.weight(.semibold))
                        Text(controller.quotePreview)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.leading, 8)
                    Spacer(minLength: 8)
                    Button { controller.clearQuote() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel reply")
                }
                .padding(.vertical, 6)
                .padding(.trailing, 8)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 3)
                        .padding(.vertical, 4)
                }
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 8)
                .padding(.top, 8)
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
                            }
                        }
                    ),
                    placeholder: online ? "Message via WhatsApp" : "WhatsApp offline",
                    minLines: 1,
                    maxLines: 8,
                    isDisabled: sending,
                    isFocused: $isFocused,
                    isDropTargeted: $isDropTargeted,
                    focusRequest: controller.focusRequest,
                    accessibilityLabel: "Message via WhatsApp",
                    accessibilityIdentifier: "mail.whatsApp.composer",
                    onSubmit: { if canSend { onSend() } },
                    onCancel: {
                        if !controller.quoteID.isEmpty {
                            controller.clearQuote()
                        } else {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                        }
                    },
                    onPasteFile: handleIncomingFile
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
                            canSend ? Color.accentColor : Color.primary.opacity(0.08),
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
                .fill(Color(nsColor: .textBackgroundColor))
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

#if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import CoreImage.CIFilterBuiltins
import SwiftUI

struct MacMessagesView: View {
    @ObservedObject private var account = MacWhatsAppAccount.shared
    @ObservedObject private var mail = MailApplication.shared

    private struct RefreshKey: Equatable { let account: String?; let limit: Int }

    var body: some View {
        Group {
            if account.scope.showsMailList(whatsAppLinked: account.accountID != nil) {
                MailSection()
            } else if account.scope == .whatsApp && account.accountID == nil {
                WhatsAppLinkView(account: account, retry: account.connect, cancel: { account.cancelPairing() })
                    .macToolbarLeading { PageTitleText(title: "WhatsApp") }
            } else {
                MacMessagesInbox(account: account, mail: account.scope == .all ? mail.session : nil)
                    .macToolbarLeading { PageTitleText(title: account.draftsOnly ? "Drafts" : (account.scope == .all ? "Inbox" : "WhatsApp")) }
            }
        }
        .environment(\.whatsAppDirectory, account)
        .environment(\.whatsAppPhotoSession, account.connection == .online ? account.accountID : nil)
        .task { mail.start(); account.resume() }
        .task(id: RefreshKey(account: account.accountID, limit: account.listLimit)) {
            guard let id = account.accountID else { return }
            var first = true
            while !Task.isCancelled {
                await account.refresh(account: id, force: first)
                first = false
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
        }
    }
}

struct MessagesAddAccountMenu: View {
    let source: MailLiveSource
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var account = MacWhatsAppAccount.shared

    var body: some View {
        Menu("Add account") {
            Button("Google") { MailAccountActions.shared.add(source: source) }
            if account.accountID == nil {
                Button("WhatsApp") { openWindow(id: WhatsAppSetupWindow.id) }
            }
        }
    }
}

struct WhatsAppSettingsSection: View {
    @ObservedObject private var account = MacWhatsAppAccount.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Section("WhatsApp") {
            if account.accountID == nil {
                Button("Add WhatsApp account") { openWindow(id: WhatsAppSetupWindow.id) }
            } else if account.connection == .revoked || account.connection == .failed {
                Button("Reconnect WhatsApp") { openWindow(id: WhatsAppSetupWindow.id) }
            } else {
                LabeledContent("WhatsApp account", value: "Linked")
            }
        }
        .task { account.resume() }
    }
}

struct WhatsAppSetupWindow: View {
    static let id = "whatsapp-account-setup"
    @ObservedObject private var account = MacWhatsAppAccount.shared
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        WhatsAppLinkView(account: account, retry: account.startConnection, cancel: close)
            .frame(width: 420, height: 400)
            .onAppear { account.startConnection() }
            .onChange(of: account.connection) { _, state in
                if state == .online { close() }
            }
            .onChange(of: account.accountID) { _, id in
                if id != nil { close() }
            }
            .onDisappear {
                if account.isPairing { account.cancelPairing(returnToInbox: false) }
            }
    }

    private func close() { dismissWindow(id: Self.id) }
}

private struct WhatsAppLinkView: View {
    @ObservedObject var account: MacWhatsAppAccount

    let retry: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            switch account.connection {
            case let .qr(code):
                if let qr = Self.image(code) {
                    Image(decorative: qr, scale: 1).interpolation(.none).resizable()
                        .frame(width: 224, height: 224).padding(16).background(.white)
                }
                Text("In WhatsApp on your phone, open Linked Devices and scan this code.")
                Button("Cancel", action: cancel)
            case .linking:
                ProgressView("Connecting to WhatsApp…")
                Button("Cancel", action: cancel)
            default:
                if account.connection == .failed { Text("Couldn’t connect to WhatsApp.") }
                Button("Link WhatsApp", action: retry)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static func image(_ code: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        guard let image = filter.outputImage else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }
}

private struct MacMessagesInbox: View {
    @ObservedObject var account: MacWhatsAppAccount
    let mail: MailSession?
    @State private var rows: [MailRow] = []
    @State private var moreMail = false
    @State private var selectedEmail: MailConversationID?
    private struct MailSubscription: Equatable { let session: ObjectIdentifier?; let drafts: Bool; let limit: Int }

    private enum Entry: Identifiable {
        case email(MailRow), chat(WhatsAppChat)
        var id: String {
            switch self { case let .email(row): "mail:" + row.id.text; case let .chat(chat): "wa:" + chat.id }
        }
        var date: Date {
            switch self { case let .email(row): row.date; case let .chat(chat): chat.last_message_ts }
        }
    }

    private var entries: [Entry] {
        let chats = account.draftsOnly ? Array(account.draftChats.values) : account.chats
        return ((mail == nil ? [] : rows.map(Entry.email)) + chats.map(Entry.chat)).sorted {
            $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date
        }
    }

    var body: some View {
        let displayedEntries = entries
        VStack(spacing: 0) {
            if account.connection == .failed || account.connection == .revoked {
                HStack {
                    Text("WhatsApp is disconnected.")
                    Button("Reconnect") { account.connect() }
                }.padding(8)
            } else if account.connection == .offline || account.connection == .linking {
                Text("Connecting to WhatsApp…").foregroundStyle(.secondary).padding(8)
            }
            if case .qr = account.connection { WhatsAppLinkView(account: account, retry: account.connect, cancel: { account.cancelPairing() }) }
            else {
                if account.readFailed { Text("WhatsApp history couldn’t refresh. Trying again…").font(.caption) }
                MacMessagesSplit {
                    VStack(spacing: 0) {
                        List(selection: Binding(get: {
                            account.selected.map { "wa:" + $0.id } ?? selectedEmail.map { "mail:" + $0.text }
                        }, set: { id in
                            guard let entry = displayedEntries.first(where: { $0.id == id }) else { return }
                            switch entry {
                            case let .chat(chat):
                                if selectedEmail != nil { mail?.close() }
                                selectedEmail = nil
                                account.selected = chat
                            case let .email(row):
                                if account.draftsOnly {
                                    ShellMailOpener.open(row.id, scope: MailScope(place: .mailbox(.drafts)))
                                } else if let mail {
                                    account.selected = nil
                                    selectedEmail = row.id
                                    mail.openFromPush(row.id)
                                }
                            }
                        })) {
                            ForEach(displayedEntries) { entry in
                                switch entry {
                                case let .email(row):
                                    MacConversationRow(title: MailRowDisplay.who(for: row), subject: row.subject.isEmpty ? "(No subject)" : row.subject,
                                                       preview: row.snippet, date: row.date, unread: row.isUnread, isEmail: true).tag(entry.id)
                                case let .chat(chat):
                                    MacConversationRow(title: account.names.title(chat), subject: nil, preview: account.previews[chat.id] ?? "",
                                                       date: chat.last_message_ts, unread: chat.unread, isEmail: false, portraitJID: chat.kind == "dm" ? account.names.key(chat.jid) : nil).tag(entry.id)
                                }
                            }
                            if (!account.draftsOnly && account.moreChats) || (mail != nil && moreMail) {
                                Button("Show more conversations") { account.listLimit += 50 }
                                    .selectionDisabled()
                            }
                        }
                        .overlay {
                            if displayedEntries.isEmpty && !account.readFailed {
                                if account.refreshID == 0 && !account.draftsOnly { ProgressView("Loading conversations…") }
                                else { Text(account.draftsOnly ? "No drafts" : "No conversations").foregroundStyle(.secondary) }
                            }
                        }

                    }
                } reader: {
                    if let chat = account.selected, let id = account.accountID {
                        WhatsAppConversationView(account: account, accountID: id, chat: chat)
                            .environment(\.whatsAppDirectory, account)
                            .id(id + ":" + chat.id)
                    } else if let mail, selectedEmail != nil {
                        MixedEmailReader(session: mail, navigation: mail.navigation, selection: $selectedEmail)
                    } else {
                        ContentUnavailableView("Select a conversation", systemImage: "bubble.left.and.bubble.right")
                            .frame(minWidth: 240)
                    }
                }
            }
        }
        .onChange(of: account.draftsOnly) {
            selectedEmail = nil
        }
        .task(id: MailSubscription(session: mail.map(ObjectIdentifier.init), drafts: account.draftsOnly, limit: account.listLimit)) {
            guard let mail else { return }
            let screen = UUID()
            mail.enter(screen: screen)
            let subscription = mail.source.observeList(MailScope(place: .mailbox(account.draftsOnly ? .drafts : .inbox)),
                                                       limit: max(account.listLimit, mail.windowRows)) { rows = $0.rows; moreMail = $0.hasMore }
            defer { subscription.cancel(); mail.leave(screen: screen) }
            while !Task.isCancelled { do { try await Task.sleep(for: .seconds(3600)) } catch { return } }
        }
    }
}

private struct MixedEmailReader: View {
    let session: MailSession
    @ObservedObject var navigation: MailNavigation
    @Binding var selection: MailConversationID?

    var body: some View {
        Group {
            if let reader = navigation.reader {
                MailConversationScreen(session: session, reader: reader, inlineComposer: true)
                    .id(reader.id)
            } else {
                ContentUnavailableView("Select a conversation", systemImage: "envelope")
            }
        }
        .sheet(isPresented: Binding(get: { navigation.composer.map { $0.host == nil } ?? false },
                                    set: { if !$0 { session.closeComposer() } })) {
            if let composer = navigation.composer { MailComposerSheet(session: session, model: composer) }
        }
        .onChange(of: navigation.open) { _, open in selection = open }
    }
}

private struct WhatsAppConversationView: View {
    @ObservedObject var account: MacWhatsAppAccount
    let accountID: String
    let chat: WhatsAppChat
    @State private var messages: [WhatsAppText] = []
    @State private var quotes: [String: WhatsAppInbox.Quote] = [:]
    @State private var reactions: [String: [String: String]] = [:]
    @State private var reacting = Set<String>()
    @State private var reactionNotice: String?
    @State private var cursor: String?
    @State private var earlierPage: String?
    private struct PageRequest: Hashable { let refresh: Int; let cursor: String? }
    @State private var newerReactions: [String: [String: String]] = [:]
    private var recoveryNotices: [WhatsAppRecovery.Notice] {
        account.recovery.notices.filter { account.names.key($0.chat) == account.names.key(chat.id) }
    }
    @State private var notice: String?
    @State private var items: [WhatsAppInbox.ChatItem] = []
    private enum ChatRow: Identifiable {
        case message(WhatsAppInbox.ChatItem)
        case waiting(WhatsAppRecovery.Notice)

        var id: String {
            switch self {
            case let .message(message): message.id
            case let .waiting(notice): notice.id
            }
        }
    }

    private var chatRows: [ChatRow] {
        var rows = items.map(ChatRow.message)
        if earlierPage == nil && !recoveryNotices.isEmpty {
            var seen = Set(messages.map(\.id))
            rows += recoveryNotices.filter { seen.insert($0.id).inserted }.map(ChatRow.waiting)
        }
        return rows
    }

    private var sending: Bool { account.sendingThreads.contains(accountID + ":" + chat.id) }
    @State private var drafting = false
    @AppStorage private var draft: String
    @AppStorage private var unconfirmed: Bool

    init(account: MacWhatsAppAccount, accountID: String, chat: WhatsAppChat) {
        self.account = account
        self.accountID = accountID
        self.chat = chat
        let reply = WhatsAppReply(account: accountID, jid: chat.id)
        _draft = AppStorage(wrappedValue: "", reply.draftKey)
        _unconfirmed = AppStorage(wrappedValue: false, reply.pendingKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(account.names.title(chat)).font(.headline)
            Divider()
            if earlierPage != nil {
                Button("Back to latest") { newerReactions = [:]; earlierPage = nil }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let cursor {
                        Button("Earlier messages") {
                            newerReactions = reactions
                            earlierPage = cursor
                        }
                    }
                    ForEach(chatRows) { row in
                        switch row {
                        case let .waiting(notice):
                            WhatsAppRecoveryLabel(notice: notice, online: account.connection == .online)
                        case let .message(item):
                            if let notice = item.message.BananaNotice {
                                Text(notice).font(.caption).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .center)
                            } else if item.photos.isEmpty {
                                bubble(item.message)
                            } else {
                                bubble(item.message, album: AnyView(
                                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3, alignment: .topLeading), count: 2), alignment: .leading, spacing: 3) {
                                        ForEach(item.photos) { photo in bubble(photo, tile: true) }
                                    }.frame(maxWidth: 320)
                                ))
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.top, for: .alignment)
            Divider()
            if let reactionNotice { Text(reactionNotice).font(.callout) }
            if let notice { Text(notice).font(.callout) }
            if unconfirmed && !sending {
                Text("Send unconfirmed. Check the conversation before sending again.")
                Button("I’ve checked the conversation") { unconfirmed = false }
            }
            TextField("Message via WhatsApp", text: Binding(get: { draft }, set: { save($0) }), axis: .vertical)
                .lineLimit(1...8).disabled(sending)
            HStack {
                Button(drafting ? "Drafting…" : "Draft reply") {
                    drafting = true
                    Task { await suggest() }
                }.disabled(drafting || sending || !draft.isEmpty || messages.isEmpty)
                Spacer()
                Button(sending ? "Sending…" : "Send") {
                    let text = draft
                    Task { await account.send(text, to: chat.id, account: accountID) }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(account.connection != .online || sending || unconfirmed || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding().frame(minWidth: 260)
        .task(id: PageRequest(refresh: account.refreshID, cursor: earlierPage)) { await load(page: earlierPage) }
    }

    private func load(page: String? = nil) async {
        do {
            let data = try await account.read(page.map { .earlier(chat.id, $0) } ?? .history(chat.id), account: accountID)
            let records = try WhatsAppInbox.records(data)
            await account.resolveNames(WhatsAppInbox.identities(records), account: accountID)
            guard account.accountID == accountID, !Task.isCancelled else { return }
            account.rememberHistory(records)
            let history = try WhatsAppInbox.timeline(data, in: chat.id, names: account.names, newer: page == nil ? [:] : newerReactions)
            guard !Task.isCancelled else { return }
            cursor = history.cursor
            if quotes != history.quotes { quotes = history.quotes }
            if reactions != history.reactions { reactions = history.reactions }
            notice = nil
            if messages != history.messages { messages = history.messages }
            let grouped = WhatsAppInbox.chatItems(history.messages, names: account.names)
            if items != grouped { items = grouped }
        } catch { if !Task.isCancelled { notice = page == nil ? "Couldn’t load this conversation." : "History changed. Reopen the latest messages to continue." } }
    }

    private func bubble(_ message: WhatsAppText, tile: Bool = false, album: AnyView? = nil) -> MacMessageBubble {
        let sender = message.FromMe ? "You" : (chat.kind == "dm" ? account.names.person(chat.jid, suggested: WhatsAppNames.human(chat.name) ?? message.SenderName) : account.names.person(message.SenderJID, suggested: message.SenderName))
        let participant = message.FromMe ? account.names.linkedJID : (chat.kind == "dm" ? chat.jid : message.SenderJID)
        let reference = participant.flatMap { EntityReference.whatsAppParticipant(account.names.key($0), name: sender) }
        return MacMessageBubble(message: message, sender: sender, senderReference: reference,
            quote: quotes[message.id], reactions: reactions[message.id] ?? [:],
            canReact: account.connection == .online && !reacting.contains(message.id) && (reactionSender(message) != nil),
            recoveryLabel: recoveryNotices.first { $0.id == message.id }, online: account.connection == .online,
            ballot: message.BananaPoll.map { poll in
                AnyView(MacPollView(poll: poll, mine: poll.selection(names: account.names), online: account.connection == .online,
                                    ballotKey: "whatsApp.pendingVote." + accountID + ":" + message.ChatJID + ":" + message.id) { options in
                    let result = try await account.read(.vote(chat: message.ChatJID, poll: message.id, options: options), account: accountID)
                    guard try WhatsAppInbox.acceptedVote(result, in: message.ChatJID, target: message.id, options: options, names: account.names) else {
                        throw WhatsAppInbox.Failure.invalidResponse
                    }
                    await load(page: earlierPage)
                })
            }, album: album, tile: tile, loadMedia: { try await account.inlineMedia(message, account: accountID, recover: $0) }) { emoji in
                Task { await react(emoji, to: message) }
            }
    }

    private func reactionSender(_ message: WhatsAppText) -> String? {
        if !message.SenderJID.isEmpty && !message.SenderJID.hasSuffix("@g.us") { return message.SenderJID }
        if message.FromMe { return chat.kind == "group" ? account.names.linkedJID : "" }
        return chat.kind == "group" ? nil : chat.jid
    }

    private func react(_ emoji: String, to message: WhatsAppText) async {
        guard let sender = reactionSender(message), account.connection == .online, reacting.insert(message.id).inserted else { return }
        defer { reacting.remove(message.id) }
        do {
            let data = try await account.read(.react(chat: chat.id, message: message.id, sender: sender, emoji: emoji), account: accountID)
            guard try WhatsAppInbox.acceptedReaction(data, in: chat.id, target: message.id, emoji: emoji) else {
                throw WhatsAppInbox.Failure.invalidResponse
            }
            reactions[message.id, default: [:]]["me"] = emoji
            reactionNotice = nil
        } catch {
            reactionNotice = "Reaction unconfirmed. Check the message before trying again."
        }
    }

    private func save(_ text: String) {
        draft = text
        account.recordDraft(chat, account: accountID, hasText: !text.isEmpty)
    }

    private func suggest() async {
        defer { drafting = false }
        do {
            let data = try await account.read(.history(chat.id), account: accountID)
            let records = try WhatsAppInbox.records(data)
            await account.resolveNames(WhatsAppInbox.identities(records), account: accountID)
            guard account.accountID == accountID else { return }
            let suggestion = try await DraftContext(source: .whatsApp, thread: chat.id, data: data, names: account.names).draft()
            if draft.isEmpty { save(suggestion) }
        } catch { notice = "The on-device model couldn’t prepare a reply." }
    }

}
#endif

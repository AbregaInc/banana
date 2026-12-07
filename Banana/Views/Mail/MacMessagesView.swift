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
                HSplitView {
                    VStack(spacing: 0) {
                        List(entries, selection: Binding(get: {
                            account.selected.map { "wa:" + $0.id } ?? selectedEmail.map { "mail:" + $0.text }
                        }, set: { id in
                            guard let entry = entries.first(where: { $0.id == id }) else { return }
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
                        })) { entry in
                            HStack {
                                switch entry {
                                case let .email(row):
                                    Image(systemName: "envelope").accessibilityLabel("Email")
                                    VStack(alignment: .leading) {
                                        Text(row.subject.isEmpty ? "(No subject)" : row.subject).bold(row.isUnread)
                                        Text(row.snippet).font(.caption).foregroundStyle(.secondary)
                                    }
                                case let .chat(chat):
                                    Image(systemName: "message").accessibilityLabel("WhatsApp")
                                    VStack(alignment: .leading) {
                                        Text(chat.title).bold(chat.unread)
                                        if let preview = account.previews[chat.id] {
                                            Text(preview).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                Spacer()
                                Text(entry.date, style: .date).font(.caption).foregroundStyle(.secondary)
                            }.lineLimit(1).tag(entry.id)
                        }
                        .overlay {
                            if entries.isEmpty && !account.readFailed {
                                if account.refreshID == 0 && !account.draftsOnly { ProgressView("Loading conversations…") }
                                else { Text(account.draftsOnly ? "No drafts" : "No conversations").foregroundStyle(.secondary) }
                            }
                        }
                        if (!account.draftsOnly && account.moreChats) || (mail != nil && moreMail) {
                            Button("Show more conversations") { account.listLimit += 50 }.padding(6)
                        }
                    }
                    .frame(minWidth: 190, idealWidth: 300)
                    if let chat = account.selected, let id = account.accountID {
                        WhatsAppConversationView(account: account, accountID: id, chat: chat)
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
            account.selected = nil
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
        .onChange(of: navigation.open) { _, open in selection = open }
    }
}

private struct WhatsAppConversationView: View {
    @ObservedObject var account: MacWhatsAppAccount
    let accountID: String
    let chat: WhatsAppChat
    @State private var messages: [WhatsAppText] = []
    @State private var cursor: String?
    @State private var earlierPage: String?
    @State private var loadingOlder = false
    @State private var notice: String?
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
            Text(chat.title).font(.headline)
            Divider()
            if earlierPage != nil {
                Button("Back to latest") { earlierPage = nil; Task { await load() } }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let cursor {
                        Button("Earlier messages") {
                            loadingOlder = true
                            Task { await load(page: cursor); loadingOlder = false }
                        }.disabled(loadingOlder)
                    }
                    ForEach(messages) { message in
                        VStack(alignment: .leading) {
                            Text(message.FromMe ? "You" : (message.SenderName.isEmpty ? message.SenderJID : message.SenderName))
                                .font(.caption).foregroundStyle(.secondary)
                            Text(message.body).textSelection(.enabled)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.defaultScrollAnchor(.bottom)
            Divider()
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
        .task(id: account.refreshID) { if earlierPage == nil { await load() } }
    }

    private func load(page: String? = nil) async {
        do {
            let data = try await account.read(page.map { .earlier(chat.id, $0) } ?? .history(chat.id), account: accountID)
            let history = try WhatsAppInbox.messages(data, in: chat.id)
            guard !Task.isCancelled else { return }
            cursor = try WhatsAppInbox.cursor(data)
            earlierPage = page
            notice = nil
            if messages != history { messages = history }
        } catch { if !Task.isCancelled { notice = page == nil ? "Couldn’t load this conversation." : "History changed. Reopen the latest messages to continue." } }
    }

    private func save(_ text: String) {
        draft = text
        account.recordDraft(chat, account: accountID, hasText: !text.isEmpty)
    }

    private func suggest() async {
        defer { drafting = false }
        do {
            let data = try await account.read(.history(chat.id), account: accountID)
            let suggestion = try await DraftContext(source: .whatsApp, thread: chat.id, data: data).draft()
            if draft.isEmpty { save(suggestion) }
        } catch { notice = "The on-device model couldn’t prepare a reply." }
    }

}
#endif

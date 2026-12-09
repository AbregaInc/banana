#if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers
import QuickLook
import Contacts
import ContactsUI

struct MacMessagesView: View {
    @ObservedObject private var account = MacWhatsAppAccount.shared
    @ObservedObject private var mail = MailApplication.shared

    private static let previousUnreadOnly = UserDefaults.standard.bool(forKey: "messagesInboxUnreadOnly")
    @AppStorage("messagesInboxUnreadMail") private var unreadMail = previousUnreadOnly
    @AppStorage("messagesInboxUnreadWhatsApp") private var unreadWhatsApp = previousUnreadOnly
    private struct RefreshKey: Equatable { let account: String?; let limit: Int; let unread: Bool; let readRevision: Int }
    private var needsUnreadChats: Bool { unreadWhatsApp && !account.draftsOnly && account.scope != .email }

    var body: some View {
        Group {
            if account.scope.showsMailList(whatsAppLinked: account.accountID != nil) {
                MailSection()
            } else if account.scope == .whatsApp && account.accountID == nil {
                WhatsAppLinkView(account: account, retry: account.connect, cancel: { account.cancelPairing() })
                    .macToolbarLeading { PageTitleText(title: "WhatsApp") }
            } else {
                MacMessagesInbox(account: account, mail: account.scope == .all ? mail.session : nil, unreadMail: $unreadMail, unreadWhatsApp: $unreadWhatsApp)
                    .macToolbarLeading { PageTitleText(title: account.draftsOnly ? "Drafts" : (account.scope == .all ? "Inbox" : "WhatsApp")) }
            }
        }
        .environment(\.whatsAppDirectory, account)
        .environment(\.whatsAppPhotoSession, account.portraitSessionID)
        .task { mail.start(); account.resume() }
        .task(id: RefreshKey(account: account.accountID, limit: account.listLimit, unread: needsUnreadChats, readRevision: account.readRevision)) {
            guard let id = account.accountID else { return }
            var first = true
            while !Task.isCancelled {
                await account.refresh(account: id, force: first, unreadOnly: needsUnreadChats)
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
                if account.desktopAccessNeeded {
                    Button("Allow Desktop history import…") { account.chooseDesktopHistoryFolder() }
                }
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
    @Binding var unreadMail: Bool
    @Binding var unreadWhatsApp: Bool
    @AppStorage("messagesInboxLane") private var lane = MessagesInboxLane.main
    @State private var rows: [MailRow] = []
    @State private var moreMail = false
    @State private var rowError: String?
    @State private var selectedEmail: MailConversationID?
    @State private var selectedMailRow: MailRow?
    private struct MailSubscription: Equatable { let session: ObjectIdentifier?; let drafts: Bool; let limit: Int; let unread: Bool }

    private enum Entry: Identifiable {
        case email(MailRow), chat(WhatsAppChat)
        var id: String {
            switch self { case let .email(row): "mail:" + row.id.text; case let .chat(chat): "wa:" + chat.id }
        }
        func key(account: String?) -> MessagesConversationKey? {
            switch self {
            case let .email(row): return .mail(account: row.id.account, thread: row.id.thread)
            case let .chat(chat): return account.map { .whatsApp(account: $0, chat: chat.id) }
            }
        }
        var unread: Bool {
            switch self { case let .email(row): row.isUnread; case let .chat(chat): chat.unread }
        }
        var date: Date {
            switch self { case let .email(row): row.date; case let .chat(chat): chat.last_message_ts }
        }
    }

    private var entries: [Entry] {
        let chats = account.draftsOnly ? Array(account.draftChats.values) : (unreadWhatsApp ? account.unreadChats : account.chats)
        var visible = ((mail == nil ? [] : rows.map(Entry.email)) + chats.map(Entry.chat)).filter { entry in
            if account.draftsOnly { return true }
            guard let key = entry.key(account: account.accountID) else { return false }
            return (!key.requiresUnread(mail: unreadMail, whatsApp: unreadWhatsApp) || entry.unread) && account.inboxRouting.includes(key, in: lane)
        }
        if !account.draftsOnly {
            var kept: Entry?
            if unreadWhatsApp, var chat = account.selected, !chats.contains(where: { $0.id == chat.id && $0.unread }) {
                chat = account.chats.first(where: { $0.id == chat.id }) ?? chat
                chat.unread = false
                kept = .chat(chat)
            } else if unreadMail, mail != nil, var row = selectedMailRow, row.id == selectedEmail,
                      !rows.contains(where: { $0.id == row.id && $0.isUnread }) {
                row.isUnread = false
                kept = .email(row)
            }
            if let kept, let key = kept.key(account: account.accountID), account.inboxRouting.includes(key, in: lane) {
                visible.append(kept)
            }
        }
        return visible.sorted {
            $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date
        }
    }

    private var hasMore: Bool {
        let moreWhatsApp = !account.draftsOnly && (unreadWhatsApp ? account.moreUnreadChats : account.moreChats)
        if account.draftsOnly || lane == .main { return (mail != nil && moreMail) || moreWhatsApp }
        let chats = unreadWhatsApp ? account.unreadChats : account.chats
        guard !account.inboxRouting.secondary.isEmpty && (moreMail || moreWhatsApp) else { return false }
        let loadedMail = Set(rows.map(\.id))
        let loadedChats = Set(chats.map(\.id))
        return account.inboxRouting.secondary.contains { key in
            switch key {
            case let .mail(owner, thread):
                return mail != nil && moreMail && !loadedMail.contains(MailConversationID(account: owner, thread: thread))
            case let .whatsApp(owner, chat):
                return owner == account.accountID && moreWhatsApp && !loadedChats.contains(chat)
            }
        }
    }

    private func clearSelection() {
        if selectedEmail != nil { mail?.close(); selectedEmail = nil }
        account.selected = nil
    }

    private func closeIfSelected(_ entry: Entry) {
        switch entry {
        case let .email(row) where row.id == selectedEmail: clearSelection()
        case let .chat(chat) where chat.id == account.selected?.id: clearSelection()
        default: break
        }
    }

    private func change(_ entry: Entry, archive: Bool) {
        if archive || !entry.unread { closeIfSelected(entry) }
        switch entry {
        case let .email(row): mail?.send(.actOnRow(archive ? .done : .toggleRead, row))
        case let .chat(chat):
            guard let id = account.accountID else { return }
            Task {
                do {
                    try await account.changeChat(chat.id, action: archive ? .archive : (chat.unread ? .read : .unread), account: id)
                    rowError = nil
                } catch { rowError = "WhatsApp could not update this conversation. Try again." }
            }
        }
    }

    private func move(_ entry: Entry) {
        guard let key = entry.key(account: account.accountID) else { return }
        account.moveConversation(key, to: lane.other)
        switch entry {
        case let .email(row) where row.id == selectedEmail: clearSelection()
        case let .chat(chat) where chat.id == account.selected?.id: clearSelection()
        default: break
        }
    }

    @ViewBuilder private func emailPortrait(_ people: [MailPerson]) -> some View {
        if let person = MailFace.participant(in: people) {
            let face = MailFace(person)
            let portrait = MailFaceView(face: face, size: 20)
            if face.address.isEmpty {
                portrait.accessibilityLabel("Email")
            } else {
                let reference = EntityReference(endpoint: .email(face.address), name: person.name ?? face.address, context: "Email")
                EntityNameButton(reference: reference) { portrait }
                    .accessibilityLabel("Email contact, " + reference.name)
            }
        } else {
            Image(systemName: "envelope").foregroundStyle(.secondary).accessibilityLabel("Email")
        }
    }

    var body: some View {
        let displayedEntries = entries
        VStack(spacing: 0) {
            if let rowError { Text(rowError).font(.caption) }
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
                        if !account.draftsOnly {
                            MessagesInboxControls(lane: $lane, showsMail: account.scope == .all, unreadMail: $unreadMail, unreadWhatsApp: $unreadWhatsApp)
                            Divider()
                        }
                        List(selection: Binding(get: {
                            account.selected.map { "wa:" + $0.id } ?? selectedEmail.map { "mail:" + $0.text }
                        }, set: { id in
                            guard let id else { clearSelection(); return }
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
                                    selectedMailRow = row
                                    selectedEmail = row.id
                                    mail.openFromPush(row.id)
                                }
                            }
                        })) {
                            ForEach(displayedEntries) { entry in
                                Group {
                                    switch entry {
                                    case let .email(row):
                                        MacConversationRow(title: MailRowDisplay.who(for: row), subject: row.subject.isEmpty ? "(No subject)" : row.subject,
                                                           preview: row.snippet, date: row.date, unread: row.isUnread) {
                                            emailPortrait(row.people)
                                        }
                                    case let .chat(chat):
                                        MacConversationRow(title: account.names.title(chat), subject: nil, preview: account.previews[chat.id] ?? "",
                                                           date: chat.last_message_ts, unread: chat.unread) {
                                            let jid = account.names.key(chat.jid)
                                            WhatsAppProfilePhoto(jid: jid) {
                                                Image(systemName: jid.hasSuffix("@g.us") ? "person.2.circle.fill" : "person.crop.circle.fill")
                                                    .resizable().foregroundStyle(.secondary)
                                            }.clipShape(Circle()).accessibilityLabel("WhatsApp")
                                        }
                                    }
                                }
                                .tag(entry.id)
                                .modifier(MessagesRowActions(unread: entry.unread, lane: lane, enabled: !account.draftsOnly,
                                                            mark: { change(entry, archive: false) }, done: { change(entry, archive: true) },
                                                            snooze: { date in
                                    switch entry {
                                    case let .email(row): mail?.send(.actOnRow(.snooze(until: date, ifNoReply: false), row))
                                    case .chat: if let key = entry.key(account: account.accountID) { account.snooze(key, until: date) }
                                    }
                                    closeIfSelected(entry)
                                }, move: { move(entry) }))
                            }
                            if hasMore {
                                Button("Show more conversations") { account.listLimit += 50 }
                                    .selectionDisabled()
                            }
                        }
                        .overlay {
                            if displayedEntries.isEmpty && !hasMore && !account.readFailed {
                                if account.refreshID == 0 && !account.draftsOnly { ProgressView("Loading conversations…") }
                                else { Text(account.draftsOnly ? "No drafts" : unreadWhatsApp && (account.scope == .whatsApp || unreadMail) ? "No unread conversations" : lane == .secondary ? "No secondary conversations" : "No conversations").foregroundStyle(.secondary) }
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
        .task(id: account.inboxRouting.nextWake) {
            guard let wake = account.inboxRouting.nextWake else { return }
            do { try await Task.sleep(for: .seconds(max(0, wake.timeIntervalSinceNow))) } catch { return }
            account.wakeSnoozed()
        }
        .onChange(of: lane) { clearSelection() }
        .onChange(of: account.draftsOnly) {
            selectedEmail = nil
        }
        .task(id: MailSubscription(session: mail.map(ObjectIdentifier.init), drafts: account.draftsOnly, limit: account.listLimit, unread: !account.draftsOnly && unreadMail)) {
            guard let mail else { rows = []; moreMail = false; return }
            let screen = UUID()
            mail.enter(screen: screen)
            let subscription = mail.source.observeList(MailScope(place: .mailbox(account.draftsOnly ? .drafts : .inbox),
                                                                      filters: !account.draftsOnly && unreadMail ? [.unread] : []),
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

private struct WhatsAppNewPoll: View {
    let submit: (String, [String], Bool) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var options = ["",""]
    @State private var multiple = false
    @State private var sending = false
    @State private var failed = false
    private var choices: [String] { options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }

    var body: some View {
        VStack(alignment: .leading,spacing: 12) {
            Text("Create poll").font(.headline)
            TextField("Question",text: $question,axis: .vertical)
            ScrollView {
                VStack {
                    ForEach(options.indices,id: \.self) { i in TextField("Option " + String(i+1),text: $options[i]) }
                }
            }.frame(maxHeight: min(300,CGFloat(options.count) * 34))
            if options.count < 12 { Button("Add option") { options.append("") } }
            Toggle("Allow multiple answers",isOn: $multiple)
            if failed { Text("Poll unconfirmed. Check the conversation before retrying.").font(.caption) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Send poll") {
                    sending = true
                    Task {
                        failed = !(await submit(question.trimmingCharacters(in: .whitespacesAndNewlines),choices,multiple))
                        sending = false
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || choices.count < 2 || Set(choices).count != choices.count || failed)
            }
        }.disabled(sending).padding().frame(width: 350)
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
    @State private var newerRecords: [WhatsAppText] = []
    @State private var pageRecords: [WhatsAppText] = []
    @State private var visibleMessage: String?
    @State private var userScrolling = false
    @Environment(\.controlActiveState) private var windowActivity
    @State private var atLatest = false
    private var readBoundary: String? {
        guard windowActivity == .key, atLatest, earlierPage == nil, !account.draftsOnly, sheet == nil,
              account.connection == .online, account.selected?.id == chat.id,
              account.chats.contains(where: { $0.id == chat.id && $0.unread }) ||
                account.unreadChats.contains(where: { $0.id == chat.id && $0.unread }) else { return nil }
        return messages.last(where: \.isInboundReadBoundary)?.id
    }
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

    private enum ComposeSheet: String, Identifiable { case poll, edit, voice, voters, reactions, original, forward, contact, mention, addOption, timer; var id: Self { self } }
    @State private var sheet: ComposeSheet?
    @AppStorage private var mentionData: Data
    @State private var memberIDs: [String] = []
    @State private var rosterLoaded = false
    @State private var memberSearch = ""
    private var draftMentions: [WhatsAppMention] { (try? JSONDecoder().decode([WhatsAppMention].self, from: mentionData)) ?? [] }

    @State private var sharedContact: CNContact?
    @State private var importError: String?
    @State private var destination: String?
    @State private var forwardSearch = ""
    @State private var timerSeconds: Int?
    @State private var newOption = ""
    @State private var confirmJoin = false
    @State private var confirmDelete = false
    @State private var originalID = ""
    @State private var originalError = false
    @State private var target: WhatsAppText?
    @State private var editText = ""
    @State private var choosingFile = false
    @State private var attachment: URL?
    @State private var albumURLs: [URL] = []
    @State private var albumSelection: URL?
    @State private var albumLoad: Task<Void,Never>?
    @AppStorage private var quoteID: String
    @AppStorage private var quoteName: String
    @AppStorage private var quoteSender: String
    @AppStorage private var quotePreview: String
    private var canSend: Bool {
        account.connection == .online && !sending && !unconfirmed &&
            (attachment != nil || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
        _mentionData = AppStorage(wrappedValue: Data(), reply.draftKey + ".mentions")
        _quoteID = AppStorage(wrappedValue: "", reply.draftKey + ".quote")
        _quoteName = AppStorage(wrappedValue: "", reply.draftKey + ".quoteName")
        _quoteSender = AppStorage(wrappedValue: "", reply.draftKey + ".quoteSender")
        _quotePreview = AppStorage(wrappedValue: "", reply.draftKey + ".quotePreview")
        _draft = AppStorage(wrappedValue: "", reply.draftKey)
        _unconfirmed = AppStorage(wrappedValue: false, reply.pendingKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                let title = account.names.title(chat)
                let jid = account.names.key(chat.jid)
                let header = HStack(spacing: 7) {
                    WhatsAppProfilePhoto(jid: jid) {
                        Image(systemName: chat.kind == "group" ? "person.2.circle.fill" : "person.crop.circle.fill")
                            .resizable().foregroundStyle(.secondary)
                    }.frame(width: 24, height: 24).clipShape(Circle()).accessibilityHidden(true)
                    Text(verbatim: title).font(.headline).lineLimit(1)
                }
                if let reference = EntityReference.whatsAppChat(jid, name: title) {
                    EntityNameButton(reference: reference) { header }
                } else { header }
                Spacer()
                WhatsAppActivityLabel(activity: account.activity)
                Menu {
                    Button("Open WhatsApp for calls…") { openNativeChat() }
                    Button("Disappearing messages…") { timerSeconds = nil; sheet = .timer }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Conversation actions")
            }
            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let cursor {
                        Button("Earlier messages") { loadEarlier(cursor) }
                            .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(chatRows) { row in
                        switch row {
                        case let .waiting(notice):
                            WhatsAppRecoveryLabel(notice: notice, online: account.connection == .online)
                        case let .message(item):
                            if item.startsDay, let date = item.message.Timestamp {
                                Text(date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
                                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                            }
                            if let notice = item.message.BananaNotice {
                                if let id = item.message.BananaPollTarget {
                                    MacPollUpdateNotice(description: notice) {
                                        originalID = id; target = nil; originalError = false; sheet = .original
                                    }
                                } else if item.message.PayloadKind == "desktopUnavailable" {
                                    Button(notice) { openNativeChat() }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text(notice).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                                }
                            } else if item.photos.isEmpty {
                                bubble(item.message, showsSender: item.startsSenderRun, showsTime: item.endsSenderRun)
                            } else {
                                bubble(item.message, showsSender: item.startsSenderRun, showsTime: item.endsSenderRun, album: AnyView(
                                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3, alignment: .topLeading), count: 2), alignment: .leading, spacing: 3) {
                                        ForEach(item.photos) { photo in bubble(photo, tile: true) }
                                    }
                                    .environment(\.openWhatsAppAlbum) { file in
                                        albumLoad?.cancel()
                                        albumURLs = [file]
                                        albumSelection = file
                                        albumLoad = Task {
                                            var urls = [URL]()
                                            for photo in item.photos {
                                                guard !Task.isCancelled else { return }
                                                if let url = try? await account.inlineMedia(photo,account: accountID,recover: false) { urls.append(url) }
                                            }
                                            if !Task.isCancelled, albumSelection != nil, urls.contains(file) { albumURLs = urls }
                                        }
                                    }.frame(maxWidth: 320)
                                ))
                            }
                        }
                    }
                }.scrollTargetLayout().frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollPosition(id: $visibleMessage, anchor: .top)
            .onScrollGeometryChange(for: Bool.self) {
                $0.visibleRect.maxY >= $0.contentSize.height - 1
            } action: { _, bottom in atLatest = bottom }
            .onScrollPhaseChange { _, phase in userScrolling = phase == .interacting || phase == .decelerating }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top <= 24 } action: { _, nearTop in
                if nearTop && userScrolling, let cursor { loadEarlier(cursor) }
            }
            .overlay(alignment: .bottomTrailing) {
                if earlierPage != nil {
                    Button {
                        visibleMessage = messages.last?.id
                        newerRecords = []
                        cursor = nil
                        earlierPage = nil
                    } label: { Image(systemName: "arrow.down.circle.fill").font(.title2) }
                    .buttonStyle(.plain).help("Back to latest").accessibilityLabel("Back to latest")
                }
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
            if !quoteID.isEmpty {
                HStack {
                    VStack(alignment: .leading) { Text(quoteName).bold(); Text(quotePreview).lineLimit(1) }.font(.caption)
                    Spacer()
                    Button { quoteID = "" } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("Cancel reply")
                }.padding(.leading,8).overlay(alignment: .leading) { Capsule().fill(Color.accentColor).frame(width: 3) }
            }
            if let attachment {
                HStack {
                    Label(attachment.lastPathComponent,systemImage: "paperclip")
                    Spacer()
                    Button { self.attachment = nil } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("Remove attachment")
                }
            }
            HStack {
                Menu {
                    Button("Draft reply") { drafting = true; Task { await suggest() } }
                        .disabled(drafting || !draft.isEmpty || messages.isEmpty)
                    Divider()
                    Button("Attach file…") { choosingFile = true }.disabled(!draftMentions.isEmpty)
                    if chat.kind == "group", attachment == nil {
                        Button("Mention participant…") { memberSearch = ""; rosterLoaded = false; sheet = .mention }
                    }
                    Button("Record voice message…") { sheet = .voice }
                    Button("Create poll…") { sheet = .poll }
                } label: { Image(systemName: "plus.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Add to message").disabled(sending)
                TextField("Message via WhatsApp", text: Binding(get: { draft }, set: { value in
                    let beginsMention = chat.kind == "group" && attachment == nil && value == draft + "@" && (draft.isEmpty || draft.last?.isWhitespace == true)
                    save(value)
                    if beginsMention { memberSearch = ""; rosterLoaded = false; sheet = .mention }
                }), axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...8).disabled(sending)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator) }
                if drafting { ProgressView("Drafting reply").labelsHidden().controlSize(.small) }
                Button {
                    let text = draft
                    Task { await sendDraft(text) }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .buttonStyle(.plain).foregroundStyle(canSend ? Color.accentColor : Color.secondary)
                .accessibilityLabel(sending ? "Sending" : "Send").help("Send (⌘Return)")
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSend)
            }
        }
        .padding().frame(minWidth: 260)
        .quickLookPreview($albumSelection, in: albumURLs)
        .onDisappear { albumLoad?.cancel() }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.item]) { result in
            if case let .success(url) = result { attachment = url }
        }
        .sheet(item: $sheet) { selection in
            VStack(alignment: .leading, spacing: 0) {
                if unconfirmed && !sending && selection != .poll && selection != .voice {
                    Text("Action unconfirmed. Check the conversation before retrying.")
                        .font(.caption).foregroundStyle(.secondary).padding([.top,.horizontal])
                }
                sheetContent(selection)
            }
        }
        .confirmationDialog("Join this WhatsApp group?",isPresented: $confirmJoin) {
            Button("Join group") {
                guard let target else { return }
                Task { if await perform(.respond(chat: chat.id,message: target.id,action: .joinInvite,value: "")) { notice = "Joined group." } }
            }
            Button("Cancel",role: .cancel) {}
        }
        .confirmationDialog("Delete this message for everyone?",isPresented: $confirmDelete) {
            Button("Delete for everyone",role: .destructive) {
                guard let target else { return }
                Task { _ = await perform(.revoke(chat: target.ChatJID,message: target.id)) }
            }
            Button("Cancel",role: .cancel) {}
        }
        .onChange(of: account.searchDestination, initial: true) { _, destination in
            guard let destination, destination.account == accountID, destination.chat == chat.id else { return }
            originalID = destination.message
            target = nil
            originalError = false
            sheet = .original
            account.searchDestination = nil
        }
        .task(id: readBoundary) {
            guard let boundary = readBoundary else { return }
            while !Task.isCancelled {
                if await account.markRead(chat: chat.id, through: boundary, account: accountID) { return }
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            }
        }
        .task(id: PageRequest(refresh: account.refreshID, cursor: earlierPage)) { await load(page: earlierPage) }
    }

    @ViewBuilder private func sheetContent(_ selection: ComposeSheet) -> some View {
        switch selection {
        case .poll:
            WhatsAppNewPoll { question, options, multiple in
                let ok = await perform(.createPoll(chat: chat.id,question: question,options: options,multiple: multiple))
                if ok { sheet = nil }
                return ok
            }
        case .timer:
            VStack(alignment: .leading,spacing: 12) {
                Text("Disappearing messages").font(.headline)
                Picker("WhatsApp timer",selection: $timerSeconds) {
                    Text("Choose a duration").tag(nil as Int?)
                    Text("Off").tag(0 as Int?)
                    Text("24 hours").tag(86400 as Int?)
                    Text("7 days").tag(604800 as Int?)
                    Text("90 days").tag(7776000 as Int?)
                }
                Text("Applies to new messages in WhatsApp. Banana keeps its local archive.").font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Cancel") { sheet = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Apply") {
                        guard let timerSeconds else { return }
                        Task { if await perform(.timer(chat: chat.id,seconds: timerSeconds)) { sheet = nil; notice = "WhatsApp timer updated." } }
                    }.disabled(timerSeconds == nil || sending || unconfirmed || account.connection != .online)
                }
            }.padding().frame(width: 320)
        case .addOption:
            VStack(alignment: .leading,spacing: 12) {
                Text(target?.BananaPoll?.question ?? "Poll").font(.headline)
                TextField("New option",text: $newOption)
                HStack {
                    Button("Cancel") { sheet = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    let option = newOption.trimmingCharacters(in: .whitespacesAndNewlines)
                    Button("Add option") {
                        guard let target else { return }
                        Task {
                            if await perform(.respond(chat: chat.id,message: target.id,action: .addOption,value: option)) { sheet = nil }
                        }
                    }.disabled(option.isEmpty || option.count > 100 || target?.BananaPoll?.options.contains(option) == true || sending || unconfirmed)
                }
            }.padding().frame(width: 320)
        case .voice:
            WhatsAppVoiceNote { file in await perform(.voice(chat: chat.id,file: file)) }
        case .edit:
            VStack(alignment: .leading,spacing: 12) {
                Text("Edit message").font(.headline)
                TextField("Message",text: $editText,axis: .vertical)
                HStack { Button("Cancel") { sheet = nil }; Spacer()
                    Button("Save") {
                        guard let target else { return }
                        Task { if await perform(.edit(chat: target.ChatJID,message: target.id,text: editText)) { sheet = nil } }
                    }.disabled(sending || unconfirmed || editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding().frame(width: 360)
        case .forward:
            VStack(alignment: .leading, spacing: 10) {
                Text("Forward message").font(.headline)
                TextField("Search conversations", text: $forwardSearch)
                List(selection: $destination) {
                    ForEach(account.chats.filter { forwardSearch.isEmpty || account.names.title($0).localizedCaseInsensitiveContains(forwardSearch) }) { candidate in
                        Text(account.names.title(candidate)).tag(candidate.id)
                    }
                }
                HStack {
                    Button("Cancel") { sheet = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Forward") {
                        guard let target, let destination else { return }
                        Task {
                            if await perform(.forward(chat: target.ChatJID,message: target.id,to: destination)) { sheet = nil }
                        }
                    }.disabled(destination == nil || sending || unconfirmed || account.connection != .online)
                }
            }.padding().frame(width: 320,height: 360)
        case .mention:
            VStack(alignment: .leading, spacing: 8) {
                Text("Mention participant").font(.headline)
                TextField("Search participants",text: $memberSearch)
                if !rosterLoaded { ProgressView() }
                else {
                    let matches = memberIDs.filter { memberSearch.isEmpty || displayName($0).localizedCaseInsensitiveContains(memberSearch) }
                    if matches.isEmpty { Text("No matching participants").foregroundStyle(.secondary) }
                    List(matches,id: \.self) { jid in
                        Button {
                            let name = displayName(jid)
                            let prefix = draft.hasSuffix("@") ? String(draft.dropLast()) : draft + (draft.isEmpty || draft.last?.isWhitespace == true ? "" : " ")
                            let token = "@" + name
                            save(prefix + token + " ")
                            let item = WhatsAppMention(range: NSRange(location: prefix.utf16.count,length: token.utf16.count),jid: jid,name: name)
                            mentionData = (try? JSONEncoder().encode(draftMentions + [item])) ?? Data()
                            sheet = nil
                        } label: { Text(displayName(jid)).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                    }
                }
                Button("Cancel") { sheet = nil }.keyboardShortcut(.cancelAction)
            }.padding().frame(width: 300,height: 320)
            .task {
                let roster = await account.roster(in: chat.id,account: accountID)
                let candidates = roster.isEmpty ? messages.map(\.SenderJID) : roster
                let canonical = Set(candidates.map { account.names.key($0) }.filter { $0.hasSuffix("@lid") || $0.hasSuffix("@s.whatsapp.net") })
                guard !Task.isCancelled else { return }
                memberIDs = canonical.sorted { displayName($0).localizedStandardCompare(displayName($1)) == .orderedAscending }
                rosterLoaded = true
            }
        case .contact:
            VStack(alignment: .leading) {
                if let sharedContact {
                    WhatsAppContactPreview(contact: sharedContact)
                        .frame(maxHeight: 320).fixedSize(horizontal: false, vertical: true)
                    if let importError { Text(importError).font(.caption) }
                    HStack {
                        Button("Done") { sheet = nil }.keyboardShortcut(.cancelAction)
                        Spacer()
                        Button("Add to Contacts…") {
                            do {
                                let data = try CNContactVCardSerialization.data(with: [sharedContact])
                                let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                                let url = directory.appending(path: "Contact.vcf")
                                try data.write(to: url, options: .atomic)
                                guard let contacts = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.AddressBook") else {
                                    try? FileManager.default.removeItem(at: directory)
                                    throw CocoaError(.fileNoSuchFile)
                                }
                                NSWorkspace.shared.open([url], withApplicationAt: contacts, configuration: .init()) { _, error in
                                    Task { @MainActor in
                                        if error != nil { importError = "Couldn’t open Contacts." }
                                        try? await Task.sleep(for: .seconds(60))
                                        try? FileManager.default.removeItem(at: directory)
                                    }
                                }
                            } catch { importError = "Couldn’t open Contacts." }
                        }
                    }
                } else { Text("Contact card unavailable"); Button("Done") { sheet = nil } }
            }.padding().frame(width: 340)
        case .original:
            VStack(alignment: .leading, spacing: 12) {
                if let target { ScrollView { bubble(target) }.frame(maxHeight: 420) }
                else if originalError { Text("Original message unavailable") }
                else { ProgressView() }
                Button("Done") { sheet = nil }.keyboardShortcut(.cancelAction)
            }.padding().frame(width: 360)
            .task(id: PageRequest(refresh: account.refreshID, cursor: originalID)) {
                do {
                    let data = try await account.read(.context(chat: chat.id, message: originalID), account: accountID)
                    let records = try WhatsAppInbox.messages(data, in: chat.id)
                    guard let poll = records.first(where: { $0.id == originalID && !$0.DeletedForMe }) else {
                        throw WhatsAppInbox.Failure.invalidResponse
                    }
                    if !Task.isCancelled { originalError = false; target = poll }
                } catch { if !Task.isCancelled { target = nil; originalError = true } }
            }
        case .voters, .reactions:
            VStack(alignment: .leading) {
                Text(selection == .voters ? "Poll results" : "Reactions").font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if let target, selection == .voters, let poll = target.BananaPoll {
                            ForEach(poll.options,id: \.self) { option in
                                Text(option).bold()
                                let voters = poll.ballots.keys.filter { poll.ballots[$0]?.contains(option) == true }.sorted { displayName($0).localizedStandardCompare(displayName($1)) == .orderedAscending }
                                if voters.isEmpty { Text("No votes").font(.caption).foregroundStyle(.secondary) }
                                ForEach(voters,id: \.self) { Text(displayName($0)) }
                            }
                        } else if let target {
                            ForEach((reactions[target.id] ?? [:]).filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }, id: \.key) { row in
                                Text(row.value + "  " + displayName(row.key))
                            }
                        }
                    }.frame(maxWidth: .infinity,alignment: .leading)
                }.frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button("Done") { sheet = nil }.keyboardShortcut(.cancelAction) }
            }.padding().frame(width: 300)
        }
    }

    private func loadEarlier(_ next: String) {
        guard next == cursor, next != earlierPage else { return }
        newerRecords.append(contentsOf: pageRecords)
        cursor = nil
        earlierPage = next
    }

    private func load(page: String? = nil) async {
        do {
            let data = try await account.read(page.map { .earlier(chat.id, $0) } ?? .history(chat.id), account: accountID)
            let records = try WhatsAppInbox.records(data)
            await account.resolveNames(WhatsAppInbox.identities(records), account: accountID)
            guard account.accountID == accountID, !Task.isCancelled else { return }
            account.rememberHistory(records)
            guard page == earlierPage else { return }
            let next = try WhatsAppInbox.cursor(data)
            let history = WhatsAppInbox.timeline(records: newerRecords + records, cursor: next, in: chat.id, names: account.names)
            pageRecords = records
            guard !Task.isCancelled else { return }
            cursor = history.cursor
            if quotes != history.quotes { quotes = history.quotes }
            if reactions != history.reactions { reactions = history.reactions }
            notice = nil
            if messages != history.messages { messages = history.messages }
            let grouped = WhatsAppInbox.chatItems(history.messages, names: account.names)
            if items != grouped { items = grouped }
        } catch { if !Task.isCancelled && page == earlierPage { notice = page == nil ? "Couldn’t load this conversation." : "History changed. Reopen the latest messages to continue." } }
    }

    private func bubble(_ message: WhatsAppText, tile: Bool = false, showsSender: Bool = true, showsTime: Bool = true, album: AnyView? = nil) -> MacMessageBubble {
        let sender = message.FromMe ? "You" : (chat.kind == "dm" ? account.names.person(chat.jid, suggested: WhatsAppNames.human(chat.name) ?? message.SenderName) : account.names.person(message.SenderJID, suggested: message.SenderName))
        let participant = message.FromMe ? account.names.linkedJID : (chat.kind == "dm" ? chat.jid : message.SenderJID)
        let reference = participant.flatMap { EntityReference.whatsAppParticipant(account.names.key($0), name: sender) }
        return MacMessageBubble(message: message, sender: sender, senderReference: reference, showsSender: showsSender && !message.FromMe && chat.kind == "group", showsTime: showsTime,
            quote: quotes[message.id], reactions: reactions[message.id] ?? [:],
            canReact: message.canInteract && account.connection == .online && !reacting.contains(message.id) && (reactionSender(message) != nil),
            recoveryLabel: recoveryNotices.first { $0.id == message.id }, online: account.connection == .online,
            actions: AnyView(actions(for: message,sender: sender)), controls: AnyView(controls(for: message)),
            ballot: message.BananaPoll.map { poll in
                AnyView(MacPollView(poll: poll, mine: poll.selection(names: account.names), online: account.connection == .online,
                                    ballotKey: "whatsApp.pendingVote." + accountID + ":" + message.ChatJID + ":" + message.id) { options in
                    let result = try await account.read(.vote(chat: message.ChatJID, poll: message.id, options: options), account: accountID)
                    guard try WhatsAppInbox.acceptedVote(result, in: message.ChatJID, target: message.id, options: options, names: account.names) else {
                        throw WhatsAppInbox.Failure.invalidResponse
                    }
                    if sheet == .original, originalID == message.id {
                        let data = try await account.read(.context(chat: chat.id, message: originalID), account: accountID)
                        target = try WhatsAppInbox.messages(data, in: chat.id).first { $0.id == originalID }
                    }
                    await load(page: earlierPage)
                })
            }, album: album, tile: tile, loadMedia: { try await account.inlineMedia(message, account: accountID, recover: $0) }) { emoji in
                Task { await react(emoji, to: message) }
            }
    }

    private func openNativeChat() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.whatsapp.WhatsApp") else {
            notice = "WhatsApp for Mac is unavailable."
            return
        }
        let jid = account.names.key(chat.jid)
        if let url = WhatsAppChat.nativeChatURL(jid: jid) {
            NSWorkspace.shared.open([url],withApplicationAt: app,configuration: .init()) { _, error in
                if error != nil { Task { @MainActor in notice = "Couldn’t open this conversation in WhatsApp." } }
            }
        } else {
            notice = "Choose this conversation in WhatsApp to call."
            NSWorkspace.shared.openApplication(at: app,configuration: .init()) { _, error in
                if error != nil { Task { @MainActor in notice = "Couldn’t open WhatsApp." } }
            }
        }
    }

    private func displayName(_ jid: String) -> String {
        jid == "me" || account.names.key(jid) == account.names.linkedJID ? "You" : account.names.person(jid,suggested: "")
    }

    private func sendDraft(_ text: String) async {
        let (outgoing, mentions) = WhatsAppMention.outgoing(text, mentions: draftMentions)
        if let attachment {
            let scoped = attachment.startAccessingSecurityScopedResource()
            defer { if scoped { attachment.stopAccessingSecurityScopedResource() } }
            if await perform(.attach(chat: chat.id,file: attachment,caption: text,quote: quoteID,sender: quoteSender)) {
                self.attachment = nil
                quoteID = ""
                if draft == text { save("") }
            }
        } else if !quoteID.isEmpty {
            if await perform(.reply(chat: chat.id,message: quoteID,sender: quoteSender,text: outgoing, mentions: mentions)) {
                quoteID = ""
                if draft == text { save("") }
            }
        } else if !mentions.isEmpty {
            if await perform(.send(chat.id, outgoing, mentions: mentions)), draft == text { save("") }
        } else { await account.send(text, to: chat.id, account: accountID) }
    }

    private func perform(_ action: WhatsAppAction) async -> Bool {
        await account.perform(action, in: chat.id, account: accountID)
    }

    @ViewBuilder private func actions(for message: WhatsAppText, sender: String) -> some View {
        if message.canInteract {
            Button("Reply") {
                quoteID = message.id
                quoteSender = reactionSender(message) ?? ""
                quoteName = sender
                quotePreview = message.body
            }
            if message.BananaPoll == nil, message.albumTitle == nil,
               (!message.Text.isEmpty && message.MediaType.isEmpty || ["image","video","document","audio","sticker"].contains(message.MediaType)) {
                Button("Forward…") { target = message; destination = nil; forwardSearch = ""; sheet = .forward }
            }
            if message.FromMe {
                Button("Delete for everyone…",role: .destructive) { target = message; confirmDelete = true }
                    .disabled(sending || unconfirmed || account.connection != .online)
            }
            if message.FromMe, let timestamp = message.Timestamp, (0...1200).contains(Date.now.timeIntervalSince(timestamp)), !message.Text.isEmpty, message.MediaType.isEmpty, message.BananaPoll == nil {
                Button("Edit…") { target = message; editText = message.Text; sheet = .edit }
            }
            if reactions[message.id]?.values.contains(where: { !$0.isEmpty }) == true {
                Button("View reactions") { target = message; sheet = .reactions }
            }
            if message.BananaPoll != nil { Button("View votes") { target = message; sheet = .voters } }
        }
    }

    @ViewBuilder private func controls(for message: WhatsAppText) -> some View {
        if message.BananaPoll != nil {
            Button("View votes") { target = message; sheet = .voters }.buttonStyle(.link)
        }
        if message.canInteract {
            ForEach(Array((message.Buttons ?? []).enumerated()),id: \.offset) { _, choice in
                if choice.type == "add_option", let poll = message.BananaPoll, poll.options.count < 12 {
                    Button("Add option…") { target = message; newOption = ""; sheet = .addOption }
                        .disabled(sending || unconfirmed || account.connection != .online)
                } else if choice.type == "event_response" {
                    Menu("Respond") {
                        ForEach(["GOING","MAYBE","NOT_GOING"],id: \.self) { value in
                            let label = value == "GOING" ? "Going" : value == "MAYBE" ? "Maybe" : "Not going"
                            Button(label) {
                                Task {
                                    if await perform(.respond(chat: chat.id,message: message.id,action: .eventResponse,value: value)) {
                                        notice = "Response sent · " + label
                                    }
                                }
                            }
                        }
                    }.fixedSize().disabled(sending || unconfirmed || account.connection != .online)
                } else if choice.type == "join_invite", let expiry = choice.id?.split(separator: " ").last.flatMap({ Double($0) }),
                          expiry > Date.now.timeIntervalSince1970 {
                    Button("Join group…") { target = message; confirmJoin = true }
                        .disabled(sending || unconfirmed || account.connection != .online)
                } else if choice.type == "contact_card", let raw = choice.id {
                    Button(choice.display_text.isEmpty ? "View contact" : "View " + choice.display_text) {
                        sharedContact = try? CNContactVCardSerialization.contacts(with: Data(raw.utf8)).first
                        importError = nil
                        sheet = .contact
                    }
                } else if choice.type == "open_message", let id = choice.id, !id.isEmpty {
                    Button("View pinned message") { originalID = id; originalError = false; target = nil; sheet = .original }
                } else if choice.type == "event_time", let date = ISO8601DateFormatter().date(from: choice.display_text) {
                    Label(date.formatted(),systemImage: "calendar").font(.callout)
                } else if choice.type == "invite_expiry", let seconds = Double(choice.display_text) {
                    Text("Expires " + Date(timeIntervalSince1970: seconds).formatted()).font(.caption)
                } else if let id = choice.id, !id.isEmpty, ["list_row","quick_reply"].contains(choice.type) {
                    Button(choice.display_text) { Task { _ = await perform(.select(chat: chat.id,message: message.id,type: choice.type,option: id)) } }
                        .disabled(sending || unconfirmed || account.connection != .online)
                }
            }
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
        if !mentionData.isEmpty {
            let adjusted = WhatsAppMention.afterEditing(draft,to: text,mentions: draftMentions)
            mentionData = adjusted.isEmpty ? Data() : (try? JSONEncoder().encode(adjusted)) ?? Data()
        }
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
private struct WhatsAppContactPreview: View {
    let contact: CNContact

    var body: some View {
        let person = EntityContacts.model(contact)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label(person.name.isEmpty ? "Shared contact" : person.name,
                      systemImage: person.kind == .organization ? "building.2" : "person.crop.circle")
                    .font(.headline)
                if !person.organization.isEmpty && person.organization != person.name { Text(person.organization) }
                ForEach(Array(person.methods.enumerated()), id: \.offset) { _, method in
                    field(method.label, value: method.endpoint.value)
                }
                ForEach(contact.urlAddresses, id: \.identifier) { address in field("Website", value: address.value as String) }
                ForEach(contact.postalAddresses, id: \.identifier) { address in
                    field("Address", value: CNPostalAddressFormatter.string(from: address.value, style: .mailingAddress))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func field(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: label).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value).textSelection(.enabled)
        }
    }
}
private struct WhatsAppActivityLabel: View {
    @ObservedObject var activity: MacWhatsAppActivity
    var body: some View {
        if let text = activity.labels.values.sorted().first {
            Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .accessibilityLabel(activity.labels.values.sorted().joined(separator: ", "))
        }
    }
}
#endif

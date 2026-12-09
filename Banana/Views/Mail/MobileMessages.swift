#if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import Combine
import CoreImage.CIFilterBuiltins
import MobileWhatsAppBridge
import SwiftUI
import QuickLook
import ImageIO

private actor MobileWhatsAppTransport {
    struct Request: Encodable {
        let op: String
        var directory = ""
        var phone = ""
        var chat = ""
        var text = ""
        var message = ""
        var limit = 100
        var unread = false
        var options: [String] = []
    }

    func timeline(_ chat: String, limit: Int, names: WhatsAppNames, anchor: String?) throws -> WhatsAppInbox.Timeline {
        let data = try Self.execute(.init(op: anchor == nil ? "history" : "context", chat: chat, message: anchor ?? "", limit: limit))
        let store = URL.applicationSupportDirectory.appending(path: "WhatsApp")
        let repair = WhatsAppHistoryRepair(store: store)
        let records = try WhatsAppInbox.records(data)
        var resolved = names
        let ids = WhatsAppInbox.identities(records)
        let aliases = try resolved.mergePairs(Self.execute(.init(op: "identities", options: Array(ids))))
        resolved.rememberSenders(records, history: true)
        resolved.mergeProfiles(WhatsAppSessionContacts.read(database: store.appending(path: "session.db"), owner: names.linkedJID, identities: ids.union(aliases)))
        let classified = repair.applying(to: data, owner: names.linkedJID)
        return try WhatsAppInbox.timeline(repair.withMessageDetails(classified, names: resolved), in: chat, names: resolved)
    }

    nonisolated func run(_ request: Request) async throws -> Data {
        try await Task.detached(priority: .utility) { try Self.execute(request) }.value
    }

    private static func execute(_ request: Request) throws -> Data {
        let input = try JSONEncoder().encode(request)
        guard let result = String(decoding: input, as: UTF8.self).withCString({ BananaMobileWhatsApp($0) }) else {
            throw CocoaError(.fileReadUnknown)
        }
        defer { free(result) }
        let data = Data(bytes: result, count: strlen(result))
        struct Receipt: Decodable { let success: Bool; let error: String? }
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard receipt.success else { throw NSError(domain: "WhatsApp", code: 1, userInfo: [NSLocalizedDescriptionKey: receipt.error ?? "WhatsApp could not complete this action."]) }
        return data
    }
}

@MainActor final class MobileWhatsApp: ObservableObject {
    static let shared = MobileWhatsApp()
    enum Destination: Equatable {
        case chat(WhatsAppChat, String), mail(MailConversationID), mailResults(String)
    }
    @Published var destination: Destination?
    #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
    @Published private(set) var historyStatus = ""
    func backfill() async -> Bool {
        let link = DesktopAssistantLink.shared
        guard link.isPaired else { historyStatus = "Pair a Mac in Desktop Link"; return false }
        do {
            let more = try await link.backfillWhatsApp()
            historyStatus = more ? "Importing history" : "Up to date with paired Mac"
            return more
        } catch {
            if error.localizedDescription == WhatsAppPeerArchive.Failure.wrongAccount.localizedDescription {
                historyStatus = "WhatsApp accounts differ"
            } else if error.localizedDescription == WhatsAppPeerArchive.Failure.unavailable.localizedDescription {
                historyStatus = "Link WhatsApp on both devices"
            } else { historyStatus = "Waiting for paired Mac" }
            return false
        }
    }
    #endif
    struct Status: Decodable, Equatable {
        var linked_jid: String?
        var Phase = ""
        var Code = ""
        var Online = false
        var Linked = false
    }
    @Published var status = Status()
    @Published var error: String?
    @Published var setup = false
    @Published var chats = [WhatsAppChat]()
    @Published var previews = [String: String]()
    @Published var names = WhatsAppNames()
    private let transport = MobileWhatsAppTransport()
    private var opened = false
    private var linkTime: UIBackgroundTaskIdentifier = .invalid

    private func endLinkTime() {
        if linkTime != .invalid { UIApplication.shared.endBackgroundTask(linkTime); linkTime = .invalid }
    }

    func open() async throws {
        guard !opened else { return }
        var folder = URL.applicationSupportDirectory.appending(path: "WhatsApp")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        _ = try await transport.run(.init(op: "open", directory: folder.path))
        _ = try await transport.run(.init(op: "resume"))
        opened = true
    }

    func resume() async throws {
        try await open()
        _ = try await transport.run(.init(op: "resume"))
    }

    @discardableResult func refreshStatus() async throws -> Data {
        try await open()
        struct Response: Decodable { let data: Status }
        let statusData = try await transport.run(.init(op: "status"))
        let next = try JSONDecoder().decode(Response.self, from: statusData).data
        if next.Linked || next.Phase == "failed" { endLinkTime() }
        if status != next { status = next }
        return statusData
    }

    func refresh(unread: Bool, limit: Int, search: String = "") async throws {
        let statusData = try await refreshStatus()
        let list = try WhatsAppInbox.chats(await transport.run(.init(op: "chats", text: search, limit: limit, unread: unread)))
        let data = try await transport.run(.init(op: "recent", limit: limit))
        var directory = names
        try directory.setLinkedAccount(statusData)
        let records = try WhatsAppInbox.records(data)
        let ids = WhatsAppInbox.identities(records).union(list.map(\.jid))
        let aliases = try directory.mergePairs(await transport.run(.init(op: "identities", options: Array(ids))))
        let database = URL.applicationSupportDirectory.appending(path: "WhatsApp/session.db")
        let owner = directory.linkedJID
        directory.mergeProfiles(await Task.detached(priority: .utility) { WhatsAppSessionContacts.read(database: database, owner: owner, identities: ids.union(aliases)) }.value)
        directory.rememberSenders(records)
        let snippets = try WhatsAppInbox.previews(data, names: directory)
        guard !Task.isCancelled else { return }
        if directory != names { names = directory }
        if previews != snippets { previews = snippets }
        if chats != list { chats = list }
    }

    func link(_ phone: String) async {
        do {
            try await open()
            if !phone.isEmpty && linkTime == .invalid {
                linkTime = UIApplication.shared.beginBackgroundTask(withName: "WhatsApp pairing") { [weak self] in self?.endLinkTime() }
            }
            _ = try await transport.run(.init(op: "link", phone: phone))
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func cancelLink() async { endLinkTime(); _ = try? await transport.run(.init(op: "cancelLink")) }

    func search(_ query: String, limit: Int, cursor: String?) async throws -> Data {
        try await transport.run(.init(op: "search", text: query, message: cursor ?? "", limit: limit))
    }

    func history(_ chat: String, limit: Int, anchor: String? = nil) async throws -> WhatsAppInbox.Timeline {
        try await transport.timeline(chat, limit: limit, names: names, anchor: anchor)
    }

    func chat(_ id: String) async throws -> WhatsAppChat {
        struct Response: Decodable { let data: WhatsAppChat }
        let data = try await transport.run(.init(op: "chat", chat: id))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Response.self, from: data).data
    }

    func media(_ row: WhatsAppText) async throws -> URL {
        struct Result: Decodable { let data: String }
        let data = try await transport.run(.init(op: "media", chat: row.ChatJID, message: row.id))
        return URL(filePath: try JSONDecoder().decode(Result.self, from: data).data)
    }

    func react(_ emoji: String, to row: WhatsAppText) async throws {
        _ = try await transport.run(.init(op: "react", chat: row.ChatJID, text: emoji, message: row.id))
    }

    func vote(_ options: [String], on row: WhatsAppText) async throws {
        _ = try await transport.run(.init(op: "vote", chat: row.ChatJID, message: row.id, options: options))
    }

    func changeChat(_ chat: String, action: String) async throws {
        _ = try await transport.run(.init(op: action, chat: chat))
    }

    func read(_ chat: String, through message: String) async throws {
        _ = try await transport.run(.init(op: "read", chat: chat, message: message))
    }

    func send(_ text: String, in chat: String) async throws {
        _ = try await transport.run(.init(op: "send", chat: chat, text: text))
    }
}

struct MobileWhatsAppSettings: View {
    @ObservedObject private var account = MobileWhatsApp.shared
    var body: some View {
        Section("WhatsApp") {
            if account.status.Linked { LabeledContent("WhatsApp account", value: account.status.Online ? "Connected" : "Offline") }
            else { Button("Link WhatsApp") { account.setup = true } }
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            if account.status.Linked && !account.historyStatus.isEmpty { LabeledContent("History backfill", value: account.historyStatus) }
            #endif
        }
        .sheet(isPresented: $account.setup) { MobileWhatsAppSetup() }
        .task { try? await account.refreshStatus() }
    }
}

private struct MobileWhatsAppSetup: View {
    @ObservedObject var account = MobileWhatsApp.shared
    @Environment(\.dismiss) private var dismiss
    @State private var phone = ""
    var body: some View {
        NavigationStack {
            Form {
                if account.status.Linked { Label("WhatsApp linked", systemImage: "checkmark.circle") }
                else if account.status.Phase == "qr" || account.status.Phase == "code" {
                    Section(account.status.Phase == "code" ? "In WhatsApp, choose Link with phone number instead" : "WhatsApp → Linked devices → Link a device") {
                        if account.status.Phase == "code" {
                            Text(account.status.Code).font(.title.monospaced()).textSelection(.enabled)
                            Button("Copy linking code", systemImage: "doc.on.doc") {
                                UIPasteboard.general.setItems([["public.utf8-plain-text": account.status.Code]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                            }
                        } else {
                            let filter = CIFilter.qrCodeGenerator()
                            let image: CGImage? = {
                                filter.message = Data(account.status.Code.utf8)
                                return filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
                            }()
                            if let image { Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit().padding().background(.white) }
                        }
                    }
                } else if account.status.Phase == "connecting" { ProgressView("Connecting…") }
                else {
                    Section("Link with phone number") {
                        TextField("Number with country code", text: $phone).keyboardType(.phonePad)
                        Button("Get linking code") { Task { await account.link(phone.filter(\.isNumber)) } }
                            .disabled(phone.filter(\.isNumber).count < 7)
                    }
                    Button("Show QR code") { Task { await account.link("") } }
                    if account.status.Phase == "failed" { Text("Linking failed. Try again.") }
                }
                if let error = account.error { Text(error) }
            }.navigationTitle("Link WhatsApp")
                .toolbar { Button("Done") { dismiss() } }
        }
        .onDisappear { Task { await account.cancelLink() } }
        .task {
            while !Task.isCancelled {
                try? await account.refreshStatus()
                if account.status.Linked { dismiss(); return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }
}

private enum MobileConversation: Identifiable {
    case mail(MailRow), chat(WhatsAppChat)
    var id: MessagesConversationKey {
        switch self {
        case let .mail(row): .mail(account: row.id.account, thread: row.id.thread)
        case let .chat(row): .whatsApp(account: "mobile", chat: row.id)
        }
    }
    var isUnread: Bool {
        switch self {
        case let .mail(row): row.isUnread
        case let .chat(row): row.unread
        }
    }

    var date: Date { switch self { case let .mail(row): row.date; case let .chat(row): row.last_message_ts } }
}

struct MobileMessagesInbox: View {
    @ObservedObject private var account = MobileWhatsApp.shared
    @ObservedObject private var mail = MailApplication.shared
    @Environment(\.layoutClass) private var layoutClass
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.scenePhase) private var phase
    @State private var rows = [MailRow]()
    #if DEBUG && targetEnvironment(simulator)
    @State private var openedFixture = false
    #endif
    @State private var limit = 50
    @State private var search = ""
    @State private var searchAnchor: String?
    @State private var externalEmail: MailConversationID?
    @State private var rowError: String?
    @State private var moreMail = false
    @State private var mailboxes = false
    @State private var selected: MobileConversation?
    @State private var scope = MessagesAccountScope.all
    @AppStorage("messagesInboxLane") private var lane = MessagesInboxLane.main
    @AppStorage("messagesInboxUnreadMail") private var unreadMail = false
    @AppStorage("messagesInboxUnreadWhatsApp") private var unreadChat = false
    @AppStorage("messagesMobileRouting") private var routingData = Data()
    private var routing: MessagesInboxRouting { (try? JSONDecoder().decode(MessagesInboxRouting.self, from: routingData)) ?? .init() }
    private var entries: [MobileConversation] {
        var values = (scope == .whatsApp ? [] : rows.map(MobileConversation.mail)) + (scope == .email ? [] : account.chats.map(MobileConversation.chat))
        if let selected, !values.contains(where: { $0.id == selected.id }) { values.append(selected) }
        let routes = routing
        return values.filter { routes.includes($0.id, in: lane) }.sorted { $0.date > $1.date }
    }

    private func save(_ next: MessagesInboxRouting) {
        if let data = try? JSONEncoder().encode(next) { routingData = data }
    }

    private func change(_ row: MobileConversation, archive: Bool) {
        if row.id == selected?.id && (archive || !row.isUnread) { choose(nil) }
        switch row {
        case let .mail(item):
            mail.session?.send(.actOnRow(archive ? .done : .toggleRead, item))
        case let .chat(item):
            Task {
                do {
                    try await account.changeChat(item.id, action: archive ? "archive" : (item.unread ? "mark-read" : "mark-unread"))
                    try await account.refresh(unread: unreadChat, limit: limit, search: search)
                    rowError = nil
                } catch { rowError = error.localizedDescription }
            }
        }
    }

    private func choose(_ row: MobileConversation?) {
        if case .mail = selected { mail.session?.close() }
        externalEmail = nil
        searchAnchor = nil
        selected = row
        if case let .mail(item) = row { mail.session?.openFromPush(item.id) }
    }

    var body: some View {
        Group {
            if layoutClass == .regular && !textSize.isAccessibilitySize {
                NavigationSplitView(columnVisibility: .constant(.all)) {
                    inbox
                        .environment(\.shellFieldInDetail, true)
                        .navigationSplitViewColumnWidth(min: 360, ideal: 400, max: 460)
                        .toolbar(removing: .sidebarToggle)
                } detail: {
                    NavigationStack { reader.shellDetailToolbar() }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                NavigationStack {
                    inbox.navigationDestination(isPresented: Binding(get: { selected != nil || externalEmail != nil }, set: { if !$0 { choose(nil) } })) { reader.shellDetailToolbar() }
                }
            }
        }
        .onReceive(mail.session?.sentAndDone.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { host in
            let key = MessagesConversationKey.mail(account: host.account, thread: host.thread)
            guard selected?.id == key || externalEmail == host else { return }
            let ordered = entries
            if let index = ordered.firstIndex(where: { $0.id == key }) {
                choose(ordered.dropFirst(index + 1).first ?? ordered.prefix(index).last)
            } else { choose(nil) }
        }
        .sheet(isPresented: $account.setup) { MobileWhatsAppSetup() }
        .sheet(isPresented: $mailboxes) { NavigationStack { MailSection().toolbar { Button("Done") { mailboxes = false } } } }
        #if DEBUG && targetEnvironment(simulator)
        .onChange(of: rows) {
            let args = ProcessInfo.processInfo.arguments
            guard !openedFixture, args.contains("--mail-fixtures"), let index = args.firstIndex(of: "--mail-open"),
                  args.indices.contains(index + 1), let row = rows.first(where: { $0.id.thread == args[index + 1] }) else { return }
            openedFixture = true
            choose(.mail(row))
        }
        .onChange(of: account.chats) {
            let args = ProcessInfo.processInfo.arguments
            if !openedFixture, args.contains("--mail-fixtures"), let index = args.firstIndex(of: "--messages-open-chat"), args.indices.contains(index + 1),
               let chat = account.chats.first(where: { $0.id == args[index + 1] }) {
                openedFixture = true
                choose(.chat(chat))
            }
        }
        #endif
        .task(id: "\(String(describing: account.destination))-\(mail.session != nil)") {
            guard let destination = account.destination else { return }
            switch destination {
            case let .chat(chat, message):
                choose(.chat(chat))
                searchAnchor = message
            case let .mail(id):
                guard let session = mail.session else { return }
                choose(nil)
                externalEmail = id
                session.openFromPush(id)
            case let .mailResults(words):
                choose(nil)
                search = LiveFilterParser.parse(words, scope: "mail").searchExpression
                scope = .email
            }
            account.destination = nil
        }
        .task(id: routing.nextWake) {
            guard let wake = routing.nextWake else { return }
            do { try await Task.sleep(for: .seconds(max(0, wake.timeIntervalSinceNow))) } catch { return }
            var next = routing; next.wake(at: Date()); save(next)
        }
        .onChange(of: lane) { choose(nil) }
        .onChange(of: scope) { choose(nil) }
        .task { mail.start() }
        .task(id: "\(limit)-\(phase)-\(unreadChat)-\(search)") {
            guard phase == .active else { return }
            while !Task.isCancelled {
                do {
                    try await account.refresh(unread: unreadChat, limit: limit, search: search)
                    if case let .chat(current) = selected, !account.chats.contains(where: { $0.id == current.id }) {
                        let updated = try await account.chat(current.id)
                        if !Task.isCancelled, selected?.id == MobileConversation.chat(current).id, current != updated {
                            selected = .chat(updated)
                        }
                    }
                    account.error = nil
                }
                catch { account.error = error.localizedDescription }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
        .task(id: "\(mail.session.map(ObjectIdentifier.init).debugDescription)-\(limit)-\(unreadMail)-\(search)") {
            guard let session = mail.session else { return }
            let screen = UUID()
            session.enter(screen: screen)
            session.finishLaunch()
            let watch = session.source.observeList(.init(place: search.isEmpty ? .mailbox(.inbox) : .search(search), filters: unreadMail ? [.unread] : []), limit: limit) {
                rows = $0.rows; moreMail = $0.hasMore
            }
            defer { watch.cancel(); session.leave(screen: screen) }
            do { while !Task.isCancelled { try await Task.sleep(for: .seconds(3600)) } } catch {}
        }
    }

    private var inbox: some View {
        let dates = MailDateText.Rows(now: .now)
        let visible = entries
        return VStack(spacing: 0) {
            if let error = rowError ?? account.error { Text(error).font(.caption) }
            List {
                ForEach(visible) { row in
                    Group {
                        switch row {
                        case let .mail(item):
                            MailThreeLineRow(display: MailRowDisplay(item, dates: dates), people: item.people)
                        case let .chat(item):
                            let name = account.names.title(item)
                            HStack(alignment: .top, spacing: 0) {
                                MailUnreadDot(isUnread: row.isUnread).frame(height: DS.Mail.face)
                                Monogram(initial: MailFace.initial(name: name, address: ""), hue: MailFace.hue(item.id), size: DS.Mail.face)
                                    .overlay(alignment: .bottomTrailing) {
                                        Image(systemName: "bubble.left.fill")
                                            .font(.system(size: DS.Mail.face / 3))
                                            .foregroundStyle(.secondary)
                                            .padding(2)
                                            .background(.background, in: Circle())
                                    }
                                    .modifier(MobileChatContact(reference: EntityReference.whatsAppChat(account.names.key(item.id), name: name)))
                                    .padding(.trailing, DS.Space.m)
                                VStack(alignment: .leading, spacing: DS.Space.hair) {
                                    let title = Text(name).font(.callout.weight(row.isUnread ? .semibold : .regular))
                                    let date = Text(dates.string(for: row.date)).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                                    if textSize.isAccessibilitySize {
                                        title.lineLimit(2).modifier(MobileChatContact(reference: EntityReference.whatsAppChat(account.names.key(item.id), name: name)))
                                    } else {
                                        HStack(alignment: .firstTextBaseline) {
                                            title.lineLimit(1).modifier(MobileChatContact(reference: EntityReference.whatsAppChat(account.names.key(item.id), name: name)))
                                            Spacer(minLength: DS.Space.s)
                                            date.fixedSize()
                                        }
                                    }
                                    Text(account.previews[account.names.key(item.id)] ?? "")
                                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                                    if textSize.isAccessibilitySize { date }
                                }.padding(.trailing, DS.Space.l)
                            }.padding(.top, DS.Space.s)
                        }
                    }.contentShape(Rectangle())
                        .onTapGesture { choose(row) }
                        .accessibilityAction(named: "Open conversation") { choose(row) }
                        .accessibilityAddTraits(row.id == selected?.id ? .isSelected : [])
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: DS.Space.s, trailing: 0))
                        .accessibilityValue(Text(row.isUnread ? "Unread" : "Read"))
                        .listRowBackground(DS.Palette.card.overlay(row.id == selected?.id ? DS.Palette.selection : .clear))
                        .modifier(MessagesRowActions(unread: row.isUnread, lane: lane, enabled: true, mark: {
                            change(row, archive: false)
                        }, done: { change(row, archive: true) }, snooze: { date in
                            if case let .mail(item) = row { mail.session?.send(.actOnRow(.snooze(until: date, ifNoReply: false), item)) }
                            else { var next = routing; next.snooze(row.id, until: date); save(next) }
                            if row.id == selected?.id { choose(nil) }
                        }, move: {
                            var next = routing; next.move(row.id, to: lane.other); save(next)
                            if row.id == selected?.id { choose(nil) }
                        }))
                }
                if moreMail || account.chats.count >= limit { Button("Show more conversations") { limit += 50 } }
            }.listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DS.Palette.page)
            .shellBottomBarClearance()
            .contentMargins(.top, DS.Space.s, for: .scrollContent)
            .overlay { if visible.isEmpty && !moreMail && account.chats.count < limit { ContentUnavailableView("No conversations", systemImage: "tray") } }
        }
            .pageNavigationTitle("Messages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ReviewToolbarItem(section: .mail)
                ToolbarItem(placement: .topBarLeading) {
                    PageSwitch(label: "Inbox", selection: $lane, choices: MessagesInboxLane.allCases, title: \.title, fills: true)
                        .controlSize(.large)
                        .fixedSize(horizontal: true, vertical: false)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .accessibilityIdentifier("messages.lane")
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarSpacer(.fixed, placement: .topBarLeading)
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Accounts", selection: $scope) {
                            Text("All accounts").tag(MessagesAccountScope.all)
                            Text("All Mail").tag(MessagesAccountScope.email)
                            Text("WhatsApp").tag(MessagesAccountScope.whatsApp)
                        }
                        Toggle("Hide read email", isOn: $unreadMail)
                        Toggle("Hide read WhatsApp chats", isOn: $unreadChat)
                        if !account.status.Linked { Button("Link WhatsApp") { account.setup = true } }
                        Button("Mailboxes") { mailboxes = true }
                        Button("Add Google account") { Task { await GoogleCalendarService.shared.connect() } }
                    } label: {
                        Image(systemName: scope != .all || unreadMail || unreadChat
                              ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                    }
                    .accessibilityLabel("Accounts and filters")
                }
                if !search.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) { Button("Clear search") { search = "" } }
                }
            }
    }

    @ViewBuilder private var reader: some View {
        if case let .chat(chat) = selected { MobileWhatsAppReader(chat: chat, anchor: $searchAnchor).id(chat.id) }
        else if let session = mail.session, selected != nil || externalEmail != nil {
            MobileMailReader(session: session, navigation: session.navigation) { id, unread in
                if case var .mail(row) = selected, row.id == id, row.isUnread != unread {
                    row.isUnread = unread
                    selected = .mail(row)
                }
            }
        }
        else { ContentUnavailableView("Select a conversation", systemImage: "bubble.left.and.bubble.right") }
    }
}

private struct MobileMailReader: View {
    let session: MailSession
    @ObservedObject var navigation: MailNavigation
    @State private var details: MailReaderModel?
    var readStateChanged: (MailConversationID, Bool) -> Void
    var body: some View {
        if let reader = navigation.reader { MailConversationScreen(session: session, reader: reader, inlineComposer: false)
            .id(reader.id)
            .onChange(of: navigation.detailsAsks) { details = reader }
            .sheet(isPresented: Binding(get: { details != nil }, set: { if !$0 { details = nil } })) {
                if let details { MailDetailsSheet(reader: details) }
            }
            .modifier(MailSnoozeSheetHost(session: session, navigation: navigation))
            .modifier(MailSenderBlockHost(session: session, navigation: navigation))
            .onReceive(reader.$conversation) { conversation in
                if let conversation { readStateChanged(conversation.id, conversation.messages.contains(where: \.isUnread)) }
            }
            .environment(\.mailSession, session)
            .sheet(isPresented: Binding(get: { navigation.composer != nil }, set: { if !$0 { session.closeComposer() } })) {
                if let composer = navigation.composer { MailComposerSheet(session: session, model: composer) }
            }
        }
        else { ProgressView() }
    }
}

private struct MobileWhatsAppReader: View {
    let chat: WhatsAppChat
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.toastBottomInset) private var shellInset
    @ObservedObject private var account = MobileWhatsApp.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.sectionInFront) private var inFront
    @State private var messages = [WhatsAppText]()
    @State private var limit = 75
    @State private var hasEarlier = false
    @State private var atBottom = false
    @State private var acknowledged: String?
    @State private var error: String?
    @State private var sending = false
    @State private var quotes: [String: WhatsAppInbox.Quote] = [:]
    @State private var reactions: [String: [String: String]] = [:]
    @State private var items: [WhatsAppInbox.ChatItem] = []
    @State private var preview: URL?
    @AppStorage private var draft: String
    @AppStorage private var uncertain: Bool
    @Binding var anchor: String?
    init(chat: WhatsAppChat, anchor: Binding<String?>) {
        _anchor = anchor
        self.chat = chat
        _draft = AppStorage(wrappedValue: "", "whatsapp.mobile.draft." + chat.id)
        _uncertain = AppStorage(wrappedValue: false, "whatsapp.mobile.pending." + chat.id)
    }
    var body: some View {
        VStack {
            if anchor != nil { Button("Jump to latest") { anchor = nil } }
            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    if hasEarlier { Button("Earlier messages") { limit += 75 } }
                    ForEach(items) { item in
                        let message = item.message
                        if item.startsDay, let date = message.Timestamp { Text(date, style: .date).font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.vertical, 5) }
                        VStack(alignment: .leading, spacing: 3) {
                            if item.startsSenderRun && chat.kind == "group" && !message.FromMe {
                                let name = account.names.person(message.SenderJID, suggested: message.SenderName)
                                Text(name).font(.caption).foregroundStyle(.secondary)
                                    .modifier(MobileChatContact(reference: EntityReference.whatsAppParticipant(account.names.key(message.SenderJID), name: name)))
                            }
                            if let quote = quotes[message.id] {
                                VStack(alignment: .leading) {
                                    if let author = quote.author { Text(author).bold() }
                                    Text(quote.excerpt).lineLimit(3)
                                }.font(.caption).padding(6).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 6))
                            }
                            if let poll = message.BananaPoll {
                                Text(poll.question).bold()
                                ForEach(poll.options, id: \.self) { option in
                                    Button {
                                        var votes = poll.selection(names: account.names)
                                        if votes.contains(option) { votes.remove(option) }
                                        else if poll.limit == 1 { votes = [option] }
                                        else if poll.limit == 0 || votes.count < poll.limit { votes.insert(option) }
                                        Task { do { try await account.vote(poll.options.filter(votes.contains), on: message) } catch { self.error = error.localizedDescription } }
                                    } label: { HStack { Text(option); Spacer(); Text(String(poll.count(for: option))) } }
                                }
                            } else if !item.photos.isEmpty {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))]) {
                                    ForEach(item.photos) { photo in MobileWhatsAppMedia(row: photo, preview: $preview) }
                                }.frame(maxWidth: 260)
                            } else if message.isPhoto || message.isSticker || message.canOpenAttachment {
                                MobileWhatsAppMedia(row: message, preview: $preview)
                                if let caption = message.MediaCaption, !caption.isEmpty { Text(caption) }
                            } else { MobileWhatsAppBody(message: message) }
                            if let votes = reactions[message.id] {
                                let emoji = votes.values.filter { !$0.isEmpty }.sorted().joined(separator: " ")
                                if !emoji.isEmpty { Text(emoji).font(.caption) }
                            }
                            if let stamp = message.Timestamp { Text(stamp, style: .time).font(.caption2).foregroundStyle(.secondary) }
                        }.padding(10).background(message.FromMe ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                        .contextMenu {
                            if message.canInteract {
                                Menu("React") {
                                    ForEach(["👍","❤️","😂","😮","😢","🙏"], id: \.self) { emoji in
                                        Button(emoji) { Task { do { try await account.react(emoji, to: message) } catch { self.error = error.localizedDescription } } }
                                    }
                                }
                            }
                        }
                        .id(item.id)
                        .frame(maxWidth: .infinity, alignment: message.FromMe ? .trailing : .leading)
                    }
                }.padding(.horizontal)
            }.defaultScrollAnchor(.bottom)
            .onScrollGeometryChange(for: Bool.self) { $0.visibleRect.maxY >= $0.contentSize.height - 1 } action: { _, value in atBottom = value }
            .onChange(of: items, initial: true) {
                if let anchor, let item = items.first(where: { $0.id == anchor || $0.photos.contains(where: { $0.id == anchor }) }) { proxy.scrollTo(item.id, anchor: .center) }
            }
            }
            if let error { Text(error).font(.caption) }
            if uncertain && !sending { Button("Check conversation before retrying") { uncertain = false } }
            HStack(alignment: .bottom, spacing: DS.Space.xs) {
                let prompt = account.status.Online ? "Message via WhatsApp" : "WhatsApp offline"
                TextField(prompt, text: $draft, prompt: Text(prompt).foregroundColor(.secondary), axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .padding(.leading, DS.Space.l)
                    .padding(.vertical, DS.Space.s)
                    .frame(minHeight: 44, alignment: .center)
                Button { Task { await send() } } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Send")
                .disabled(sending || uncertain || !account.status.Online || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.quaternary).allowsHitTesting(false) }
            .padding(.horizontal, DS.Space.l)
            .padding(.bottom, bottomBarShell ? shellInset + DS.Space.xs : DS.Space.xs)
        }
        .navigationTitle(account.names.title(chat))
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(account.names.title(chat)).font(.headline)
                    .modifier(MobileChatContact(reference: EntityReference.whatsAppChat(account.names.key(chat.id), name: account.names.title(chat))))
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .quickLookPreview($preview)
        .task(id: "\(phase)-\(limit)-\(inFront)-\(anchor ?? "")") {
            guard inFront && phase == .active else { return }
            while !Task.isCancelled {
                do {
                    let page = try await account.history(chat.id, limit: limit, anchor: anchor)
                    guard !Task.isCancelled else { return }
                    hasEarlier = page.cursor != nil
                    if messages != page.messages { messages = page.messages; items = WhatsAppInbox.chatItems(messages, names: account.names) }
                    if quotes != page.quotes { quotes = page.quotes }
                    if reactions != page.reactions { reactions = page.reactions }
                    if anchor == nil, atBottom, let id = messages.last(where: \.isInboundReadBoundary)?.id, acknowledged != id, account.status.Online {
                        try await account.read(chat.id, through: id)
                        acknowledged = id
                    }
                } catch { self.error = error.localizedDescription }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }
    private func send() async {
        guard !sending, !uncertain else { return }
        let text = draft
        sending = true; uncertain = true
        defer { sending = false }
        do { try await account.send(text, in: chat.id); uncertain = false; if draft == text { draft = "" }; error = nil }
        catch { self.error = error.localizedDescription }
    }
}
private struct MobileChatContact: ViewModifier {
    let reference: EntityReference?
    func body(content: Content) -> some View {
        if let reference { EntityNameButton(reference: reference) { content } }
        else { content }
    }
}

private struct MobileWhatsAppBody: View {
    let message: WhatsAppText
    @State private var formatted: AttributedString?
    @State private var contact: WhatsAppMention?
    var body: some View {
        Text(formatted ?? AttributedString(message.body)).textSelection(.enabled)
            .task(id: message) {
                let value = await Task.detached { MacWhatsAppText.formatted(message.body, mentions: message.mentions ?? []) }.value
                if !Task.isCancelled { formatted = value }
            }
            .environment(\.openURL, OpenURLAction { url in
                if url.scheme == "banana-mention", let index = Int(url.lastPathComponent), let mentions = message.mentions, mentions.indices.contains(index) {
                    contact = mentions[index]
                    return .handled
                }
                return LinkPolicy.allowed(url) == nil ? .discarded : .systemAction
            })
            .sheet(isPresented: Binding(get: { contact != nil }, set: { if !$0 { contact = nil } })) {
                if let contact {
                    MobileEntityCard(reference: EntityReference(endpoint: .whatsApp(contact.jid), name: contact.name, context: "WhatsApp", phone: contact.phone))
                }
            }
    }
}

private struct MobileWhatsAppMedia: View {
    let row: WhatsAppText
    @Binding var preview: URL?
    @State private var thumbnail: UIImage?
    @State private var file: URL?
    @State private var failed = false
    var body: some View {
        Button {
            if let file { preview = file } else { Task { await load(open: true) } }
        } label: {
            if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFit().frame(maxWidth: 240, maxHeight: 240) }
            else { Label(failed ? "Retry attachment" : row.Filename ?? row.MediaType.capitalized, systemImage: "paperclip") }
        }
        .task(id: row.id) { if row.isPhoto || row.isSticker { await load(open: false) } }
    }
    private func load(open: Bool) async {
        do {
            let url = try await MobileWhatsApp.shared.media(row)
            guard !Task.isCancelled else { return }
            file = url
            if open { preview = url }
            if row.isPhoto || row.isSticker {
                thumbnail = await Task.detached {
                    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways:true, kCGImageSourceCreateThumbnailWithTransform:true, kCGImageSourceThumbnailMaxPixelSize:480] as CFDictionary) else { return nil as UIImage? }
                    return UIImage(cgImage: image)
                }.value
            }
        } catch { failed = true }
    }
}
#endif

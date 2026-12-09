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
    @Published var status = Status() {
        didSet { if status != oldValue { chatsSubject.send() } }
    }
    @Published var error: String?
    @Published var setup = false
    @Published var chats = [WhatsAppChat]() {
        didSet { if chats != oldValue { chatsSubject.send() } }
    }
    @Published var previews = [String: String]() {
        didSet { if previews != oldValue { chatsSubject.send() } }
    }
    @Published var names = WhatsAppNames() {
        didSet { if names != oldValue { chatsSubject.send() } }
    }
    private let chatsSubject = PassthroughSubject<Void, Never>()
    private let transport = MobileWhatsAppTransport()
    private var opened = false
    private var linkTime: UIBackgroundTaskIdentifier = .invalid

    var hasSavedSession: Bool {
        let linked = URL.applicationSupportDirectory.appending(path: "WhatsApp/linked")
        return FileManager.default.fileExists(atPath: linked.path)
    }

    private var savedLinkedJID: String? {
        let linked = URL.applicationSupportDirectory.appending(path: "WhatsApp/linked")
        guard let raw = try? String(contentsOf: linked, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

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
        try await open()
        return try await transport.timeline(chat, limit: limit, names: names, anchor: anchor)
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

    func unlink() async throws {
        let folder = URL.applicationSupportDirectory.appending(path: "WhatsApp")
        _ = try await transport.run(.init(op: "unlink", directory: folder.path))
        opened = false
        endLinkTime()
        status = Status()
        chats = []
        previews = [:]
        names = WhatsAppNames()
        error = nil
        chatsSubject.send()
    }
}

struct MobileWhatsAppSettings: View {
    @ObservedObject private var account = MobileWhatsApp.shared
    @State private var confirmUnlink = false
    var body: some View {
        Section("WhatsApp") {
            if account.status.Linked {
                LabeledContent("WhatsApp account", value: account.status.Online ? "Connected" : "Offline")
            } else {
                Button("Link WhatsApp") { account.setup = true }
            }
            if account.status.Linked || account.hasSavedSession {
                Button("Disconnect WhatsApp", role: .destructive) { confirmUnlink = true }
            }
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            if account.status.Linked && !account.historyStatus.isEmpty { LabeledContent("History backfill", value: account.historyStatus) }
            #endif
        }
        .sheet(isPresented: $account.setup) { MobileWhatsAppSetup() }
        .confirmationDialog("Disconnect WhatsApp from this device?", isPresented: $confirmUnlink, titleVisibility: .visible) {
            Button("Disconnect WhatsApp", role: .destructive) {
                Task { try? await account.unlink() }
            }
            Button("Cancel", role: .cancel) {}
        }
        .task { try? await account.refreshStatus() }
    }
}

struct MobileWhatsAppSetup: View {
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
                            if let image = Self.qrImage(for: account.status.Code) {
                                Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit().padding().background(.white)
                            }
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

    @MainActor private static let qrContext = CIContext()
    @MainActor private static var cachedQR: (code: String, image: CGImage)?

    @MainActor private static func qrImage(for code: String) -> CGImage? {
        if let cached = cachedQR, cached.code == code { return cached.image }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        guard let output = filter.outputImage,
              let image = qrContext.createCGImage(output, from: output.extent) else { return nil }
        cachedQR = (code, image)
        return image
    }
}

struct MobileWhatsAppReader: View {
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
    var onMarkRead: (() -> Void)? = nil

    init(chat: WhatsAppChat, anchor: Binding<String?>, onMarkRead: (() -> Void)? = nil) {
        _anchor = anchor
        self.onMarkRead = onMarkRead
        self.chat = chat
        _draft = AppStorage(wrappedValue: "", "whatsapp.mobile.draft." + chat.id)
        _uncertain = AppStorage(wrappedValue: false, "whatsapp.mobile.pending." + chat.id)
    }
    var body: some View {
        VStack {
            if anchor != nil { Button("Jump to latest") { anchor = nil } }
            ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 6) {
                    if hasEarlier { Button("Earlier messages") { limit += 75 } }
                    ForEach(items) { item in
                        let message = item.message
                        VStack(spacing: 6) {
                            if item.startsDay, let date = message.Timestamp { Text(date, style: .date).font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.vertical, 5) }
                            HStack(alignment: .top, spacing: 0) {
                                if message.FromMe { Spacer(minLength: 32) }
                                VStack(alignment: message.FromMe ? .trailing : .leading, spacing: 3) {
                                    if item.startsSenderRun && chat.kind == "group" && !message.FromMe {
                                        let name = account.names.person(message.SenderJID, suggested: message.SenderName)
                                        let sender = account.names.key(message.SenderJID)
                                        let reference = EntityReference.whatsAppParticipant(sender, name: name)
                                            ?? EntityReference(endpoint: .whatsApp(sender), name: name, context: "WhatsApp", allowsMatching: false)
                                        EntityNameButton(reference: reference) {
                                            Text(name)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 2)
                                        }
                                        .accessibilityIdentifier("whatsapp.sender." + message.id)
                                    }
                                    VStack(alignment: .leading, spacing: 3) {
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
                                    }
                                    .padding(10)
                                    .background(message.FromMe ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                                    .contextMenu {
                                        if message.canInteract {
                                            Menu("React") {
                                                ForEach(["👍","❤️","😂","😮","😢","🙏"], id: \.self) { emoji in
                                                    Button(emoji) { Task { do { try await account.react(emoji, to: message) } catch { self.error = error.localizedDescription } } }
                                                }
                                            }
                                        }
                                    }
                                }
                                if !message.FromMe { Spacer(minLength: 32) }
                            }
                        }
                        .id(item.id)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal)
            }
            .onScrollGeometryChange(for: Bool.self) { $0.visibleRect.maxY >= $0.contentSize.height - 1 } action: { _, value in atBottom = value }
            .onChange(of: items, initial: true) { oldItems, newItems in
                if let target = anchor,
                   let match = newItems.first(where: { $0.id == target || $0.photos.contains(where: { $0.id == target }) }) {
                    proxy.scrollTo(match.id, anchor: .center)
                } else if anchor == nil, let latest = newItems.last?.id,
                          oldItems.isEmpty || (atBottom && oldItems.last?.id != latest) {
                    proxy.scrollTo(latest, anchor: .bottom)
                }
            }
            .onChange(of: anchor) { _, target in
                if let target,
                   let match = items.first(where: { $0.id == target || $0.photos.contains(where: { $0.id == target }) }) {
                    proxy.scrollTo(match.id, anchor: .center)
                } else if target == nil, let latest = items.last?.id {
                    proxy.scrollTo(latest, anchor: .bottom)
                }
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
        .quickLookPreview($preview)
        .task(id: "\(phase)-\(limit)-\(inFront)-\(anchor ?? "")") {
            guard inFront && phase == .active else { return }
            while !Task.isCancelled {
                do {
                    let page = try await account.history(chat.id, limit: limit, anchor: anchor)
                    guard !Task.isCancelled else { return }
                    if error != nil { error = nil }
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

private struct MobileWhatsAppBody: View {
    let message: WhatsAppText
    @Environment(\.openEntityCard) private var openEntityCard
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
                    let mention = mentions[index]
                    if let openEntityCard {
                        openEntityCard(EntityCardRequest(reference: EntityReference(endpoint: .whatsApp(mention.jid), name: mention.name, context: "WhatsApp", phone: mention.phone)))
                    } else {
                        contact = mention
                    }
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

extension MobileWhatsApp: MessagesChatFeed {
    var isLinked: Bool { status.Linked || !(ownerAccount ?? "").isEmpty }
    var ownerAccount: String? {
        [status.linked_jid, names.linkedJID, savedLinkedJID]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }
    var supportsUnarchive: Bool { true }

    var chatSummaries: [MessagesChatSummary] {
        chats.map { summary(for: $0) }
    }

    var unreadChatSummaries: [MessagesChatSummary]? { nil }

    var draftChatSummaries: [MessagesChatSummary] { [] }

    var chatsChanged: AnyPublisher<Void, Never> {
        chatsSubject.eraseToAnyPublisher()
    }

    func setArchived(_ archived: Bool, chatJID: String) async throws {
        try await changeChat(chatJID, action: archived ? "archive" : "unarchive")
        try? await refresh(unread: false, limit: max(50, chats.count))
    }

    func setRead(_ isRead: Bool, chatJID: String) async throws {
        try await changeChat(chatJID, action: isRead ? "mark-read" : "mark-unread")
        try? await refresh(unread: false, limit: max(50, chats.count))
    }

    func searchChats(query: String, limit: Int) async -> [MessagesChatSummary] {
        guard isLinked else { return [] }
        do {
            let data = try await transport.run(.init(op: "chats", text: query, limit: limit, unread: false))
            return try WhatsAppInbox.chats(data).map { summary(for: $0) }
        } catch {
            return []
        }
    }

    private func summary(for chat: WhatsAppChat) -> MessagesChatSummary {
        MessagesChatSummary(
            jid: chat.jid,
            title: names.title(chat),
            preview: previews[names.key(chat.jid)] ?? "",
            lastDate: chat.last_message_ts,
            isUnread: chat.unread,
            isArchived: chat.archived,
            isGroup: chat.kind == "group",
            isDraft: false
        )
    }
}
#endif

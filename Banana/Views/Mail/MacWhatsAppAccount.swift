#if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import AppKit
import Combine
import CryptoKit
import ImageIO

@MainActor
final class MacWhatsAppAccount: ObservableObject, MacWhatsAppChatDirectory {
    private final class CachedPortrait {
        let image: CGImage?
        let expires: Date
        init(_ image: CGImage?) {
            self.image = image
            expires = Date().addingTimeInterval(image == nil ? 60 : 900)
        }
    }

    private let portraits: NSCache<NSString, CachedPortrait> = {
        let cache = NSCache<NSString, CachedPortrait>()
        cache.countLimit = 256
        return cache
    }()
    private var portraitRequests: [String: Task<CGImage?, Never>] = [:]
    private var portraitLanes = [Task<CGImage?, Never>?](repeating: nil, count: 2)
    private var portraitLane = 0
    private let portraitSession = URLSession(configuration: .ephemeral)

    var portraitSessionID: String? {
        guard isAccessAllowed, connection != .revoked else { return nil }
        return accountID.map { $0 + (connection == .online ? ":online" : ":local") }
    }

    func profilePhoto(for jid: String, full: Bool) async -> CGImage? {
        await portrait(for: jid, full: full, savedOnly: false)
    }

    func savedProfilePhoto(for jid: String, full: Bool) async -> CGImage? {
        await portrait(for: jid, full: full, savedOnly: true)
    }

    private func portrait(for jid: String, full: Bool, savedOnly: Bool) async -> CGImage? {
        guard isAccessAllowed, let account = accountID, connection != .revoked else { return nil }
        let identities = names.portraitIdentities(for: jid)
        let key = account + ":" + identities.joined(separator: ",") + (full ? ":full" : ":preview")
        if let cached = portraits.object(forKey: key as NSString), cached.expires > Date() { return cached.image }
        let requestKey = key + (savedOnly ? ":local" : "")
        if let pending = portraitRequests[requestKey] { return await pending.value }
        let files = portraitFiles(identities, account: account, full: full)
        let request = Task<CGImage?, Never> {
            let saved = await Task.detached(priority: .userInitiated) { () -> (image: CGImage, needsRefresh: Bool)? in
                for file in files {
                    guard let attributes = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
                          let date = attributes.contentModificationDate,
                          let data = try? Data(contentsOf: file), let image = Self.decodePortrait(data, full: full) else { continue }
                    return (image, Date().timeIntervalSince(date) >= 86400)
                }
                return nil
            }.value
            if savedOnly || connection != .online || saved?.needsRefresh == false { return saved?.image }
            let lane = portraitLane
            portraitLane = (portraitLane + 1) % portraitLanes.count
            let previous = portraitLanes[lane]
            let remote = Task<CGImage?, Never> {
                _ = await previous?.value
                for (identity, file) in zip(identities, files) {
                    guard accountID == account, connection == .online else { return nil }
                    if let image = await fetchPortrait(identity, full: full, account: account, file: file) {
                        if accountID == account { portraits.setObject(CachedPortrait(image), forKey: key as NSString) }
                        return image
                    }
                }
                return nil
            }
            portraitLanes[lane] = remote
            if let saved { return saved.image }
            return await remote.value
        }
        portraitRequests[requestKey] = request
        let image = await request.value
        portraitRequests[requestKey] = nil
        guard accountID == account else { return nil }
        if image != nil || (!savedOnly && connection == .online) { portraits.setObject(CachedPortrait(image), forKey: key as NSString) }
        return image
    }

    private func portraitFiles(_ identities: [String], account: String, full: Bool) -> [URL] {
        let folder = root.appending(path: account).appending(path: "portraits")
        return identities.map { folder.appending(path: WhatsAppPortrait.fileName(identity: $0, full: full)) }
    }

    struct SavedPortrait: Sendable {
        let identity: String
        let bytes: Data
        let modified: Date
    }

    func savedPortrait(for jid: String, full: Bool) async -> SavedPortrait? {
        guard isAccessAllowed, let account = accountID, connection != .revoked else { return nil }
        let identities = names.portraitIdentities(for: jid)
        let files = portraitFiles(identities, account: account, full: full)
        return await Task.detached(priority: .utility) {
            for (identity, file) in zip(identities, files) {
                guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      let bytes = try? Data(contentsOf: file), !bytes.isEmpty else { continue }
                return SavedPortrait(identity: identity, bytes: bytes, modified: modified)
            }
            return nil
        }.value
    }

    private func fetchPortrait(_ jid: String, full: Bool, account: String, file: URL) async -> CGImage? {
        guard let data = try? await read(.profilePreview(jid,full: full), account: account),
              let url = WhatsAppModule.profilePreviewURL(data, for: jid) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (bytes, response) = try? await portraitSession.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200, bytes.count <= (full ? 8 : 1) * 1024 * 1024 else { return nil }
        return await Task.detached(priority: .utility) {
            guard let image = Self.decodePortrait(bytes, full: full) else { return nil as CGImage? }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? bytes.write(to: file, options: .atomic)
            return image
        }.value
    }

    nonisolated private static func decodePortrait(_ data: Data, full: Bool) -> CGImage? {
        WhatsAppPortrait.decode(data, full: full)
    }

    func openDirectChat(for jid: String) -> (() -> Void)? {
        let canonical = names.key(jid)
        guard isAccessAllowed,
              let id = accountID,
              canonical.hasSuffix("@s.whatsapp.net") || canonical.hasSuffix("@lid") else { return nil }
        let peer = chats.first(where: { $0.kind == "dm" && names.key($0.jid) == canonical })
            ?? WhatsAppChat(
                jid: canonical,
                name: names.person(canonical, suggested: ""),
                kind: "dm",
                last_message_ts: Date(),
                archived: false,
                unread: false
            )
        guard selected?.id != peer.id else { return nil }
        return { [weak self] in
            guard let self, self.isAccessAllowed, self.accountID == id else { return }
            MacNavigator.shared.section = .mail
            if MessagesInboxController.shared.accountScope == .email {
                MessagesInboxController.shared.accountScope = .all
            }
            self.selected = peer
            MailApplication.shared.start()
            MailApplication.shared.session?.send(.openExternal(.whatsApp(account: id, chat: peer.id)))
        }
    }

    static let shared = MacWhatsAppAccount()
    enum Connection: Equatable { case idle, linking, qr(String), online, offline, revoked, failed }
    @Published private(set) var draftChats: [String: WhatsAppChat] = [:] {
        didSet { if draftChats != oldValue { chatsSubject.send() } }
    }
    @Published private(set) var connection: Connection = .idle {
        didSet {
            guard connection != oldValue else { return }
            chatsSubject.send()
            if connection == .online {
                resumeReactions()
                readChanges.retryWaiting()
            }
        }
    }
    @Published private(set) var chats: [WhatsAppChat] = [] {
        didSet { if chats != oldValue { chatsSubject.send() } }
    }
    @Published private(set) var accountID = UserDefaults.standard.string(forKey: "whatsAppAccount") {
        didSet { if accountID != oldValue { chatsSubject.send() } }
    }
    @Published private(set) var previewBook = WhatsAppPreviewBook() {
        didSet { if previewBook != oldValue { chatsSubject.send() } }
    }
    @Published private(set) var moreChats = false
    @Published private(set) var unreadChats: [WhatsAppChat] = [] {
        didSet { if unreadChats != oldValue { chatsSubject.send() } }
    }
    @Published private(set) var moreUnreadChats = false

    struct SearchDestination: Equatable {
        let account, chat, message: String
    }
    @Published var searchDestination: SearchDestination?
    @Published var pendingPrivateReply: (chatJID: String, context: WhatsAppPrivateReplyContext)?

    @Published private(set) var listLimit = 50
    private(set) var listing = MessagingRelayListing()
    let activity = MacWhatsAppActivity()
    @Published var selected: WhatsAppChat? {
        didSet { if oldValue?.id != selected?.id { activity.clear() } }
    }
    @Published private(set) var refreshID = 0
    @Published private(set) var readRevision = 0
    @Published private(set) var readFailed = false
    private var process: Process?
    private var syncSessionID = UUID()
    private var warningWriter: WhatsAppWarningBatchWriter?
    private var helperRecovery = WhatsAppHelperRecovery()
    @Published private(set) var sendingThreads: Set<String> = []
    private var termination: NSObjectProtocol?
    @Published private(set) var names = WhatsAppNames() {
        didSet { if names != oldValue { chatsSubject.send() } }
    }
    private let chatsSubject = PassthroughSubject<Void, Never>()
    private let readChanges = WhatsAppReadChanges(file: AppSupport.directory.appending(path: "pending-whatsapp-reads.json"),
                                                  journal: { PlaybackDiagnostics.shared.log("💬 read", $0) })
    private var accessObservation: AnyCancellable?
    private var isAccessAllowed: Bool { FeatureAccessStore.shared.whatsAppAvailable }
    private var mediaLoads: [String: Task<URL, Error>] = [:]
    private var mediaLanes: [Task<URL, Error>?] = [nil, nil]
    private var nextMediaLane = 0
    private var directoryTask: (account: String, task: Task<(names: WhatsAppNames, complete: Bool), Never>)?
    private var previewTask: Task<Void, Never>?
    private var directoryComplete = false
    private var checkedIdentities = Set<String>()
    private var lastContactRead = Date.distantPast
    @Published private(set) var recovery = WhatsAppRecovery()
    private static let outboxKey = "whatsAppOutbox.v1"
    @Published private(set) var outbox: WhatsAppOutbox = {
        guard let data = UserDefaults.standard.data(forKey: outboxKey),
              var decoded = try? JSONDecoder().decode(WhatsAppOutbox.self, from: data) else {
            return WhatsAppOutbox()
        }
        decoded.markInterruptedAsUnconfirmed()
        return decoded
    }() {
        didSet { if outbox.items != oldValue.items { chatsSubject.send() } }
    }
    private let outboxQueue = WhatsAppOutboxQueue()
    private var lastCheckpoint: String?
    @Published private(set) var desktopAccessNeeded = false
    private var desktopFolder: URL?

    func chooseDesktopHistoryFolder() {
        guard isAccessAllowed else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Group Containers/group.net.whatsapp.WhatsApp.shared")
        panel.prompt = "Allow import"
        panel.message = "Choose the WhatsApp Desktop folder containing ChatStorage.sqlite."
        panel.begin { result in
            guard result == .OK, let folder = panel.url, let id = self.accountID,
                  FileManager.default.fileExists(atPath: folder.appending(path: "ChatStorage.sqlite").decodedPathWithoutTrailingSlashes),
                  let bookmark = (try? folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil))
                    ?? (try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)) else { return }
            UserDefaults.standard.set(bookmark,forKey: "whatsAppDesktopFolder")
            let old = self.process
            self.stop()
            Task {
                if let old { await Task.detached { old.waitUntilExit() }.value }
                guard self.process == nil, self.accountID == id else { return }
                self.launch(id: id, pairing: false)
            }
        }
    }

    private func addDesktopImportEnvironment(id: String, to env: inout [String:String]) {
        env["BANANA_AUTO_HISTORY"] = "1"
        env["BANANA_ARCHIVE_PATH"] = root.appending(path: id).decodedPathWithoutTrailingSlashes
        var stale = false
        if let bookmark = UserDefaults.standard.data(forKey: "whatsAppDesktopFolder"),
           let folder = (try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope,.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale))
               ?? (try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)) {
            if folder.startAccessingSecurityScopedResource() { desktopFolder = folder }
            env["BANANA_DESKTOP_PATH"] = folder.decodedPathWithoutTrailingSlashes
        }
    }

    private var activeConnector: (account: String, module: WhatsAppModule)?
    private let root = URL.applicationSupportDirectory.appending(path: "WhatsApp")

    private init() {
        if let accountID, let data = UserDefaults.standard.data(forKey: "whatsAppDraftChats:" + accountID) {
            draftChats = (try? JSONDecoder().decode([String: WhatsAppChat].self, from: data)) ?? [:]
        }
        termination = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        accessObservation = FeatureAccessStore.shared.$whatsAppAvailable
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] allowed in
                self?.handleFeatureAccessChanged(allowed)
            }
        readChanges.onRefused = { [weak self] _ in self?.chatsSubject.send() }
        readChanges.start { [weak self] change in
            guard let self else { throw WhatsAppReadDelivery.waiting("Banana closed before WhatsApp answered.") }
            try await deliverRead(change)
        }
    }

    private func handleFeatureAccessChanged(_ allowed: Bool) {
        if allowed {
            resume()
            chatsSubject.send()
        } else {
            stop()
            activity.clear()
            selected = nil
            listing.forget()
            chats = []
            unreadChats = []
            previewBook = WhatsAppPreviewBook()
            moreChats = false
            moreUnreadChats = false
            connection = .idle
            if MessagesInboxController.shared.accountScope == .whatsApp {
                MessagesInboxController.shared.accountScope = .all
            }
            chatsSubject.send()
        }
    }

    private func configure(_ id: String) throws -> WhatsAppModule {
        let store = root.appending(path: id)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let connector = WhatsAppModule(executable: Bundle.main.bundleURL.appending(path: "Contents/Helpers/wacli"),
                                      store: try WhatsAppModule.socketStore(store))
        activeConnector = (id, connector)
        return connector
    }

    var isPairing: Bool {
        guard let activeConnector else { return false }
        return activeConnector.account != accountID
    }

    func resume(recoverIfStopped: Bool = false) {
        guard isAccessAllowed, process == nil, let accountID, !accountID.isEmpty else { return }
        let revoked = UserDefaults.standard.string(forKey: "whatsAppRevoked") == accountID
        if revoked {
            connection = .revoked
            return
        }
        switch connection {
        case .idle: helperRecovery = WhatsAppHelperRecovery()
        case .failed where recoverIfStopped && helperRecovery.canRetry(account: accountID, revoked: revoked): break
        default: return
        }
        launch(id: accountID, pairing: false)
    }

    func connect() {
        guard isAccessAllowed else { return }
        MessagesInboxController.shared.accountScope = .whatsApp
        startConnection()
    }

    func startConnection() {
        guard isAccessAllowed else { return }
        if process != nil && connection != .revoked { return }
        helperRecovery = WhatsAppHelperRecovery()
        if let accountID, connection != .revoked { launch(id: accountID, pairing: false) }
        else { launch(id: UUID().uuidString, pairing: true) }
    }

    func cancelPairing(returnToInbox: Bool = true) {
        stop()
        if let accountID, UserDefaults.standard.string(forKey: "whatsAppRevoked") == accountID { connection = .revoked }
        else { connection = .idle }
        if returnToInbox { MessagesInboxController.shared.accountScope = .all }
    }

    func disconnect() {
        let previousAccount = accountID
        helperRecovery = WhatsAppHelperRecovery()
        stop()
        outboxQueue.cancelAll()
        directoryTask?.task.cancel()
        directoryTask = nil
        mediaLoads.values.forEach { $0.cancel() }
        mediaLoads.removeAll()
        mediaLanes = [nil, nil]
        checkedIdentities.removeAll()
        lastContactRead = .distantPast
        lastCheckpoint = nil
        readFailed = false
        outbox = WhatsAppOutbox()
        saveOutbox()
        UserDefaults.standard.removeObject(forKey: "whatsAppAccount")
        UserDefaults.standard.removeObject(forKey: "whatsAppRevoked")
        if let previousAccount {
            UserDefaults.standard.removeObject(forKey: "whatsAppDraftChats:" + previousAccount)
        }
        accountID = nil
        connection = .idle
        desktopAccessNeeded = false
        selected = nil
        listing.forget()
        chats = []
        unreadChats = []
        moreChats = false
        moreUnreadChats = false
        previewBook = WhatsAppPreviewBook()
        draftChats = [:]
        names = WhatsAppNames()
        recovery = WhatsAppRecovery()
        activity.clear()
        if MessagesInboxController.shared.accountScope == .whatsApp {
            MessagesInboxController.shared.accountScope = .all
        }
        chatsSubject.send()
    }

    private func cancelPreviewHydration() {
        previewTask?.cancel()
        previewTask = nil
    }

    private func stop() {
        cancelPreviewHydration()
        syncSessionID = UUID()
        if let writer = warningWriter {
            warningWriter = nil
            Task { await writer.finish(notifyChanges: false) }
        }
        if let process, process.isRunning { process.terminate() }
        process = nil
        activeConnector = nil
        desktopFolder?.stopAccessingSecurityScopedResource()
        desktopFolder = nil
    }

    private func launch(id: String, pairing: Bool) {
        stop()
        guard isAccessAllowed else { return }
        do {
            let connector = try configure(id)
            let worker = try connector.process(for: pairing ? .pairInApp : .sync)
            let pipe = Pipe()
            if !pairing, var environment = worker.environment {
                addDesktopImportEnvironment(id: id, to: &environment)
                worker.environment = environment
            }
            worker.standardError = pipe
            worker.standardOutput = FileHandle.nullDevice
            try worker.run()
            try? pipe.fileHandleForWriting.close()
            let sessionID = UUID()
            syncSessionID = sessionID
            let sessionWriter = WhatsAppWarningBatchWriter(repair: WhatsAppHistoryRepair(store: root.appending(path: id))) { @MainActor [weak self] in
                guard let self, self.syncSessionID == sessionID, self.accountID == id,
                      self.process != nil, self.connection != .revoked else { return }
                self.refreshID += 1
                self.lastCheckpoint = nil
            }
            warningWriter = sessionWriter
            process = worker
            connection = .linking
            Task {
                var replaced = false
                do {
                    for try await line in pipe.fileHandleForReading.bytes.lines {
                        guard process === worker else { break }
                        guard let event = try? JSONDecoder().decode(WhatsAppSyncEvent.self, from: Data(line.utf8)) else { continue }
                        guard connection != .revoked else { continue }
                        switch event.event {
                        case "desktop_history_permission": desktopAccessNeeded = true
                        case "desktop_history_ready": desktopAccessNeeded = false
                        case "qr_code":
                            if let code = event.data?.code { connection = .qr(code) }
                        case "connected":
                            if !pairing { helperRecovery.connected() }
                            if accountID != id {
                                cancelPreviewHydration()
                                selected = nil
                                listing.forget()
                                chats = []
                                unreadChats = []
                                moreUnreadChats = false
                                previewBook = WhatsAppPreviewBook()
                                listLimit = 50
                                draftChats = [:]
                                names = WhatsAppNames()
                                checkedIdentities.removeAll()
                                lastContactRead = .distantPast
                                lastCheckpoint = nil
                                recovery = WhatsAppRecovery()
                            }
                            accountID = id
                            UserDefaults.standard.set(id, forKey: "whatsAppAccount")
                            connection = pairing ? .linking : .online
                        case "chat_presence":
                            if accountID == id, let chat = selected?.id, let event = WhatsAppChatActivity(event,chat: chat),
                               names.key(event.sender) != names.linkedJID {
                                activity.update(event,name: names.person(event.sender,suggested: ""))
                            }
                        case "warning":
                            if accountID == id {
                                var next = recovery
                                next.observe(event, now: .now)
                                if next != recovery { recovery = next }
                                if let classification = WhatsAppHistoryRepair.classification(for: event) {
                                    await sessionWriter.enqueue(classification)
                                }
                            }
                        case "disconnected", "stream_replaced":
                            if event.event == "stream_replaced" { replaced = true }
                            activity.clear()
                            connection = .offline
                        case "logged_out":
                            activity.clear()
                            connection = .revoked
                            UserDefaults.standard.set(id, forKey: "whatsAppRevoked")
                        default: break
                        }
                    }
                } catch {}
                await sessionWriter.finish(notifyChanges: process === worker && accountID == id && connection != .revoked)
                if warningWriter === sessionWriter { warningWriter = nil }
                if process === worker {
                    await Task.detached { worker.waitUntilExit() }.value
                    guard process === worker else { return }
                    process = nil
                    if pairing && accountID == id && worker.terminationStatus == 0 && connection != .revoked {
                        launch(id: id, pairing: false)
                    } else if connection != .revoked {
                        helperRecovery.stopped(account: id, pairing: pairing, replaced: replaced)
                        connection = .failed
                    }
                }
            }
        } catch {
            helperRecovery.stopped(account: id, pairing: pairing, replaced: false)
            connection = .failed
        }
    }

    struct WhatsAppRejectedError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func saveOutbox() {
        if outbox.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.outboxKey)
        } else if let data = try? JSONEncoder().encode(outbox) {
            UserDefaults.standard.set(data, forKey: Self.outboxKey)
        }
    }

    private func removeStagedAttachment(at path: String?) {
        guard let path else { return }
        let outboxRoot = FileManager.default.temporaryDirectory.appending(path: "whatsapp-outbox", directoryHint: .isDirectory).standardizedFileURL.decodedPathWithoutTrailingSlashes
        let url = URL(filePath: path).standardizedFileURL
        guard url.decodedPathWithoutTrailingSlashes.hasPrefix(outboxRoot + "/") else { return }
        try? FileManager.default.removeItem(at: url)
        let parent = url.deletingLastPathComponent()
        if parent.decodedPathWithoutTrailingSlashes != outboxRoot {
            try? FileManager.default.removeItem(at: parent)
        }
    }

    func pendingMessages(in chatJID: String, account: String) -> [WhatsAppPendingMessage] {
        outbox.items(in: chatJID, account: account, names: names)
    }

    @discardableResult
    func enqueueSend(
        text: String,
        wireText: String? = nil,
        to chat: WhatsAppChat,
        account: String,
        quoteID: String = "",
        quoteSender: String = "",
        quoteAuthor: String? = nil,
        quoteExcerpt: String? = nil,
        attachmentPath: String? = nil,
        attachmentName: String? = nil,
        mentionJIDs: [String] = [],
        mentions: [WhatsAppMention] = []
    ) -> WhatsAppPendingMessage? {
        guard isAccessAllowed, accountID == account else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard attachmentPath != nil || !trimmed.isEmpty else { return nil }
        let item = WhatsAppPendingMessage(
            account: account,
            chatJID: chat.id,
            text: text,
            wireText: wireText ?? text,
            createdAt: Date(),
            quoteID: quoteID,
            quoteSender: quoteSender,
            quoteAuthor: quoteAuthor,
            quoteExcerpt: quoteExcerpt,
            attachmentPath: attachmentPath,
            attachmentName: attachmentName,
            mentionJIDs: mentionJIDs,
            mentions: mentions,
            status: .sending
        )
        outbox.enqueue(item)
        saveOutbox()

        let canonical = names.key(chat.jid)
        var updatedChats = chats
        if let index = updatedChats.firstIndex(where: { names.key($0.jid) == canonical }) {
            let existing = updatedChats[index]
            updatedChats[index] = WhatsAppChat(
                jid: existing.jid,
                name: existing.name,
                kind: existing.kind,
                last_message_ts: max(existing.last_message_ts, item.createdAt),
                archived: existing.archived,
                unread: existing.unread,
                unread_count: existing.unread_count
            )
            updatedChats.sort { $0.last_message_ts > $1.last_message_ts }
            if updatedChats != chats { chats = updatedChats }
        }
        if draftChats[chat.id] != nil {
            recordDraft(chat, account: account, hasText: false)
        }
        outboxQueue.scheduleSend(account: item.account, chatJID: item.chatJID, names: names) { [weak self] in
            await self?.deliverPending(id: item.id)
        }
        return item
    }

    func retryPending(id: String) {
        guard isAccessAllowed, let item = outbox.items.first(where: { $0.id == id }), item.canRetry else { return }
        outbox.markSending(id: id)
        saveOutbox()
        outboxQueue.scheduleSend(account: item.account, chatJID: item.chatJID, names: names) { [weak self] in
            await self?.deliverPending(id: item.id)
        }
    }

    func dismissPending(id: String) {
        if let item = outbox.items.first(where: { $0.id == id }) {
            removeStagedAttachment(at: item.attachmentPath)
        }
        outbox.remove(id: id)
        saveOutbox()
    }

    func reconcileOutbox(with messages: [WhatsAppText], in chatJID: String, account: String) {
        if outbox.reconcile(with: messages, in: chatJID, account: account, names: names) {
            saveOutbox()
        }
    }

    func reportedWaiting(in chatJID: String, account: String) -> [String] {
        pendingMessages(in: chatJID, account: account).map { ReportedConversation.waiting("message", status: $0.status.rawValue, error: $0.errorMessage) }
            + outbox.reactions(in: chatJID, account: account, names: names).map {
                ReportedConversation.waiting("reaction", status: $0.status.rawValue, error: $0.errorMessage)
            }
    }

    func pendingReaction(to messageID: String, in chatJID: String, account: String) -> WhatsAppPendingReaction? {
        outbox.reaction(to: messageID, in: chatJID, account: account, names: names)
    }

    @discardableResult
    func enqueueReaction(_ emoji: String, to message: WhatsAppText, sender: String, account: String) -> WhatsAppPendingReaction? {
        guard isAccessAllowed, accountID == account, message.canInteract else { return nil }
        let item = outbox.react(emoji, to: message.id, sender: sender, in: message.ChatJID, account: account, names: names)
        saveOutbox()
        outboxQueue.scheduleReaction(id: item.id, account: item.account, chatJID: item.chatJID, names: names) { [weak self] in
            await self?.deliverReaction(id: item.id)
        }
        return item
    }

    func retryReaction(id: String) {
        guard isAccessAllowed, let item = outbox.reactions.first(where: { $0.id == id }), item.account == accountID, item.canRetry else { return }
        outbox.markReactionSending(id: id)
        saveOutbox()
        outboxQueue.scheduleReaction(id: item.id, account: item.account, chatJID: item.chatJID, names: names) { [weak self] in
            await self?.deliverReaction(id: item.id)
        }
    }

    func dismissReaction(id: String) {
        outbox.removeReaction(id: id)
        saveOutbox()
    }

    func reconcileReactions(_ confirmed: [String: [String: String]], in chatJID: String, account: String) {
        guard !outbox.reactions.isEmpty else { return }
        if outbox.reconcileReactions(with: confirmed, in: chatJID, account: account, names: names) {
            saveOutbox()
        }
    }

    private func resumeReactions() {
        guard isAccessAllowed, let accountID else { return }
        outboxQueue.resumeReactions(in: outbox, account: accountID, names: names) { [weak self] item in
            await self?.deliverReaction(id: item.id)
        }
    }

    private func deliverReaction(id: String) async {
        guard let item = outbox.reactions.first(where: { $0.id == id }), item.status == .sending,
              isAccessAllowed, accountID == item.account, !Task.isCancelled else { return }
        guard connection == .online else {
            outbox.markReactionFailed(id: id, message: "WhatsApp is offline")
            saveOutbox()
            return
        }
        do {
            let data = try await read(.react(chat: item.chatJID, message: item.messageID, sender: item.senderJID, emoji: item.emoji),
                                      account: item.account)
            await resolveReceiptIdentity(data, target: item.chatJID, account: item.account)
            guard try WhatsAppInbox.acceptedReaction(data, in: item.chatJID, target: item.messageID, emoji: item.emoji, names: names) else {
                throw WhatsAppInbox.Failure.invalidResponse
            }
            outbox.markReactionSent(id: id)
        } catch let rejected as WhatsAppRejectedError {
            outbox.markReactionFailed(id: id, message: rejected.message)
        } catch {
            outbox.markReactionFailed(id: id, message: "Reaction couldn’t be sent")
        }
        saveOutbox()
    }

    private func deliverPending(id: String) async {
        guard let item = outbox.items.first(where: { $0.id == id }), item.status == .sending else { return }
        guard isAccessAllowed, accountID == item.account else {
            outbox.markUnconfirmed(id: id)
            saveOutbox()
            return
        }
        guard connection == .online else {
            outbox.markFailed(id: id, message: "WhatsApp is offline")
            saveOutbox()
            return
        }
        let action: WhatsAppAction
        if let path = item.attachmentPath {
            action = .attach(chat: item.chatJID, file: URL(filePath: path), caption: item.wireText,
                             quote: item.quoteID, sender: item.quoteSender, mentions: item.mentionJIDs)
        } else if !item.quoteID.isEmpty {
            action = .reply(chat: item.chatJID, message: item.quoteID, sender: item.quoteSender,
                            text: item.wireText, mentions: item.mentionJIDs)
        } else {
            action = .send(item.chatJID, item.wireText, mentions: item.mentionJIDs)
        }
        do {
            let data = try await read(action, account: item.account)
            await resolveReceiptIdentity(data, target: item.chatJID, account: item.account)
            if accountID == item.account, let serverID = action.acknowledgedID(data, in: item.chatJID, names: names) {
                removeStagedAttachment(at: item.attachmentPath)
                outbox.markSent(id: id, serverID: serverID)
            } else {
                outbox.markUnconfirmed(id: id)
            }
            saveOutbox()
            if accountID == item.account { refreshID += 1 }
        } catch let rejected as WhatsAppRejectedError {
            outbox.markFailed(id: id, message: rejected.message)
            saveOutbox()
            if accountID == item.account { refreshID += 1 }
        } catch is WhatsAppFailure {
            outbox.markFailed(id: id, message: "Message couldn’t be sent")
            saveOutbox()
            if accountID == item.account { refreshID += 1 }
        } catch {
            outbox.markUnconfirmed(id: id)
            saveOutbox()
            if accountID == item.account { refreshID += 1 }
        }
    }

    func read(_ action: WhatsAppAction, account: String, background: Bool = false) async throws -> Data {
        guard isAccessAllowed, accountID == account, let activeConnector, activeConnector.account == account else { throw WhatsAppInbox.Failure.invalidResponse }
        let command = try activeConnector.module.process(for: action)
        let repair = WhatsAppHistoryRepair(store: root.appending(path: account))
        let directory = names
        let owner = names.linkedJID
        let priority: TaskPriority
        switch action {
        case _ where background:
            priority = .utility
        case .changes, .archivedChats, .inboxChats, .recentTexts, .contacts, .groups, .linkedAccount, .identities, .profilePreview, .conversations:
            priority = .utility
        default:
            priority = .userInitiated
        }
        return try await Task.detached(priority: priority) {
            let pipe = Pipe()
            command.standardOutput = pipe
            command.standardError = FileHandle.nullDevice
            try command.run()
            let data = (try pipe.fileHandleForReading.readToEnd()) ?? Data()
            command.waitUntilExit()
            guard command.terminationStatus == 0 else {
                if let message = WhatsAppInbox.errorMessage(from: data) {
                    throw WhatsAppRejectedError(message: message)
                }
                throw WhatsAppInbox.Failure.invalidResponse
            }
            switch action {
            case let .context(chat, message, before, after):
                guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      envelope["success"] as? Bool == true, let rows = envelope["data"] as? [[String: Any]] else {
                    throw WhatsAppInbox.Failure.invalidResponse
                }
                let chatMatches: ([String: Any]) -> Bool = { row in
                    (row["ChatJID"] as? String).map { $0 == chat || directory.key($0) == directory.key(chat) } == true
                }
                let matched = rows.filter(chatMatches)
                guard let targetRow = matched.first(where: { $0["MsgID"] as? String == message }) else {
                    throw WhatsAppInbox.Failure.invalidResponse
                }
                let selectedRows = (before == 0 && after == 0) ? [targetRow] : Array(matched.reversed())
                let page = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["messages": selectedRows]])
                return repair.withMessageDetails(repair.applying(to: page, owner: owner), names: directory)
            case .history, .earlier, .recentTexts, .search: return repair.withMessageDetails(repair.applying(to: data, owner: owner), names: directory)
            default: return data
            }
        }.value
    }

    func inlineMedia(_ message: WhatsAppText, account: String, recover: Bool) async throws -> URL {
        guard isAccessAllowed, accountID == account, message.isSticker || message.isPhoto || message.canOpenAttachment else { throw WhatsAppInbox.Failure.invalidResponse }
        if let path = message.BananaMediaFile { return URL(filePath: path) }
        let key = account + ":" + message.ChatJID + ":" + message.id
        if let pending = mediaLoads[key] { return try await pending.value }
        let lane = nextMediaLane
        nextMediaLane = (lane + 1) % mediaLanes.count
        let previous = mediaLanes[lane]
        let task = Task {
            _ = await previous?.result
            return try await fetchMedia(message, account: account, recover: recover)
        }
        mediaLanes[lane] = task
        mediaLoads[key] = task
        defer { mediaLoads[key] = nil }
        return try await task.value
    }

    private func fetchMedia(_ message: WhatsAppText, account: String, recover: Bool) async throws -> URL {
        struct Receipt: Decodable {
            struct File: Decodable { let chat, id, path, media_type: String; let mime_type: String? }
            let success: Bool
            let data: File?
        }
        let data = try await read(.downloadMedia(chat: message.ChatJID, message: message.id, recover: recover), account: account)
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard accountID == account, receipt.success, let file = receipt.data, file.chat == message.ChatJID,
              file.id == message.id, file.media_type == message.MediaType else { throw WhatsAppInbox.Failure.invalidResponse }
        let saved = URL(filePath: file.path), mimeType = file.mime_type
        return await Task.detached(priority: .userInitiated) { WhatsAppMediaFile.linked(saved, mimeType: mimeType) }.value
    }

    func roster(in chat: String, account: String) async -> [String] {
        guard account == accountID else { return [] }
        let repair = WhatsAppHistoryRepair(store: root.appending(path: account))
        let ids = await Task.detached(priority: .utility) { repair.participantIDs(in: chat) }.value
        await resolveNames(Set(ids), account: account)
        return accountID == account ? ids : []
    }

    func recordDraft(_ chat: WhatsAppChat, account: String, hasText: Bool) {
        guard isAccessAllowed, account == accountID, (draftChats[chat.id] != nil) != hasText else { return }
        draftChats[chat.id] = hasText ? chat : nil
        UserDefaults.standard.set(try? JSONEncoder().encode(draftChats), forKey: "whatsAppDraftChats:" + account)
    }

    func send(_ text: String, to jid: String, account: String) async {
        let key = account + ":" + jid
        let reply = WhatsAppReply(account: account, jid: jid)
        guard isAccessAllowed, connection == .online, accountID == account, !sendingThreads.contains(key), reply.begin(.send) else { return }
        sendingThreads.insert(key)
        defer { sendingThreads.remove(key) }
        do {
            let data = try await read(.send(jid, text), account: account)
            await resolveReceiptIdentity(data, target: jid, account: account)
            guard accountID == account, try WhatsAppInbox.accepted(data, in: jid, names: names) else {
                if accountID == account { refreshID += 1 }
                return
            }
            if reply.accepted(text: text), let chat = draftChats[jid] {
                recordDraft(chat, account: account, hasText: false)
            }
            refreshID += 1
        } catch {
            if accountID == account { refreshID += 1 }
            return
        }
    }

    func sendNewMessage(_ text: String, to jid: String, account: String) async throws -> String {
        guard isAccessAllowed else {
            throw WhatsAppRelayHostError.actionFailed("WhatsApp is unavailable for this account.")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WhatsAppFailure.emptyReply }
        guard accountID == account, connection == .online else {
            throw WhatsAppRelayHostError.actionFailed("WhatsApp is offline on this Mac.")
        }
        let key = account + ":" + jid
        guard !sendingThreads.contains(key) else {
            throw WhatsAppRelayHostError.actionFailed("A message is already sending to this conversation.")
        }
        sendingThreads.insert(key)
        defer { sendingThreads.remove(key) }
        let data = try await read(.send(jid, text), account: account)
        await resolveReceiptIdentity(data, target: jid, account: account)
        guard accountID == account,
              let resolvedJID = try WhatsAppInbox.acceptedChat(data, in: jid, names: names) else {
            throw WhatsAppRelayHostError.actionFailed("WhatsApp did not confirm sending this message.")
        }
        await refresh(account: account, force: true)
        refreshID += 1
        let canonical = names.key(resolvedJID)
        return chats.first(where: { names.key($0.jid) == canonical })?.jid ?? canonical
    }

    func perform(_ action: WhatsAppAction, in chat: String, account: String) async -> Bool {
        let key = account + ":" + chat
        let pending = WhatsAppReply(account: account, jid: chat)
        guard isAccessAllowed, connection == .online, accountID == account, !sendingThreads.contains(key), pending.begin(action.confirmationKind) else { return false }
        sendingThreads.insert(key)
        defer { sendingThreads.remove(key) }
        do {
            let data = try await read(action, account: account)
            let destination: String
            if case let .forward(_, _, to) = action { destination = to } else { destination = chat }
            await resolveReceiptIdentity(data, target: destination, account: account)
            guard accountID == account, action.acknowledged(data, in: destination, names: names) else {
                if accountID == account { refreshID += 1 }
                return false
            }
            pending.clearPending()
            refreshID += 1
            return true
        } catch {
            if accountID == account { refreshID += 1 }
            return false
        }
    }

    func resolveNames(_ ids: Set<String>, account: String) async {
        if WhatsAppNames.directoryIsDue(read: lastContactRead, complete: directoryComplete, now: Date()) {
            let task: Task<(names: WhatsAppNames, complete: Bool), Never>
            if let pending = directoryTask, pending.account == account {
                task = pending.task
            } else {
                let snapshot = names
                let store = root.appending(path: account)
                task = Task {
                    let data = try? await read(.contacts, account: account)
                    let groups = try? await read(.groups, account: account)
                    let linked = try? await read(.linkedAccount, account: account)
                    return await Task.detached(priority: .utility) {
                        var directory = snapshot
                        if let data { try? directory.replaceContacts(data) }
                        if let groups { try? directory.replaceGroups(groups) }
                        if let linked { try? directory.setLinkedAccount(linked) }
                        directory.replaceStored(WhatsAppSessionContacts.directory(store: store, owner: directory.linkedJID))
                        return (directory, data != nil && groups != nil)
                    }.value
                }
                directoryTask = (account, task)
            }
            let result = await task.value
            guard accountID == account else { return }
            if directoryTask?.account == account {
                directoryTask = nil
                if result.names != names { names = result.names }
                checkedIdentities.removeAll()
                directoryComplete = result.complete
                lastContactRead = Date()
            }
        }
        let missing = Array(ids.subtracting(checkedIdentities).filter { $0.hasSuffix("@lid") || $0.hasSuffix("@s.whatsapp.net") })
        for offset in stride(from: 0, to: missing.count, by: 128) {
            let batch = Array(missing[offset..<min(offset + 128, missing.count)])
            await refreshIdentities(batch, account: account)
        }
    }

    private func refreshIdentities(_ ids: [String], account: String) async {
        let data = try? await read(.identities(ids), account: account)
        guard accountID == account else { return }
        var updated = names
        let aliases = data.flatMap { try? updated.mergePairs($0) } ?? []
        if updated != names { names = updated }
        let identities = Set(ids).union(aliases)
        let owner = names.linkedJID
        let database = root.appending(path: account).appending(path: "session.db")
        let profiles = await Task.detached(priority: .utility) {
            WhatsAppSessionContacts.read(database: database, owner: owner, identities: identities)
        }.value
        guard accountID == account else { return }
        updated = names
        updated.mergeProfiles(profiles)
        if updated != names { names = updated }
        if data != nil { checkedIdentities.formUnion(ids) }
    }

    func resolveReceiptIdentity(_ data: Data, target: String, account: String) async {
        guard accountID == account,
              let returned = WhatsAppInbox.receiptDestination(data),
              returned != target,
              names.key(returned) != names.key(target) else { return }
        let candidates = Array(Set([WhatsAppNames.userIdentity(returned), WhatsAppNames.userIdentity(target)]).filter {
            $0.hasSuffix("@lid") || $0.hasSuffix("@s.whatsapp.net")
        })
        guard !candidates.isEmpty else { return }
        await refreshIdentities(candidates, account: account)
    }

    func changeChat(_ chat: String, action: WhatsAppAction.ChatChange, account: String) async throws {
        let data = try await read(.changeChat(chat, action), account: account)
        await resolveReceiptIdentity(data, target: chat, account: account)
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              envelope["success"] as? Bool == true, let receipt = envelope["data"] as? [String: Any],
              receipt["ok"] as? Bool == true,
              let receiptChat = receipt["chat"] as? String,
              receiptChat == chat || names.key(receiptChat) == names.key(chat),
              receipt["action"] as? String == action.rawValue, accountID == account else { throw WhatsAppInbox.Failure.invalidResponse }
        readRevision += 1
    }

    func markRead(chat: String, through message: String?, account: String) async -> WhatsAppReadReport {
        let report = await WhatsAppRead.perform(chat: chat, names: names, receipts: { [self] in
            let data = try await read(.readReceipts(chat: chat, through: message), account: account)
            await resolveReceiptIdentity(data, target: chat, account: account)
            guard accountID == account else { throw WhatsAppInbox.Failure.invalidResponse }
            return data
        }, chatState: { [self] in
            if let message {
                try await markChatStateRead(chat: chat, through: message, account: account)
            } else {
                try await changeChat(chat, action: .read, account: account)
            }
        })
        PlaybackDiagnostics.shared.log("💬 read", report.journal)
        if report.reachedWhatsApp, accountID == account { readRevision += 1 }
        return report
    }

    private func markChatStateRead(chat: String, through message: String, account: String) async throws {
        let data = try await read(.markRead(chat: chat, through: message), account: account)
        await resolveReceiptIdentity(data, target: chat, account: account)
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = envelope["data"] as? [String: Any], envelope["success"] as? Bool == true,
              result["ok"] as? Bool == true, result["action"] as? String == "mark-read",
              let receiptChat = result["chat"] as? String,
              receiptChat == chat || names.key(receiptChat) == names.key(chat),
              accountID == account else { throw WhatsAppInbox.Failure.invalidResponse }
    }

    func unreadDivider(for chat: WhatsAppChat) -> WhatsAppInbox.UnreadDivider? {
        guard let accountID else { return nil }
        return WhatsAppInbox.UnreadDivider(chat: chat, shownRead: readChanges.shownRead(account: accountID, chat: chat.id, lastMessage: chat.last_message_ts))
    }

    func shownRead(for chat: WhatsAppChat, account: String) -> Bool? {
        readChanges.shownRead(account: account, chat: chat.id, lastMessage: chat.last_message_ts)
    }

    @discardableResult
    func recordRead(chat: String, through message: String?, account: String, read isRead: Bool = true) -> UUID? {
        guard isAccessAllowed, accountID == account,
              let id = try? readChanges.record(WhatsAppReadChange(account: account, chat: chat, through: message, read: isRead)) else { return nil }
        chatsSubject.send()
        return id
    }

    func applyRead(chat: String, through message: String?, account: String, read isRead: Bool) async throws {
        guard let id = recordRead(chat: chat, through: message, account: account, read: isRead) else { throw WhatsAppInbox.Failure.invalidResponse }
        if case .refused(let reason) = await readChanges.settle(id) { throw WhatsAppRejectedError(message: reason) }
    }

    private func deliverRead(_ change: WhatsAppReadChange) async throws {
        guard isAccessAllowed else { throw WhatsAppReadDelivery.waiting("WhatsApp is turned off on this Mac.") }
        guard let accountID, accountID == change.account else { throw WhatsAppReadDelivery.refused("The linked WhatsApp account changed.") }
        guard connection == .online, activeConnector?.account == accountID else { throw WhatsAppReadDelivery.waiting("WhatsApp is offline.") }
        if change.read {
            let report = await markRead(chat: change.chat, through: change.through, account: accountID)
            guard report.reachedWhatsApp else {
                let reason = WhatsAppReadReport.withoutIdentities(report.failure)
                throw connection == .online ? WhatsAppReadDelivery.refused(reason) : WhatsAppReadDelivery.waiting(reason)
            }
        } else {
            do { try await changeChat(change.chat, action: .unread, account: accountID) } catch {
                let reason = WhatsAppReadReport.withoutIdentities(error.localizedDescription)
                throw connection == .online ? WhatsAppReadDelivery.refused(reason) : WhatsAppReadDelivery.waiting(reason)
            }
        }
    }

    func reconcileRecovery(_ records: [WhatsAppText]) {
        if !recovery.notices.isEmpty {
            var next = recovery
            next.reconcile(records, names: names)
            if recovery != next { recovery = next }
        }
    }

    func rememberHistory(_ records: [WhatsAppText]) {
        reconcileRecovery(records)
        var directory = names
        directory.rememberSenders(records, history: true)
        if directory != names { names = directory }
    }

    func refresh(account: String, force: Bool = false, unreadOnly: Bool = false) async {
        guard isAccessAllowed else { return }
        do {
            struct Journal: Decodable {
                struct Page: Decodable { let next_checkpoint: String; let changes: [Change]? }
                struct Change: Decodable {}
                let data: Page
            }
            let checkpoint = readFailed ? nil : lastCheckpoint
            let changes = try await read(.changes(checkpoint: checkpoint), account: account)
            let page = try JSONDecoder().decode(Journal.self, from: changes).data
            guard accountID == account, !Task.isCancelled else { return }
            let limit = listLimit
            var unread: [WhatsAppChat] = []
            var moreUnread = false
            if unreadOnly {
                let data = try await read(.inboxChats(limit + 1, unreadOnly: true), account: account)
                (unread, moreUnread) = try WhatsAppInbox.chatPage(data, limit: limit)
            }
            guard accountID == account, !Task.isCancelled else { return }
            let chatData = try await read(.inboxChats(limit + 1), account: account)
            let (updated, hasMore) = try WhatsAppInbox.chatPage(chatData, limit: limit)
            guard accountID == account, !Task.isCancelled else { return }
            let pagingChanged = moreChats != hasMore || moreUnreadChats != moreUnread
            let firstRead = listing.readFor != account
            listing.read(account)
            if moreChats != hasMore { moreChats = hasMore }
            if moreUnreadChats != moreUnread { moreUnreadChats = moreUnread }
            if updated != chats { chats = updated }
            else if pagingChanged || firstRead { chatsSubject.send() }
            if force || checkpoint == nil || !(page.changes ?? []).isEmpty || readFailed {
                let recentData = try await read(.recentTexts(Self.recentPage), account: account)
                let records = try WhatsAppInbox.records(recentData)
                let ids = WhatsAppInbox.identities(records).union(updated.map(\.jid)).union(unread.map(\.jid))
                await resolveNames(ids, account: account)
                guard accountID == account, !Task.isCancelled else { return }
                var directory = names
                directory.rememberSenders(records)
                if names != directory { names = directory }
                reconcileRecovery(records)
                var book = previewBook
                book.absorb(recent: records, complete: records.count < Self.recentPage, chats: updated + unread, names: names)
                var groupedByChat: [String: [WhatsAppText]] = [:]
                for row in records where !row.DeletedForMe {
                    groupedByChat[names.key(row.ChatJID), default: []].append(row)
                }
                var reconciled = false
                for (canonicalChat, chatRecords) in groupedByChat where !outbox.items(in: canonicalChat, account: account, names: names).isEmpty {
                    let normalized = WhatsAppInbox.timeline(records: chatRecords, cursor: nil, in: canonicalChat, names: names).messages
                    if outbox.reconcile(with: normalized, in: canonicalChat, account: account, names: names) {
                        reconciled = true
                    }
                }
                if reconciled { saveOutbox() }
                if book != previewBook { previewBook = book }
                refreshID += 1
            }
            if unreadChats != unread { unreadChats = unread }
            lastCheckpoint = page.next_checkpoint
            readFailed = false
            await resolvePreviews(updated + unread, account: account)
        } catch {
            if accountID == account && !Task.isCancelled { readFailed = true }
        }
    }

    static let recentPage = 100

    func resolvePreviews(_ chats: [WhatsAppChat], account: String) async {
        let directory = names
        let snapshot = previewBook
        guard accountID == account, !snapshot.unresolved(chats, names: directory).isEmpty else { return }
        cancelPreviewHydration()
        let task = Task { [weak self] in
            await snapshot.histories(chats, names: directory) { [weak self] chat in
                guard let self else { throw CancellationError() }
                return try WhatsAppInbox.records(await self.read(.history(chat.jid), account: account, background: true))
            } onBatch: { @MainActor [weak self] batch in
                guard let self, self.accountID == account, !Task.isCancelled else { return }
                var book = self.previewBook
                book.absorb(batch, names: directory)
                if book != self.previewBook { self.previewBook = book }
            }
        }
        previewTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if previewTask == task { previewTask = nil }
    }

    func preview(for chat: WhatsAppChat) -> WhatsAppChatPreview? {
        WhatsAppChatPreview.latest(previewBook.preview(for: chat, names: names),
                                   pending: outbox.items(in: chat.jid, account: accountID ?? "", names: names))
    }
}
@MainActor final class MacWhatsAppActivity: ObservableObject {
    @Published private(set) var labels = [String: String]()
    private var expires = [String: Task<Void, Never>]()

    func update(_ event: WhatsAppChatActivity, name: String) {
        expires.removeValue(forKey: event.sender)?.cancel()
        if event.paused { labels.removeValue(forKey: event.sender); return }
        let label = name + (event.recording ? " is recording…" : " is typing…")
        if labels[event.sender] != label { labels[event.sender] = label }
        expires[event.sender] = Task {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            labels.removeValue(forKey: event.sender)
            expires.removeValue(forKey: event.sender)
        }
    }

    func clear() {
        for task in expires.values { task.cancel() }
        expires.removeAll()
        if !labels.isEmpty { labels.removeAll() }
    }
}

extension MacWhatsAppAccount: MessagesChatFeed {
    var isLinked: Bool { isAccessAllowed && accountID != nil && connection != .revoked }
    var ownerAccount: String? { accountID }
    var supportsUnarchive: Bool { true }
    var hasMoreChats: Bool { moreChats }
    var hasMoreUnreadChats: Bool { moreUnreadChats }

    func requestMoreChats(limit: Int, unreadOnly: Bool) {
        if limit > listLimit { listLimit = limit }
    }

    var chatSummaries: [MessagesChatSummary] {
        guard isAccessAllowed else { return [] }
        return chats.map { readChanges.applying(to: summary(for: $0, isDraft: draftChats[$0.jid] != nil), account: accountID) }
    }

    var unreadChatSummaries: [MessagesChatSummary]? {
        guard isAccessAllowed, !unreadChats.isEmpty else { return nil }
        return unreadChats.map { readChanges.applying(to: summary(for: $0, isDraft: draftChats[$0.jid] != nil), account: accountID) }
    }

    var draftChatSummaries: [MessagesChatSummary] {
        guard isAccessAllowed else { return [] }
        return draftChats.values.map { summary(for: $0, isDraft: true) }
    }

    var chatsChanged: AnyPublisher<Void, Never> {
        chatsSubject.eraseToAnyPublisher()
    }

    func setArchived(_ archived: Bool, chatJID: String) async throws {
        guard isAccessAllowed, let account = accountID else { throw WhatsAppInbox.Failure.invalidResponse }
        try await changeChat(chatJID, action: archived ? .archive : .unarchive, account: account)
        await refresh(account: account)
    }

    func setRead(_ isRead: Bool, chatJID: String) async throws {
        guard isAccessAllowed, let account = accountID else { throw WhatsAppInbox.Failure.invalidResponse }
        try await applyRead(chat: chatJID, through: nil, account: account, read: isRead)
        await refresh(account: account)
    }

    func archivedChats(matching query: String, limit: Int, account: String) async throws -> [WhatsAppChat] {
        let data = try await read(.archivedChats(query, limit: min(limit, 100)), account: account)
        guard accountID == account, !Task.isCancelled else { return [] }
        return try WhatsAppInbox.chats(data, includingArchived: true)
    }

    func searchChats(query: String, limit: Int) async -> [MessagesChatSummary] {
        guard isAccessAllowed, let account = accountID else { return [] }
        let archived = (try? await archivedChats(matching: query, limit: limit, account: account)) ?? []
        guard accountID == account, !Task.isCancelled else { return [] }
        var result = archived.map { summary(for: $0, isDraft: false) }
        do {
            let data = try await read(.search(query, limit: min(limit, 100), cursor: nil), account: account)
            guard accountID == account, !Task.isCancelled else { return [] }
            let records = try WhatsAppInbox.records(data)
            let chatsByJID = Dictionary(chats.map { ($0.jid, $0) }, uniquingKeysWith: { first, _ in first })
            var seen = Set(archived.map(\.jid))
            for record in records where seen.insert(record.ChatJID).inserted {
                if let chat = chatsByJID[record.ChatJID] {
                    result.append(summary(for: chat, isDraft: draftChats[chat.jid] != nil))
                } else {
                    let rawName = record.ChatName ?? ""
                    result.append(MessagesChatSummary(
                        jid: record.ChatJID,
                        title: rawName.isEmpty ? names.person(record.ChatJID, suggested: "") : rawName,
                        preview: record.body,
                        lastDate: record.Timestamp ?? Date(),
                        isUnread: false,
                        isArchived: false,
                        isGroup: record.ChatJID.hasSuffix("@g.us"),
                        isDraft: false
                    ))
                }
            }
            return result
        } catch {
            return accountID == account ? result : []
        }
    }

    private func summary(for chat: WhatsAppChat, isDraft: Bool) -> MessagesChatSummary {
        let shown = preview(for: chat)
        return MessagesChatSummary(
            jid: chat.jid,
            title: names.title(chat),
            preview: shown?.text ?? "",
            lastDate: shown?.date ?? chat.last_message_ts,
            isUnread: chat.unread,
            isArchived: chat.archived,
            isGroup: chat.kind == "group",
            isDraft: isDraft,
            unreadCount: chat.unread_count
        )
    }
}
#endif

#if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import Combine
import CryptoKit
import Foundation

enum MobileWhatsAppRelayError: LocalizedError {
    case unavailable
    case macOffline(String)
    case actionFailed(String)
    case unconfirmed

    var errorDescription: String? {
        switch self {
        case .unavailable: "WhatsApp is unavailable. Check the sync Mac in Settings."
        case .macOffline(let message): message
        case .actionFailed(let message): message
        case .unconfirmed: "Delivery unconfirmed. Check the conversation before sending again."
        }
    }
}

enum MobileWhatsAppDelivery {
    case sent(serverID: String?, localCopySaved: Bool = true)
    case queued(actionID: String)
}

@MainActor
final class MobileWhatsAppRelayClient: ObservableObject, MessagingRelaySyncSource {
    static let shared = MobileWhatsAppRelayClient()

    @Published private(set) var state: MessagingRelayState?
    private var cache = MessagingRelayThreadCache()
    @Published private(set) var actions: [String: MessagingRelayAction] = [:]
    @Published private(set) var threadRevisions: [String: Int] = [:]
    @Published private(set) var names = WhatsAppNames()
    @Published private(set) var macReachable = false
    @Published private(set) var needsSyncKey = false
    @Published private(set) var syncIssue: WhatsAppRelayIssue?
    @Published private(set) var historyPaused = false
    @Published private(set) var connectionFailed = false
    private(set) var lastError: String?
    private var latestStateMS: Int64 = 0

    private var reachabilityJournal = ReachabilityJournal()
    private var journaledCensus: WhatsAppSyncJournal.Census?
    private(set) var startedAt: ContinuousClock.Instant?
    private(set) var liveStateAt: ContinuousClock.Instant?
    private var latestLiveStateAt: ContinuousClock.Instant?

    private func relayIssue(for error: Error?) -> WhatsAppRelayIssue? {
        guard let error else { return nil }
        if let issue = WhatsAppRelayIssue.reported(error.localizedDescription) { return issue }
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if let failure = error as? DesktopPeerLink.Failure {
            switch failure {
            case .unavailable, .timeout: return nil
            case .incompatible: return .incompatible
            case .busy: return .busy
            case .invalidMessage, .rejected: return .failed
            }
        }
        #endif
        return .failed
    }

    func setHistoryPaused(_ paused: Bool) {
        if historyPaused != paused { historyPaused = paused }
    }

    private func setReachability(_ reachable: Bool, error: Error? = nil) {
        if ReachabilityJournal.saysNothing(error) { return }
        let issue = reachable ? nil : relayIssue(for: error)
        if syncIssue != issue { syncIssue = issue }
        let failed = !reachable && error != nil
        if connectionFailed != failed { connectionFailed = failed }
        if macReachable != reachable { macReachable = reachable }
        if let line = reachabilityJournal.note(reachable: reachable, reason: error?.localizedDescription, peer: "Mac") {
            PlaybackDiagnostics.shared.log("💬 relay", line)
        }
        lastError = error?.localizedDescription
    }

    private var started = false
    private var wantsStarted = false
    private var accessObservation: AnyCancellable?
    private var isAccessAllowed: Bool { FeatureAccessStore.shared.whatsAppAvailable }
    private var cancellables: Set<AnyCancellable> = []
    private var mediaIndex: [String: String] = [:]
    private var keySyncTask: Task<Bool, Never>?
    private var refreshTask: Task<Void, Never>?
    private var syncedKeyFromMacThisSession = false
    private var retrying = Set<String>()

    private init() {
        accessObservation = FeatureAccessStore.shared.$whatsAppAvailable
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] allowed in
                self?.handleFeatureAccessChanged(allowed)
            }
        if isAccessAllowed {
            loadFromDisk()
            rebuildNames()
        }
    }

    private func handleFeatureAccessChanged(_ allowed: Bool) {
        if allowed {
            loadFromDisk()
            rebuildNames()
            if wantsStarted { start() }
        } else {
            stop()
        }
    }

    func stop() {
        started = false
        cancellables.removeAll()
        keySyncTask?.cancel()
        keySyncTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        state = nil
        latestStateMS = 0
        journaledCensus = nil
        liveStateAt = nil
        latestLiveStateAt = nil
        cache = MessagingRelayThreadCache()
        actions = [:]
        threadRevisions = [:]
        names = WhatsAppNames()
        mediaIndex = [:]
        toppingUp = []
        toppedUp = [:]
        macReachable = false
        needsSyncKey = false
        syncedKeyFromMacThisSession = false
        syncIssue = nil
        setHistoryPaused(false)
        connectionFailed = false
        lastError = nil
    }

    var ownerJID: String? {
        guard isAccessAllowed,
              let owner = state?.ownerJID.trimmingCharacters(in: .whitespacesAndNewlines),
              !owner.isEmpty else {
            return nil
        }
        return owner
    }

    var hasLinkedMac: Bool {
        ownerJID != nil
    }

    var macOnline: Bool {
        isAccessAllowed && macReachable && (state?.macOnline ?? false)
    }

    var isPairedToMac: Bool {
        guard isAccessAllowed else { return false }
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        return DesktopAssistantLink.shared.isPaired
        #else
        return false
        #endif
    }

    var chats: [WhatsAppChat] {
        guard isAccessAllowed else { return [] }
        return (state?.chats ?? []).map(\.whatsAppChat)
    }

    var previews: [String: WhatsAppChatPreview] {
        guard isAccessAllowed else { return [:] }
        var result: [String: WhatsAppChatPreview] = [:]
        for chat in state?.chats ?? [] {
            if let preview = chat.shownPreview { result[names.key(chat.jid)] = preview }
        }
        return result
    }

    var hostName: String? {
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        return DesktopAssistantLink.shared.whatsAppHostName
        #else
        return nil
        #endif
    }

    var recovery: String? {
        guard isAccessAllowed else { return nil }
        if isPairedToMac && !macReachable && !connectionFailed { return nil }
        return WhatsAppRelayIssue.recovery(host: hostName, paired: isPairedToMac, reachable: macReachable,
                                            online: macOnline, issue: syncIssue, historyPaused: historyPaused)
    }

    var statusLabel: String {
        if let recovery { return recovery }
        if macOnline {
            return "Connected via Mac"
        }
        return "Checking Mac…"
    }

    func start() {
        wantsStarted = true
        guard isAccessAllowed, !started else { return }
        started = true
        startedAt = .now
        PlaybackDiagnostics.shared.log("💬 relay", "starting, paired \(isPairedToMac)")

        NotificationCenter.default.publisher(for: AppSettings.whatsAppCloudSyncDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleCloudSettingChange()
            }
            .store(in: &cancellables)

        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        DesktopAssistantLink.shared.start()
        NotificationCenter.default.publisher(for: DesktopAssistantLink.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if DesktopAssistantLink.shared.isPaired {
                    Task { [weak self] in
                        await self?.ensureSyncKeyAndRefresh()
                    }
                } else {
                    self.setReachability(false)
                }
            }
            .store(in: &cancellables)
        #endif

        Task { [weak self] in
            await self?.ensureSyncKeyAndRefresh()
        }
    }

    func threadRevision(for chatJID: String) -> Int {
        guard let ownerJID else { return 0 }
        return threadRevisions[MessagingSyncAdapter.threadRecordID(ownerJID: ownerJID, chatJID: chatJID)] ?? 0
    }

    func syncKeyFromMac() async -> Bool {
        guard isAccessAllowed else { return false }
        if let keySyncTask {
            return await keySyncTask.value
        }
        let task = Task { [weak self] () -> Bool in
            guard let self else { return false }
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            guard DesktopAssistantLink.shared.isPaired else { return false }
            do {
                let rawKey = try await DesktopAssistantLink.shared.fetchWhatsAppSyncKey()
                if MessagingSyncCrypto.shared.importKeyBase64(rawKey, prefer: true) {
                    self.syncedKeyFromMacThisSession = true
                    if self.needsSyncKey { self.needsSyncKey = false }
                    if AppSettings.currentWhatsAppCloudSyncEnabled {
                        SpaceSyncLaunch.replay(types: MessagingSyncAdapter.allTypes)
                    }
                    return true
                }
            } catch {
                self.lastError = error.localizedDescription
                PlaybackDiagnostics.shared.log("💬 relay", "key from Mac failed: \(error.localizedDescription)")
            }
            #endif
            return false
        }
        keySyncTask = task
        let ok = await task.value
        keySyncTask = nil
        return ok
    }

    func ensureSyncKeyAndRefresh() async {
        guard isAccessAllowed else { return }
        if AppSettings.currentWhatsAppCloudSyncEnabled
            && (needsSyncKey || !syncedKeyFromMacThisSession || !MessagingSyncCrypto.shared.hasExistingKey()) {
            _ = await syncKeyFromMac()
        }
        await refreshFromMac()
    }

    func retrySync(chat: String, owner: String) async -> Bool {
        guard ownerJID == owner, isPairedToMac else { return false }
        await ensureSyncKeyAndRefresh()
        guard !Task.isCancelled, ownerJID == owner, isPairedToMac, macReachable else { return false }
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if historyPaused, MobileWhatsApp.shared.isUsingMacHub {
            _ = await MobileWhatsApp.shared.backfill()
            guard !Task.isCancelled, ownerJID == owner, isPairedToMac, macReachable else { return false }
        }
        #endif
        toppedUp[chat] = nil
        return true
    }

    func refreshFromMac() async {
        guard isAccessAllowed else { return }
        if let refreshTask {
            await refreshTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            guard DesktopAssistantLink.shared.isPaired else {
                self.setReachability(false)
                return
            }
            do {
                let remote = try await DesktopAssistantLink.shared.fetchWhatsAppState()
                guard self.isAccessAllowed, !Task.isCancelled else { return }
                self.setReachability(true)
                self.adoptState(remote)
                self.latestLiveStateAt = .now
                if self.liveStateAt == nil { self.liveStateAt = self.latestLiveStateAt }
                if AppSettings.currentWhatsAppCloudSyncEnabled
                    && (self.needsSyncKey || !self.syncedKeyFromMacThisSession || !MessagingSyncCrypto.shared.hasExistingKey()) {
                    _ = await self.syncKeyFromMac()
                }
            } catch {
                self.setReachability(false, error: error)
            }
            #else
            self.setReachability(false)
            #endif
        }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    func chat(_ id: String) throws -> WhatsAppChat {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        if let match = state?.chats.first(where: { $0.jid == id || names.key($0.jid) == names.key(id) }) {
            return match.whatsAppChat
        }
        throw MobileWhatsAppRelayError.unavailable
    }

    func history(_ chatJID: String, limit: Int, anchor: String?, archive: WhatsAppInbox.Timeline? = nil,
                 archiveComplete: Bool = false) async throws -> WhatsAppInbox.Timeline {
        guard let owner = ownerJID else { throw MobileWhatsAppRelayError.unavailable }
        let held = archive?.messages ?? []
        let covered = anchor.map { id in held.contains { $0.id == id } } ?? !held.isEmpty
        if covered, anchor != nil, let archive { return archive }
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if DesktopAssistantLink.shared.isPaired {
            if covered {
                topUp(chatJID, owner: owner, limit: archive?.cursor == nil && !archiveComplete ? limit : Self.topUpLimit)
            } else {
                let asked = ContinuousClock.now
                do {
                    let remote = try await DesktopAssistantLink.shared.fetchWhatsAppHistory(
                        MessagingRelayHistoryRequest(chatJID: chatJID, limit: limit, anchor: anchor)
                    )
                    guard ownerJID == owner, remote.ownerJID == owner, remote.chatJID == chatJID else {
                        throw MobileWhatsAppRelayError.unavailable
                    }
                    setReachability(true)
                    adoptThread(remote, notifyReader: false)
                    PlaybackDiagnostics.shared.log("💬 relay", WhatsAppSyncJournal.thread(
                        messages: remote.messages.count, duration: asked.duration(to: .now), waited: true))
                    return WhatsAppInbox.merged(archive: nil, live: timeline(from: remote), complete: false)
                } catch {
                    if !ReachabilityJournal.saysNothing(error) {
                        PlaybackDiagnostics.shared.log("💬 relay", WhatsAppSyncJournal.threadFailed(duration: asked.duration(to: .now)))
                    }
                    setReachability(false, error: error)
                }
            }
        }
        #endif
        guard ownerJID == owner else { throw MobileWhatsAppRelayError.unavailable }
        let cached = cache.threads(owner: owner)[chatJID]
        if covered || cached != nil {
            return WhatsAppInbox.merged(archive: archive, live: cached.map(timeline(from:)), complete: archiveComplete)
        }
        if hasLinkedMac {
            return WhatsAppInbox.timeline(records: [], cursor: nil, in: chatJID, names: names)
        }
        throw MobileWhatsAppRelayError.unavailable
    }

    private static let topUpLimit = 75
    private var toppingUp = Set<String>()
    private var toppedUp: [String: ContinuousClock.Instant] = [:]

    private func topUp(_ chatJID: String, owner: String, limit: Int) {
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if let last = toppedUp[chatJID], last.duration(to: .now) < .seconds(4) { return }
        guard toppingUp.insert(chatJID).inserted else { return }
        Task { [weak self] in
            let asked = ContinuousClock.now
            var failure: Error?
            var remote: MessagingRelayThread?
            do {
                remote = try await DesktopAssistantLink.shared.fetchWhatsAppHistory(
                    MessagingRelayHistoryRequest(chatJID: chatJID, limit: limit, anchor: nil)
                )
            } catch {
                failure = error
            }
            guard let self else { return }
            self.toppingUp.remove(chatJID)
            self.toppedUp[chatJID] = .now
            guard self.ownerJID == owner else { return }
            guard let remote else {
                self.setReachability(false, error: failure)
                return
            }
            guard remote.ownerJID == owner, remote.chatJID == chatJID else { return }
            self.setReachability(true)
            if self.adoptThread(remote, notifyReader: true) {
                PlaybackDiagnostics.shared.log("💬 relay", WhatsAppSyncJournal.thread(
                    messages: remote.messages.count, duration: asked.duration(to: .now), waited: false))
            }
        }
        #endif
    }

    func archivedChats(matching query: String, limit: Int) async -> [WhatsAppChat] {
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        guard let owner = ownerJID, DesktopAssistantLink.shared.isPaired,
              let response = try? await DesktopAssistantLink.shared.searchWhatsApp(
                MessagingRelaySearchRequest(archivedChatsOnly: true, query: query, limit: limit, cursor: nil)),
              ownerJID == owner, response.ownerJID == owner else { return [] }
        return response.archivedChats?.map(\.whatsAppChat) ?? []
        #else
        return []
        #endif
    }

    struct ArchiveSearch {
        let complete: Bool
        let run: (String?) async throws -> (messages: [WhatsAppText], cursor: String?)
    }

    func search(_ query: String, limit: Int, cursor: String?, archive: ArchiveSearch? = nil) async throws -> (messages: [WhatsAppText], cursor: String?) {
        guard let owner = ownerJID else { return ([], nil) }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var route = WhatsAppArchiveSearch.route(cursor: cursor, archive: archive != nil && !trimmed.isEmpty,
                                                complete: archive?.complete ?? false)
        if case .mac(let position) = route {
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            if DesktopAssistantLink.shared.isPaired {
                do {
                    let response = try await DesktopAssistantLink.shared.searchWhatsApp(
                        MessagingRelaySearchRequest(query: query, limit: limit, cursor: position)
                    )
                    guard ownerJID == owner, response.ownerJID == owner else { return ([], nil) }
                    setReachability(true)
                    let rows = response.messages.map {
                        $0.whatsAppText(localMediaPath: cachedMediaPath(chatJID: $0.chatJID, msgID: $0.msgID))
                    }
                    return (rows, response.nextCursor)
                } catch {
                    setReachability(false, error: error)
                }
            }
            #endif
            if archive != nil, !trimmed.isEmpty {
                guard position == nil else { return ([], nil) }
                route = .archive(nil)
            }
        }
        guard !trimmed.isEmpty, ownerJID == owner else { return ([], nil) }
        if case .archive(let position) = route, let archive {
            let page = try await archive.run(position)
            guard ownerJID == owner else { return ([], nil) }
            return (page.messages, WhatsAppArchiveSearch.cursor(continuing: page.cursor))
        }
        guard case .mac = route else { return ([], nil) }
        let hits = cache.threads(owner: owner).values
            .flatMap(\.messages)
            .filter {
                $0.displayText.localizedCaseInsensitiveContains(trimmed)
                    || $0.text.localizedCaseInsensitiveContains(trimmed)
                    || ($0.mediaCaption?.localizedCaseInsensitiveContains(trimmed) ?? false)
                    || $0.senderName.localizedCaseInsensitiveContains(trimmed)
            }
            .sorted { ($0.timestampMS ?? 0) > ($1.timestampMS ?? 0) }
            .prefix(max(1, limit))
            .map { $0.whatsAppText(localMediaPath: cachedMediaPath(chatJID: $0.chatJID, msgID: $0.msgID)) }
        return (Array(hits), nil)
    }

    private static let mediaDownloadChunkBytes = 1_000_000
    private static let maxDownloadMediaBytes = 100_000_000

    func media(_ row: WhatsAppText, recover: Bool = false) async throws -> URL {
        guard let owner = ownerJID else { throw MobileWhatsAppRelayError.unavailable }
        if !recover, let cached = cachedMediaPath(chatJID: row.ChatJID, msgID: row.id) {
            return openableCachedMedia(URL(filePath: cached), chatJID: row.ChatJID, msgID: row.id, mimeType: row.MimeType)
        }
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        guard DesktopAssistantLink.shared.isPaired else {
            throw MobileWhatsAppRelayError.macOffline("Connect to your Mac to download media.")
        }
        let first = try await DesktopAssistantLink.shared.fetchWhatsAppMedia(
            MessagingRelayMediaRequest(chatJID: row.ChatJID, messageID: row.id, recover: recover,
                                       offset: 0, maxChunkBytes: Self.mediaDownloadChunkBytes)
        )
        guard ownerJID == owner, first.ownerJID == owner else { throw MobileWhatsAppRelayError.unavailable }
        setReachability(true)
        guard let firstChunk = Data(base64Encoded: first.dataBase64), !firstChunk.isEmpty else {
            throw MobileWhatsAppRelayError.actionFailed("Media download returned empty data.")
        }
        if let totalBytes = first.totalBytes, totalBytes > firstChunk.count {
            guard totalBytes <= Self.maxDownloadMediaBytes, (first.offset ?? 0) == 0 else {
                throw MobileWhatsAppRelayError.actionFailed("Media download size is invalid.")
            }
            Self.ensureHubDirectories()
            let tempURL = Self.mediaDirectory.appending(path: "download-\(UUID().uuidString).tmp")
            FileManager.default.createFile(atPath: tempURL.path(percentEncoded: false), contents: nil)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            let handle = try FileHandle(forWritingTo: tempURL)
            do {
                try handle.write(contentsOf: firstChunk)
                var received = firstChunk.count
                while received < totalBytes {
                    let next = try await DesktopAssistantLink.shared.fetchWhatsAppMedia(
                        MessagingRelayMediaRequest(chatJID: row.ChatJID, messageID: row.id, recover: false,
                                                   offset: received, maxChunkBytes: Self.mediaDownloadChunkBytes)
                    )
                    guard ownerJID == owner, next.ownerJID == owner,
                          next.offset == received, next.totalBytes == totalBytes,
                          let bytes = Data(base64Encoded: next.dataBase64), !bytes.isEmpty else {
                        throw MobileWhatsAppRelayError.actionFailed("Media download interrupted.")
                    }
                    try handle.write(contentsOf: bytes)
                    received += bytes.count
                }
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            let saved = try saveCachedMedia(from: tempURL, filename: first.filename, chatJID: row.ChatJID, msgID: row.id)
            return openableCachedMedia(saved, chatJID: row.ChatJID, msgID: row.id, mimeType: first.mimeType)
        }
        let saved = try saveCachedMedia(data: firstChunk, filename: first.filename, chatJID: row.ChatJID, msgID: row.id)
        return openableCachedMedia(saved, chatJID: row.ChatJID, msgID: row.id, mimeType: first.mimeType)
        #else
        throw MobileWhatsAppRelayError.unavailable
        #endif
    }

    @discardableResult
    func perform(
        kind: MessagingRelayAction.Kind,
        chatJID: String,
        text: String? = nil,
        messageID: String? = nil,
        senderJID: String? = nil,
        options: [String]? = nil,
        mentions: [MessagingRelayMention]? = nil,
        media: (file: URL, attachment: MessagingRelayAttachment)? = nil,
        quoteID: String? = nil,
        quoteSenderJID: String? = nil,
        destinationChatJID: String? = nil
    ) async throws -> MobileWhatsAppDelivery {
        guard isAccessAllowed, let owner = ownerJID else {
            throw MobileWhatsAppRelayError.unavailable
        }
        if let media { try await upload(media.file, as: media.attachment, owner: owner) }
        let now = Self.nowMS()
        let action = MessagingRelayAction(
            id: UUID().uuidString,
            ownerJID: owner,
            kind: kind,
            chatJID: chatJID,
            text: text,
            messageID: messageID,
            senderJID: senderJID,
            options: options,
            createdAtMS: now,
            updatedAtMS: now,
            status: .pending,
            error: nil,
            mentions: mentions,
            attachment: media?.attachment,
            quoteID: quoteID,
            quoteSenderJID: quoteSenderJID,
            destinationChatJID: destinationChatJID
        )

        var attemptedSend = false
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if DesktopAssistantLink.shared.isPaired {
            do {
                attemptedSend = kind == .send || kind == .forward
                let receipt = try await DesktopAssistantLink.shared.performWhatsAppAction(action)
                guard receipt.identity == action.identity, receipt.kind == action.kind, receipt.chatJID == chatJID,
                      receipt.deliveryUnconfirmed != true else { throw MobileWhatsAppRelayError.unconfirmed }
                setReachability(true)
                if receipt.status == .done {
                    lastError = nil
                    Task { [weak self] in
                        await self?.refreshFromMac()
                    }
                    return .sent(serverID: receipt.messageID)
                }
                throw MobileWhatsAppRelayError.actionFailed(receipt.error ?? "Action failed on Mac")
            } catch let relayError as MobileWhatsAppRelayError {
                throw relayError
            } catch {
                setReachability(false, error: error)
            }
        }
        #endif

        guard AppSettings.currentWhatsAppCloudSyncEnabled, media == nil else {
            if attemptedSend { throw MobileWhatsAppRelayError.unconfirmed }
            throw MobileWhatsAppRelayError.macOffline("Mac is offline")
        }
        if !MessagingSyncCrypto.shared.hasExistingKey() {
            guard await syncKeyFromMac(), MessagingSyncCrypto.shared.hasExistingKey() else {
                if attemptedSend { throw MobileWhatsAppRelayError.unconfirmed }
                throw MobileWhatsAppRelayError.macOffline("Mac is offline and cloud sync key has not been synced yet.")
            }
        }

        guard owner == ownerJID, AppSettings.currentWhatsAppCloudSyncEnabled else {
            throw MobileWhatsAppRelayError.unconfirmed
        }
        var next = actions
        next[action.id] = action
        do {
            try saveActions(next)
        } catch {
            if attemptedSend { throw MobileWhatsAppRelayError.unconfirmed }
            throw error
        }
        actions = next
        SyncReport.changed(MessagingSyncAdapter.actionType, [MessagingSyncAdapter.actionRecordID(action.id)])
        SpaceSyncLaunch.sync(reason: "whatsapp-action-queued")
        return .queued(actionID: action.id)
    }

    private func upload(_ file: URL, as attachment: MessagingRelayAttachment, owner: String) async throws {
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        guard DesktopAssistantLink.shared.isPaired else { throw MobileWhatsAppRelayError.macOffline("Mac is offline") }
        do {
            try await WhatsAppRelayUploads.send(file: file, attachment: attachment, owner: owner) {
                try await DesktopAssistantLink.shared.uploadWhatsAppMedia($0)
            }
            setReachability(true)
        } catch let failure as WhatsAppRelayUploadFailure {
            throw MobileWhatsAppRelayError.actionFailed(failure.localizedDescription)
        } catch is CancellationError {
            throw CancellationError()
        } catch DesktopPeerLink.Failure.rejected(let reason) {
            setReachability(true)
            throw MobileWhatsAppRelayError.actionFailed(reason == DesktopPeerLink.Failure.incompatible.localizedDescription
                ? "Update Banana on your Mac to send photos and videos." : reason)
        } catch {
            setReachability(false, error: error)
            throw MobileWhatsAppRelayError.macOffline("Mac is offline")
        }
        #else
        throw MobileWhatsAppRelayError.unavailable
        #endif
    }

    func queuedActions(for chatJID: String) -> [MessagingRelayAction] {
        guard isAccessAllowed else { return [] }
        return actions.values
            .filter { $0.ownerJID == ownerJID && $0.chatJID == chatJID && $0.kind == .send && ($0.status == .pending || $0.status == .failed) }
            .sorted { $0.createdAtMS < $1.createdAtMS }
    }

    func cancelAction(id: String) {
        guard isAccessAllowed, actions[id]?.ownerJID == ownerJID, actions.removeValue(forKey: id) != nil else { return }
        saveActionsToDisk()
        SyncReport.deleted(MessagingSyncAdapter.actionType, [MessagingSyncAdapter.actionRecordID(id)])
        SpaceSyncLaunch.sync(reason: "whatsapp-action-cancel")
    }

    func retryAction(id: String) async throws {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        guard let existing = actions[id], existing.ownerJID == ownerJID, existing.status == .failed,
              existing.deliveryUnconfirmed != true, retrying.insert(id).inserted else { return }
        defer { retrying.remove(id) }
        do {
            try await perform(
                kind: existing.kind,
                chatJID: existing.chatJID,
                text: existing.text,
                messageID: existing.messageID,
                senderJID: existing.senderJID,
                options: existing.options,
                mentions: existing.mentions
            )
        } catch MobileWhatsAppRelayError.unconfirmed {
            actions[id] = existing.unconfirmedReceipt
            saveActionsToDisk()
            throw MobileWhatsAppRelayError.unconfirmed
        }
        cancelAction(id: id)
    }

    func syncSnapshotMessagingStates() -> [String: MessagingRelayState] { [:] }

    func syncSnapshotMessagingThreads() -> [String: MessagingRelayThread] { [:] }

    func syncSnapshotMessagingActions() -> [String: MessagingRelayAction] {
        guard isAccessAllowed, AppSettings.currentWhatsAppCloudSyncEnabled else { return [:] }
        var snapshot: [String: MessagingRelayAction] = [:]
        for action in actions.values where action.status == .pending && action.ownerJID == ownerJID {
            snapshot[MessagingSyncAdapter.actionRecordID(action.id)] = action
        }
        return snapshot
    }

    func adoptSyncedMessagingStates(_ incoming: [(id: String, state: MessagingRelayState)]) -> [String: SyncApplied] {
        var result: [String: SyncApplied] = [:]
        let cloudEnabled = isAccessAllowed && AppSettings.currentWhatsAppCloudSyncEnabled
        for (id, synced) in incoming {
            result[id] = .taken
            guard cloudEnabled, MessagingRelayState.cloudCopyApplies(sinceLive: latestLiveStateAt.map { $0.duration(to: .now) }) else { continue }
            if synced.updatedAtMS >= latestStateMS {
                adoptState(synced)
            }
        }
        return result
    }

    func adoptSyncedMessagingThreads(_ incoming: [(id: String, thread: MessagingRelayThread)]) -> [String: SyncApplied] {
        var result: [String: SyncApplied] = [:]
        let cloudEnabled = isAccessAllowed && AppSettings.currentWhatsAppCloudSyncEnabled
        for (id, synced) in incoming {
            result[id] = .taken
            guard cloudEnabled else { continue }
            guard id == MessagingSyncAdapter.threadRecordID(ownerJID: synced.ownerJID, chatJID: synced.chatJID) else { continue }
            adoptThread(synced, notifyReader: true)
        }
        return result
    }

    func adoptSyncedMessagingActions(_ incoming: [(id: String, action: MessagingRelayAction)]) -> [String: SyncApplied] {
        var result: [String: SyncApplied] = [:]
        guard isAccessAllowed else {
            for (id, _) in incoming {
                result[id] = .taken
            }
            return result
        }
        var changed = false
        for (id, synced) in incoming {
            result[id] = .taken
            guard id == MessagingSyncAdapter.actionRecordID(synced.id),
                  actions[synced.id].map({ $0.ownerJID == synced.ownerJID }) ?? true else { continue }
            switch synced.status {
            case .done:
                if actions.removeValue(forKey: synced.id) != nil {
                    changed = true
                }
            case .failed:
                if actions[synced.id] != synced {
                    actions[synced.id] = synced
                    changed = true
                }
            case .pending:
                if actions[synced.id] == nil && AppSettings.currentWhatsAppCloudSyncEnabled {
                    actions[synced.id] = synced
                    changed = true
                }
            }
        }
        if changed {
            saveActionsToDisk()
        }
        return result
    }

    func removeSyncedMessagingRecords(type: String, ids: [String]) {
        guard isAccessAllowed, type == MessagingSyncAdapter.actionType else { return }
        var removed = false
        for recordID in ids {
            let actionID = recordID.hasPrefix("act:") ? String(recordID.dropFirst(4)) : recordID
            if actions.removeValue(forKey: actionID) != nil {
                removed = true
            }
        }
        if removed {
            saveActionsToDisk()
        }
    }

    func noteMissingMessagingSyncKey() {
        guard isAccessAllowed else { return }
        if !needsSyncKey { needsSyncKey = true }
        if isPairedToMac {
            Task { [weak self] in
                _ = await self?.syncKeyFromMac()
            }
        }
    }

    func clearAllLocalData() {
        keySyncTask?.cancel()
        keySyncTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        state = nil
        latestStateMS = 0
        journaledCensus = nil
        liveStateAt = nil
        latestLiveStateAt = nil
        cache = MessagingRelayThreadCache()
        actions = [:]
        threadRevisions = [:]
        names = WhatsAppNames()
        mediaIndex = [:]
        toppingUp = []
        toppedUp = [:]
        macReachable = false
        needsSyncKey = false
        syncedKeyFromMacThisSession = false
        syncIssue = nil
        setHistoryPaused(false)
        connectionFailed = false
        lastError = nil
        try? FileManager.default.removeItem(at: Self.hubDirectory)
        MobileWhatsAppPortraits.shared.clear()
    }

    private func handleCloudSettingChange() {
        guard isAccessAllowed else { return }
        if AppSettings.currentWhatsAppCloudSyncEnabled {
            Task { [weak self] in
                await self?.ensureSyncKeyAndRefresh()
                SpaceSyncLaunch.replay(types: MessagingSyncAdapter.allTypes)
                SpaceSyncLaunch.sync(reason: "whatsapp-cloud-enabled")
            }
        } else {
            let recordIDs = actions.keys.map { MessagingSyncAdapter.actionRecordID($0) }.sorted()
            actions.removeAll()
            saveActionsToDisk()
            if !recordIDs.isEmpty {
                SyncReport.deleted(MessagingSyncAdapter.actionType, recordIDs)
            }
            SpaceSyncLaunch.sync(reason: "whatsapp-cloud-disabled")
        }
    }

    private func adoptState(_ incoming: MessagingRelayState) {
        latestStateMS = incoming.updatedAtMS
        let census = WhatsAppSyncJournal.census(titles: incoming.chats.map { ($0.title, $0.unread) })
        if census != journaledCensus {
            journaledCensus = census
            PlaybackDiagnostics.shared.log("💬 relay", WhatsAppSyncJournal.state(census))
        }
        if let state, state.hasSameContent(as: incoming) { return }
        if state?.ownerJID != incoming.ownerJID || state?.accountID != incoming.accountID { setHistoryPaused(false) }
        state = incoming
        rebuildNames()
        saveStateToDisk(incoming)
    }

    @discardableResult
    private func adoptThread(_ incoming: MessagingRelayThread, notifyReader: Bool) -> Bool {
        guard cache.adopt(incoming) else { return false }
        if notifyReader {
            let key = MessagingSyncAdapter.threadRecordID(ownerJID: incoming.ownerJID, chatJID: incoming.chatJID)
            threadRevisions[key, default: 0] += 1
        }
        saveThreadToDisk(incoming)
        return true
    }

    private func rebuildNames() {
        var rebuilt = WhatsAppNames()
        if let state {
            rebuilt.applyRelayDirectory(
                owner: state.ownerJID,
                names: state.names,
                groups: state.groups,
                aliases: state.aliases
            )
        }
        if names != rebuilt {
            names = rebuilt
        }
    }

    private func timeline(from thread: MessagingRelayThread) -> WhatsAppInbox.Timeline {
        let rows = thread.messages.map {
            $0.whatsAppText(localMediaPath: cachedMediaPath(chatJID: $0.chatJID, msgID: $0.msgID))
        }
        return WhatsAppInbox.timeline(
            records: rows,
            cursor: thread.hasEarlierOnMac ? "mac-earlier" : nil,
            in: thread.chatJID,
            names: names
        )
    }

    private func loadFromDisk() {
        Self.ensureHubDirectories()
        let decoder = JSONDecoder()
        if let data = try? Data(contentsOf: Self.stateURL),
           let loaded = try? decoder.decode(MessagingRelayState.self, from: data) {
            state = loaded
            latestStateMS = loaded.updatedAtMS
        }
        if let data = try? Data(contentsOf: Self.actionsURL),
           let loaded = try? decoder.decode([String: MessagingRelayAction].self, from: data) {
            actions = loaded
            MessagingSyncAdapter.notePendingActions(loaded.values)
        }
        if let data = try? Data(contentsOf: Self.mediaIndexURL),
           let loaded = try? decoder.decode([String: String].self, from: data) {
            mediaIndex = loaded
        }
        if let files = try? FileManager.default.contentsOfDirectory(at: Self.threadsDirectory, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "json" {
                if let data = try? Data(contentsOf: file),
                   let loaded = try? decoder.decode(MessagingRelayThread.self, from: data) {
                    _ = cache.adopt(loaded)
                }
            }
        }
    }

    private func saveStateToDisk(_ state: MessagingRelayState) {
        Self.ensureHubDirectories()
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: Self.stateURL, options: .atomic)
        }
    }

    private func saveThreadToDisk(_ thread: MessagingRelayThread) {
        Self.ensureHubDirectories()
        let filename = MessagingSyncAdapter.threadRecordID(ownerJID: thread.ownerJID, chatJID: thread.chatJID)
            .replacingOccurrences(of: ":", with: "_") + ".json"
        let url = Self.threadsDirectory.appending(path: filename)
        if let data = try? JSONEncoder().encode(thread) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func saveActionsToDisk() {
        try? saveActions(actions)
    }

    private func saveActions(_ snapshot: [String: MessagingRelayAction]) throws {
        Self.ensureHubDirectories()
        try JSONEncoder().encode(snapshot).write(to: Self.actionsURL, options: .atomic)
    }

    private func saveCachedMedia(from tempURL: URL, filename: String, chatJID: String, msgID: String) throws -> URL {
        Self.ensureHubDirectories()
        let ext = URL(filePath: filename).pathExtension
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard let ownerJID else { throw MobileWhatsAppRelayError.unavailable }
        let key = Self.mediaKey(owner: ownerJID, chatJID: chatJID, msgID: msgID)
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let storedName = ext.isEmpty ? digest : "\(digest).\(ext)"
        let url = Self.mediaDirectory.appending(path: storedName)
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: url)
        }
        try FileManager.default.moveItem(at: tempURL, to: url)
        mediaIndex[key] = storedName
        if let indexData = try? JSONEncoder().encode(mediaIndex) {
            try? indexData.write(to: Self.mediaIndexURL, options: .atomic)
        }
        return url
    }

    private func saveCachedMedia(data: Data, filename: String, chatJID: String, msgID: String) throws -> URL {
        Self.ensureHubDirectories()
        let ext = URL(filePath: filename).pathExtension
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard let ownerJID else { throw MobileWhatsAppRelayError.unavailable }
        let key = Self.mediaKey(owner: ownerJID, chatJID: chatJID, msgID: msgID)
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let storedName = ext.isEmpty ? digest : "\(digest).\(ext)"
        let url = Self.mediaDirectory.appending(path: storedName)
        try data.write(to: url, options: .atomic)
        mediaIndex[key] = storedName
        if let indexData = try? JSONEncoder().encode(mediaIndex) {
            try? indexData.write(to: Self.mediaIndexURL, options: .atomic)
        }
        return url
    }

    private func openableCachedMedia(_ url: URL, chatJID: String, msgID: String, mimeType: String?) -> URL {
        guard let ownerJID else { return url }
        let openable = WhatsAppMediaFile.renamed(url, mimeType: mimeType)
        guard openable != url else { return url }
        mediaIndex[Self.mediaKey(owner: ownerJID, chatJID: chatJID, msgID: msgID)] = openable.lastPathComponent
        if let indexData = try? JSONEncoder().encode(mediaIndex) {
            try? indexData.write(to: Self.mediaIndexURL, options: .atomic)
        }
        return openable
    }

    private func cachedMediaPath(chatJID: String, msgID: String) -> String? {
        guard let ownerJID else { return nil }
        let key = Self.mediaKey(owner: ownerJID, chatJID: chatJID, msgID: msgID)
        guard let stored = mediaIndex[key] else { return nil }
        let url = Self.mediaDirectory.appending(path: stored)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        return url.path(percentEncoded: false)
    }

    private static func mediaKey(owner: String, chatJID: String, msgID: String) -> String {
        "\(owner):\(chatJID):\(msgID)"
    }

    private static var hubDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "WhatsAppHub", directoryHint: .isDirectory)
    }

    private static var stateURL: URL { hubDirectory.appending(path: "state.json") }
    private static var actionsURL: URL { hubDirectory.appending(path: "actions.json") }
    private static var mediaIndexURL: URL { hubDirectory.appending(path: "media-index.json") }
    private static var threadsDirectory: URL { hubDirectory.appending(path: "threads", directoryHint: .isDirectory) }
    private static var mediaDirectory: URL { hubDirectory.appending(path: "media", directoryHint: .isDirectory) }

    private static func ensureHubDirectories() {
        for directory in [hubDirectory, threadsDirectory, mediaDirectory] {
            var dir = directory
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            )
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
    }

    private static func nowMS() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1_000).rounded())
    }
}
#endif

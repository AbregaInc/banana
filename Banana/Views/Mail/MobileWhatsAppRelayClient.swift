#if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import Combine
import CryptoKit
import Foundation

enum MobileWhatsAppRelayError: LocalizedError {
    case unavailable
    case macOffline(String)
    case actionFailed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: "Link WhatsApp on your paired Mac to use WhatsApp here."
        case .macOffline(let message): message
        case .actionFailed(let message): message
        }
    }
}

@MainActor
final class MobileWhatsAppRelayClient: ObservableObject, MessagingRelaySyncSource {
    static let shared = MobileWhatsAppRelayClient()

    @Published private(set) var state: MessagingRelayState?
    @Published private(set) var threads: [String: MessagingRelayThread] = [:]
    @Published private(set) var actions: [String: MessagingRelayAction] = [:]
    @Published private(set) var threadRevisions: [String: Int] = [:]
    @Published private(set) var names = WhatsAppNames()
    @Published private(set) var macReachable = false
    @Published private(set) var needsSyncKey = false
    @Published private(set) var lastError: String?

    private var started = false
    private var wantsStarted = false
    private var accessObservation: AnyCancellable?
    private var isAccessAllowed: Bool { FeatureAccessStore.shared.whatsAppAvailable }
    private var cancellables: Set<AnyCancellable> = []
    private var mediaIndex: [String: String] = [:]
    private var keySyncTask: Task<Bool, Never>?
    private var refreshTask: Task<Void, Never>?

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
        threads = [:]
        actions = [:]
        threadRevisions = [:]
        names = WhatsAppNames()
        mediaIndex = [:]
        macReachable = false
        needsSyncKey = false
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

    var previews: [String: String] {
        guard isAccessAllowed else { return [:] }
        var result: [String: String] = [:]
        for chat in state?.chats ?? [] {
            let key = names.key(chat.jid)
            if !chat.preview.isEmpty {
                result[key] = chat.preview
            }
        }
        return result
    }

    var statusLabel: String {
        if macOnline {
            return "Connected via Mac"
        }
        if hasLinkedMac {
            return AppSettings.currentWhatsAppCloudSyncEnabled
                ? "Synced from Mac (Mac offline)"
                : "Mac offline (direct only)"
        }
        if isPairedToMac {
            return "Link WhatsApp on Mac"
        }
        return "Pair Mac in Desktop Link"
    }

    func start() {
        wantsStarted = true
        guard isAccessAllowed, !started else { return }
        started = true
        loadFromDisk()
        rebuildNames()

        NotificationCenter.default.publisher(for: AppSettings.whatsAppCloudSyncDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleCloudSettingChange()
            }
            .store(in: &cancellables)

        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        NotificationCenter.default.publisher(for: DesktopAssistantLink.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if DesktopAssistantLink.shared.isPaired {
                    Task { [weak self] in
                        await self?.ensureSyncKeyAndRefresh()
                    }
                } else {
                    self.macReachable = false
                }
            }
            .store(in: &cancellables)
        #endif

        Task { [weak self] in
            await self?.ensureSyncKeyAndRefresh()
        }
    }

    func threadRevision(for chatJID: String) -> Int {
        threadRevisions[chatJID] ?? 0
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
                if MessagingSyncCrypto.shared.importKeyBase64(rawKey) {
                    self.needsSyncKey = false
                    if AppSettings.currentWhatsAppCloudSyncEnabled {
                        SpaceSyncLaunch.replay(types: MessagingSyncAdapter.allTypes)
                    }
                    return true
                }
            } catch {
                self.lastError = error.localizedDescription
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
        if AppSettings.currentWhatsAppCloudSyncEnabled && (needsSyncKey || !MessagingSyncCrypto.shared.canSeal()) {
            _ = await syncKeyFromMac()
        }
        await refreshFromMac()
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
                self.macReachable = false
                return
            }
            do {
                let remote = try await DesktopAssistantLink.shared.fetchWhatsAppState()
                self.macReachable = true
                self.lastError = nil
                self.adoptState(remote)
                if AppSettings.currentWhatsAppCloudSyncEnabled && (self.needsSyncKey || !MessagingSyncCrypto.shared.canSeal()) {
                    _ = await self.syncKeyFromMac()
                }
            } catch {
                self.macReachable = false
                self.lastError = error.localizedDescription
            }
            #else
            self.macReachable = false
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

    func history(_ chatJID: String, limit: Int, anchor: String?) async throws -> WhatsAppInbox.Timeline {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if DesktopAssistantLink.shared.isPaired {
            do {
                let remote = try await DesktopAssistantLink.shared.fetchWhatsAppHistory(
                    MessagingRelayHistoryRequest(chatJID: chatJID, limit: limit, anchor: anchor)
                )
                macReachable = true
                lastError = nil
                adoptThread(remote)
                return timeline(from: remote)
            } catch {
                macReachable = false
                lastError = error.localizedDescription
            }
        }
        #endif
        if let cached = threads[chatJID] {
            return timeline(from: cached)
        }
        if hasLinkedMac {
            return WhatsAppInbox.timeline(records: [], cursor: nil, in: chatJID, names: names)
        }
        throw MobileWhatsAppRelayError.unavailable
    }

    func search(_ query: String, limit: Int, cursor: String?) async throws -> (messages: [WhatsAppText], cursor: String?) {
        guard isAccessAllowed else { return ([], nil) }
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if DesktopAssistantLink.shared.isPaired {
            do {
                let response = try await DesktopAssistantLink.shared.searchWhatsApp(
                    MessagingRelaySearchRequest(query: query, limit: limit, cursor: cursor)
                )
                macReachable = true
                let rows = response.messages.map {
                    $0.whatsAppText(localMediaPath: cachedMediaPath(chatJID: $0.chatJID, msgID: $0.msgID))
                }
                return (rows, response.nextCursor)
            } catch {
                macReachable = false
                lastError = error.localizedDescription
            }
        }
        #endif

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, hasLinkedMac else { return ([], nil) }
        let hits = threads.values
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

    func media(_ row: WhatsAppText) async throws -> URL {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        if let cached = cachedMediaPath(chatJID: row.ChatJID, msgID: row.id) {
            return URL(fileURLWithPath: cached)
        }
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        guard DesktopAssistantLink.shared.isPaired else {
            throw MobileWhatsAppRelayError.macOffline("Connect to your Mac to download media.")
        }
        let payload = try await DesktopAssistantLink.shared.fetchWhatsAppMedia(
            MessagingRelayMediaRequest(chatJID: row.ChatJID, messageID: row.id, recover: false)
        )
        macReachable = true
        guard let data = Data(base64Encoded: payload.dataBase64), !data.isEmpty else {
            throw MobileWhatsAppRelayError.actionFailed("Media download returned empty data.")
        }
        return try saveCachedMedia(data: data, filename: payload.filename, chatJID: row.ChatJID, msgID: row.id)
        #else
        throw MobileWhatsAppRelayError.unavailable
        #endif
    }

    func perform(
        kind: MessagingRelayAction.Kind,
        chatJID: String,
        text: String? = nil,
        messageID: String? = nil,
        senderJID: String? = nil,
        options: [String]? = nil
    ) async throws {
        guard isAccessAllowed, let owner = ownerJID else {
            throw MobileWhatsAppRelayError.unavailable
        }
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
            error: nil
        )

        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if DesktopAssistantLink.shared.isPaired {
            do {
                let receipt = try await DesktopAssistantLink.shared.performWhatsAppAction(action)
                macReachable = true
                if receipt.status == .done {
                    lastError = nil
                    Task { [weak self] in
                        await self?.refreshFromMac()
                    }
                    return
                }
                throw MobileWhatsAppRelayError.actionFailed(receipt.error ?? "Action failed on Mac")
            } catch let relayError as MobileWhatsAppRelayError {
                throw relayError
            } catch {
                macReachable = false
                lastError = error.localizedDescription
            }
        }
        #endif

        guard AppSettings.currentWhatsAppCloudSyncEnabled else {
            throw MobileWhatsAppRelayError.macOffline("Mac is offline")
        }
        if !MessagingSyncCrypto.shared.canSeal() {
            guard await syncKeyFromMac(), MessagingSyncCrypto.shared.canSeal() else {
                throw MobileWhatsAppRelayError.macOffline("Mac is offline and cloud sync key has not been synced yet.")
            }
        }

        actions[action.id] = action
        saveActionsToDisk()
        SyncReport.changed(MessagingSyncAdapter.actionType, [MessagingSyncAdapter.actionRecordID(action.id)])
        SpaceSyncLaunch.sync(reason: "whatsapp-action-queued")
    }

    func queuedActions(for chatJID: String) -> [MessagingRelayAction] {
        guard isAccessAllowed else { return [] }
        return actions.values
            .filter { $0.chatJID == chatJID && $0.kind == .send && ($0.status == .pending || $0.status == .failed) }
            .sorted { $0.createdAtMS < $1.createdAtMS }
    }

    func cancelAction(id: String) {
        guard isAccessAllowed, actions.removeValue(forKey: id) != nil else { return }
        saveActionsToDisk()
        SyncReport.deleted(MessagingSyncAdapter.actionType, [MessagingSyncAdapter.actionRecordID(id)])
        SpaceSyncLaunch.sync(reason: "whatsapp-action-cancel")
    }

    func retryAction(id: String) async throws {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        guard let existing = actions[id] else { return }
        cancelAction(id: id)
        try await perform(
            kind: existing.kind,
            chatJID: existing.chatJID,
            text: existing.text,
            messageID: existing.messageID,
            senderJID: existing.senderJID,
            options: existing.options
        )
    }

    func syncSnapshotMessagingStates() -> [String: MessagingRelayState] { [:] }

    func syncSnapshotMessagingThreads() -> [String: MessagingRelayThread] { [:] }

    func syncSnapshotMessagingActions() -> [String: MessagingRelayAction] {
        guard isAccessAllowed, AppSettings.currentWhatsAppCloudSyncEnabled else { return [:] }
        var snapshot: [String: MessagingRelayAction] = [:]
        for action in actions.values where action.status == .pending {
            snapshot[MessagingSyncAdapter.actionRecordID(action.id)] = action
        }
        return snapshot
    }

    func adoptSyncedMessagingStates(_ incoming: [(id: String, state: MessagingRelayState)]) -> [String: SyncApplied] {
        var result: [String: SyncApplied] = [:]
        let cloudEnabled = isAccessAllowed && AppSettings.currentWhatsAppCloudSyncEnabled
        for (id, synced) in incoming {
            result[id] = .taken
            guard cloudEnabled else { continue }
            if synced.updatedAtMS >= (state?.updatedAtMS ?? 0) {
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
            if synced.updatedAtMS >= (threads[synced.chatJID]?.updatedAtMS ?? 0) {
                adoptThread(synced)
            }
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
            switch synced.status {
            case .done:
                if actions.removeValue(forKey: synced.id) != nil {
                    changed = true
                }
            case .failed:
                actions[synced.id] = synced
                changed = true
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
        needsSyncKey = true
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
        threads = [:]
        actions = [:]
        threadRevisions = [:]
        names = WhatsAppNames()
        mediaIndex = [:]
        macReachable = false
        needsSyncKey = false
        lastError = nil
        try? FileManager.default.removeItem(at: Self.hubDirectory)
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
        guard state != incoming else { return }
        state = incoming
        rebuildNames()
        saveStateToDisk(incoming)
    }

    private func adoptThread(_ incoming: MessagingRelayThread) {
        if threads[incoming.chatJID] == incoming { return }
        threads[incoming.chatJID] = incoming
        threadRevisions[incoming.chatJID, default: 0] += 1
        saveThreadToDisk(incoming)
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
        }
        if let data = try? Data(contentsOf: Self.actionsURL),
           let loaded = try? decoder.decode([String: MessagingRelayAction].self, from: data) {
            actions = loaded
        }
        if let data = try? Data(contentsOf: Self.mediaIndexURL),
           let loaded = try? decoder.decode([String: String].self, from: data) {
            mediaIndex = loaded
        }
        if let files = try? FileManager.default.contentsOfDirectory(at: Self.threadsDirectory, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "json" {
                if let data = try? Data(contentsOf: file),
                   let loaded = try? decoder.decode(MessagingRelayThread.self, from: data) {
                    threads[loaded.chatJID] = loaded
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
        Self.ensureHubDirectories()
        if let data = try? JSONEncoder().encode(actions) {
            try? data.write(to: Self.actionsURL, options: .atomic)
        }
    }

    private func saveCachedMedia(data: Data, filename: String, chatJID: String, msgID: String) throws -> URL {
        Self.ensureHubDirectories()
        let ext = URL(fileURLWithPath: filename).pathExtension
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        let key = Self.mediaKey(chatJID: chatJID, msgID: msgID)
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

    private func cachedMediaPath(chatJID: String, msgID: String) -> String? {
        let key = Self.mediaKey(chatJID: chatJID, msgID: msgID)
        guard let stored = mediaIndex[key] else { return nil }
        let url = Self.mediaDirectory.appending(path: stored)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url.path
    }

    private static func mediaKey(chatJID: String, msgID: String) -> String {
        "\(chatJID):\(msgID)"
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

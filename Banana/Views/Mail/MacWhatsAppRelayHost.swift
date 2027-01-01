#if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import Combine
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum WhatsAppRelayHostError: LocalizedError {
    case unavailable
    case invalidMessage
    case actionFailed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: WhatsAppRelayIssue.unavailable.rawValue
        case .invalidMessage: "Invalid WhatsApp relay request."
        case .actionFailed(let message): message
        }
    }
}

@MainActor
final class MacWhatsAppRelayHost: ObservableObject, MessagingRelaySyncSource {
    static let shared = MacWhatsAppRelayHost()

    private static let maxPublishedChats = 40
    private static let maxMediaBytes = 2_500_000
    private static let actionRetentionMS: Int64 = 24 * 60 * 60 * 1_000

    private struct PublishedCache: Codable {
        var states: [String: MessagingRelayState]
        var threads: [String: MessagingRelayThread]
        var actions: [String: MessagingRelayAction]
        var stateDigest: String?
        var threadDigests: [String: String]
        var threadMarkers: [String: String]
    }

    private var started = false
    private var wantsStarted = false
    private var accessObservation: AnyCancellable?
    private var isAccessAllowed: Bool { FeatureAccessStore.shared.whatsAppAvailable }
    private var cancellables: Set<AnyCancellable> = []
    private var scheduledSyncTask: Task<Void, Never>?
    private var backgroundLoopTask: Task<Void, Never>?
    private var isSyncingCloud = false
    private var pendingForceSync = false

    private var publishedStates: [String: MessagingRelayState] = [:]
    private var publishedThreads: [String: MessagingRelayThread] = [:]
    private var publishedActions: [String: MessagingRelayAction] = [:]
    private let deliveries = MessagingRelayDeliveries(file: MacWhatsAppRelayHost.executedURL)
    private var publishedRegistry = WhatsAppPublicationRegistry()

    private var publishedStateDigest: String?
    private var publishedThreadDigests: [String: String] = [:]
    private var publishedThreadMarkers: [String: String] = [:]
    private lazy var claims = MessagingRelayClaims(MessagingRelayClaims.Ports(
        device: BananaAccount.shared.deviceIdentifier,
        now: { Self.nowMS() },
        owner: { [weak self] in await self?.claimingOwner() },
        settled: { [weak self] in self?.deliveries.settled($0) },
        publish: { [weak self] in self?.publishAction(recordID: $0, $1) },
        withdraw: { [weak self] in self?.withdrawActions($0) },
        exchange: { await SpaceSyncLaunch.exchange(type: MessagingSyncAdapter.actionType, sent: $0, reason: "whatsapp-action-claim") },
        execute: { [weak self] action in
            guard let self else { return action.missingReceipt(error: WhatsAppRelayHostError.unavailable.localizedDescription) }
            return await self.executeQueuedCloudAction(action)
        },
        pause: { (try? await Task.sleep(for: $0)) != nil }
    ))

    private init() {
        loadPersistedState()
        accessObservation = FeatureAccessStore.shared.$whatsAppAvailable
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] allowed in
                self?.handleFeatureAccessChanged(allowed)
            }
    }

    private func handleFeatureAccessChanged(_ allowed: Bool) {
        if allowed {
            if wantsStarted { start() }
        } else {
            stop()
        }
    }

    func stop() {
        started = false
        cancellables.removeAll()
        scheduledSyncTask?.cancel()
        scheduledSyncTask = nil
        backgroundLoopTask?.cancel()
        backgroundLoopTask = nil
    }

    func start() {
        wantsStarted = true
        guard isAccessAllowed, !started else { return }
        started = true
        loadPersistedState()

        MacWhatsAppAccount.shared.chatsChanged
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.scheduleSync()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: AppSettings.whatsAppCloudSyncDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleCloudSettingChange()
            }
            .store(in: &cancellables)

        if !AppSettings.currentWhatsAppCloudSyncEnabled && !publishedRegistry.isEmpty {
            purgeCloudRecords(reason: "whatsapp-cloud-disabled")
        } else {
            scheduleSync(force: false)
        }

        backgroundLoopTask?.cancel()
        backgroundLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(12))
                } catch {
                    return
                }
                guard let self else { return }
                await self.periodicTick()
            }
        }
    }

    func exportSyncKeyBase64() throws -> String {
        guard isAccessAllowed, let key = MessagingSyncCrypto.shared.exportPrimaryKeyBase64() else {
            throw WhatsAppRelayHostError.unavailable
        }
        return key
    }

    static func linkedAccount() throws -> String {
        guard FeatureAccessStore.shared.whatsAppAvailable else { throw WhatsAppRelayIssue.unavailable }
        let account = MacWhatsAppAccount.shared
        guard let id = account.accountID, !id.isEmpty else { throw WhatsAppRelayIssue.missing }
        switch account.connection {
        case .revoked: throw WhatsAppRelayIssue.signedOut
        case .failed: throw WhatsAppRelayIssue.stopped
        case .idle, .linking, .qr, .offline, .online: return id
        }
    }

    func liveState() async throws -> MessagingRelayState {
        let account = MacWhatsAppAccount.shared
        account.resume(recoverIfStopped: true)
        let requestedAccount = try Self.linkedAccount()
        if let accountID = account.accountID, !accountID.isEmpty, account.listing.readFor != accountID {
            await account.refresh(account: accountID, force: false, unreadOnly: false)
        }
        if let id = account.accountID, account.hasMoreChats, account.listLimit < MessagingRelayState.maxChats {
            account.requestMoreChats(limit: MessagingRelayState.maxChats, unreadOnly: false)
            await account.refresh(account: id, force: true)
        }
        let state = await buildState(including: await unreadBeyondTheList())
        guard try Self.linkedAccount() == requestedAccount else { throw WhatsAppRelayIssue.unavailable }
        guard let state, state.accountID == requestedAccount else { throw WhatsAppRelayIssue.starting }
        warmPortraits(state.chats.map(\.jid), account: state.accountID)
        return state
    }

    private static let portraitWarmth: TimeInterval = 3_600
    private var warmedPortraits: (account: String, at: [String: Date]) = ("", [:])

    private func warmPortraits(_ jids: [String], account accountID: String) {
        if warmedPortraits.account != accountID { warmedPortraits = (accountID, [:]) }
        let now = Date()
        let due = jids.filter { warmedPortraits.at[$0].map { now.timeIntervalSince($0) >= Self.portraitWarmth } ?? true }
        guard !due.isEmpty else { return }
        for jid in due { warmedPortraits.at[jid] = now }
        Task { @MainActor in
            let account = MacWhatsAppAccount.shared
            for jid in due {
                guard account.accountID == accountID, account.connection == .online else {
                    if self.warmedPortraits.account == accountID { self.warmedPortraits.at[jid] = nil }
                    continue
                }
                _ = await account.profilePhoto(for: jid, full: false)
            }
        }
    }

    func livePortraits(_ query: WhatsAppPortraitBatch.Request) async throws -> WhatsAppPortraitBatch.Reply {
        guard isAccessAllowed else {
            throw WhatsAppRelayHostError.unavailable
        }
        let account = MacWhatsAppAccount.shared
        let accountID = try Self.linkedAccount()
        let asks = query.people.prefix(WhatsAppPortraitBatch.maxPeople).filter { !$0.jid.isEmpty && $0.jid.utf8.count <= 256 }
        guard !asks.isEmpty else { throw WhatsAppRelayHostError.invalidMessage }
        let owner = await resolvedOwnerJID(accountID: accountID)
        var found: [String: WhatsAppPortraitBatch.Saved] = [:]
        for ask in asks where found[ask.jid] == nil {
            if let saved = await account.savedPortrait(for: ask.jid, full: false) {
                found[ask.jid] = .init(identity: saved.identity, bytes: saved.bytes, modified: saved.modified)
            }
        }
        guard account.accountID == accountID else { throw WhatsAppRelayHostError.unavailable }
        warmPortraits(asks.map(\.jid), account: accountID)
        let held = found
        return await Task.detached(priority: .utility) {
            WhatsAppPortraitBatch.reply(owner: owner, asks: Array(asks)) { held[$0] }
        }.value
    }

    func liveHistory(_ query: MessagingRelayHistoryRequest) async throws -> MessagingRelayThread {
        guard isAccessAllowed else {
            throw WhatsAppRelayHostError.unavailable
        }
        let account = MacWhatsAppAccount.shared
        let accountID = try Self.linkedAccount()

        let desiredLimit = max(50, min(query.limit, 250))
        let firstData = try await account.read(.history(query.chatJID), account: accountID)
        var byID: [String: WhatsAppText] = [:]
        for row in try WhatsAppInbox.records(firstData) {
            byID[row.MsgID] = row
        }
        var cursor = try WhatsAppInbox.cursor(firstData)
        var pages = 0

        while let nextCursor = cursor, pages < 8 {
            let needMoreForLimit = byID.count < desiredLimit
            let needMoreForAnchor = query.anchor.map { byID[$0] == nil } ?? false
            guard needMoreForLimit || needMoreForAnchor else { break }
            pages += 1
            let pageData = try await account.read(.earlier(query.chatJID, nextCursor), account: accountID)
            for row in try WhatsAppInbox.records(pageData) {
                byID[row.MsgID] = row
            }
            cursor = try WhatsAppInbox.cursor(pageData)
        }

        if let anchor = query.anchor, !anchor.isEmpty, byID[anchor] == nil,
           let contextData = try? await account.read(.context(chat: query.chatJID, message: anchor, before: desiredLimit / 2, after: desiredLimit / 2), account: accountID),
           let contextRows = try? WhatsAppInbox.records(contextData) {
            for row in contextRows {
                byID[row.MsgID] = row
            }
        }

        let allRows = byID.values.sorted { lhs, rhs in
            let lDate = lhs.Timestamp ?? .distantPast
            let rDate = rhs.Timestamp ?? .distantPast
            if lDate != rDate { return lDate < rDate }
            return lhs.MsgID < rhs.MsgID
        }

        let selected: [WhatsAppText]
        if let anchor = query.anchor, !anchor.isEmpty,
           let index = allRows.firstIndex(where: { $0.id == anchor }) {
            let end = min(allRows.count, index + desiredLimit / 2 + 1)
            let start = max(0, end - desiredLimit)
            selected = Array(allRows[start..<end])
        } else {
            selected = Array(allRows.suffix(desiredLimit))
        }

        await account.resolveNames(WhatsAppInbox.identities(selected), account: accountID)
        let ownerJID = await resolvedOwnerJID(accountID: accountID)
        guard account.accountID == accountID else { throw WhatsAppRelayHostError.unavailable }

        return MessagingRelayThread(
            ownerJID: ownerJID,
            chatJID: query.chatJID,
            updatedAtMS: Self.nowMS(),
            hasEarlierOnMac: cursor != nil || selected.count < allRows.count,
            messages: selected.map(MessagingRelayMessage.init)
        )
    }

    func liveSearch(_ query: MessagingRelaySearchRequest) async throws -> MessagingRelaySearchResponse {
        guard isAccessAllowed else {
            throw WhatsAppRelayHostError.unavailable
        }
        let account = MacWhatsAppAccount.shared
        let accountID = try Self.linkedAccount()
        if query.archivedChatsOnly == true {
            let chats = try await account.archivedChats(matching: query.query, limit: query.limit, account: accountID)
            let owner = await resolvedOwnerJID(accountID: accountID)
            await account.resolveNames(Set(chats.map(\.jid)), account: accountID)
            guard account.accountID == accountID else { throw WhatsAppRelayHostError.unavailable }
            let results = chats.map { MessagingRelayChat($0, title: account.names.title($0), preview: nil) }
            return MessagingRelaySearchResponse(archivedChats: results, messages: [], nextCursor: nil, ownerJID: owner)
        }
        let data = try await account.read(.search(query.query, limit: max(1, min(query.limit, 100)), cursor: query.cursor), account: accountID)
        let rows = try WhatsAppInbox.records(data)
        await account.resolveNames(WhatsAppInbox.identities(rows), account: accountID)
        let nextCursor = try WhatsAppInbox.cursor(data)
        let owner = await resolvedOwnerJID(accountID: accountID)
        guard account.accountID == accountID else { throw WhatsAppRelayHostError.unavailable }
        return MessagingRelaySearchResponse(messages: rows.map(MessagingRelayMessage.init), nextCursor: nextCursor, ownerJID: owner)
    }

    private static let mediaChunkBytes = 1_000_000
    private static let maxDownloadMediaBytes = 100_000_000

    func liveMedia(_ query: MessagingRelayMediaRequest) async throws -> MessagingRelayMediaPayload {
        guard isAccessAllowed else {
            throw WhatsAppRelayHostError.unavailable
        }
        let account = MacWhatsAppAccount.shared
        let accountID = try Self.linkedAccount()
        let message = try await findMessage(chatJID: query.chatJID, messageID: query.messageID, accountID: accountID)
        let downloadedURL = try await account.inlineMedia(message, account: accountID, recover: query.recover)
        let fileURL = await Self.playableMediaURL(for: downloadedURL, mediaType: message.MediaType)
        var prepared = try await Task.detached(priority: .utility) {
            if let offset = query.offset {
                let chunkBytes = min(max(64_000, query.maxChunkBytes ?? Self.mediaChunkBytes), Self.maxMediaBytes)
                return try Self.encodeMediaChunk(at: fileURL, offset: max(0, offset), maxChunkBytes: chunkBytes, maxTotalBytes: Self.maxDownloadMediaBytes)
            }
            return try Self.encodeMediaFile(at: fileURL, maxBytes: Self.maxMediaBytes)
        }.value
        prepared.ownerJID = await resolvedOwnerJID(accountID: accountID)
        guard account.accountID == accountID else { throw WhatsAppRelayHostError.unavailable }
        return prepared
    }

    private static func playableMediaURL(for url: URL, mediaType: String) async -> URL {
        guard mediaType.lowercased() == "audio" else { return url }
        let cacheDir = hubDirectory.appending(path: "playable", directoryHint: .isDirectory)
        let key = SHA256.hash(data: Data(url.path(percentEncoded: false).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let cached = cacheDir.appending(path: key + ".m4a")
        if FileManager.default.fileExists(atPath: cached.path(percentEncoded: false)) {
            return cached
        }
        guard let converted = try? await WhatsAppAudio.playableURL(url, audio: true), converted != url else {
            return url
        }
        do {
            try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: cached.path(percentEncoded: false)) {
                try? FileManager.default.removeItem(at: converted)
                return cached
            }
            try FileManager.default.moveItem(at: converted, to: cached)
            return cached
        } catch {
            return converted
        }
    }

    private static let portraitWait: Duration = .seconds(12)

    @MainActor private final class PortraitRace {
        private var continuation: CheckedContinuation<Bool, Never>?
        init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
        func settle(_ fetched: Bool) {
            continuation?.resume(returning: fetched)
            continuation = nil
        }
    }

    func livePortrait(_ query: WhatsAppPortrait.Request) async throws -> WhatsAppPortrait.Reply {
        guard isAccessAllowed else {
            throw WhatsAppRelayHostError.unavailable
        }
        let account = MacWhatsAppAccount.shared
        let accountID = try Self.linkedAccount()
        guard !query.jid.isEmpty, query.jid.utf8.count <= 256 else { throw WhatsAppRelayHostError.invalidMessage }
        let owner = await resolvedOwnerJID(accountID: accountID)
        let wait = Self.portraitWait
        let settled = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let race = PortraitRace(continuation)
            Task { @MainActor in
                _ = await account.profilePhoto(for: query.jid, full: query.full)
                race.settle(true)
            }
            Task { @MainActor in
                try? await Task.sleep(for: wait)
                race.settle(false)
            }
        }
        let saved = await account.savedPortrait(for: query.jid, full: query.full)
        guard account.accountID == accountID else { throw WhatsAppRelayHostError.unavailable }
        guard let saved else {
            let absent = settled && account.connection == .online
            return WhatsAppPortrait.Reply(status: absent ? .none : .unavailable, ownerJID: owner, full: query.full)
        }
        return await Task.detached(priority: .utility) {
            WhatsAppPortrait.reply(saved: saved.bytes, identity: saved.identity, modified: saved.modified,
                                   full: query.full, owner: owner, known: query.known)
        }.value
    }

    private static var uploads: WhatsAppRelayUploads {
        WhatsAppRelayUploads(directory: hubDirectory.appending(path: "uploads", directoryHint: .isDirectory))
    }

    func receiveUpload(_ chunk: MessagingRelayUploadChunk) async throws -> MessagingRelayUploadReceipt {
        guard isAccessAllowed else { throw WhatsAppRelayHostError.unavailable }
        let account = MacWhatsAppAccount.shared
        let accountID = try Self.linkedAccount()
        let owner = await resolvedOwnerJID(accountID: accountID)
        guard account.accountID == accountID, chunk.ownerJID == owner else { throw WhatsAppRelayHostError.unavailable }
        let uploads = Self.uploads
        return try await Task.detached(priority: .userInitiated) {
            if chunk.offset == 0 { uploads.sweep() }
            return try uploads.receive(chunk)
        }.value
    }

    func executeLiveAction(_ action: MessagingRelayAction) async throws -> MessagingRelayAction {
        guard isAccessAllowed else {
            throw WhatsAppRelayHostError.unavailable
        }
        let account = MacWhatsAppAccount.shared
        let accountID = try Self.linkedAccount()

        let owner = await resolvedOwnerJID(accountID: accountID)
        guard account.accountID == accountID else { throw WhatsAppRelayHostError.unavailable }
        if !FileManager.default.fileExists(atPath: Self.hubDirectory.path(percentEncoded: false)) { Self.ensureHubDirectory() }
        let receipt = try await deliveries.execute(action, owner: owner, afterDelivery: { [self] in
            guard account.accountID == accountID else { return }
            switch action.kind {
            case .read, .markUnread, .archive, .unarchive:
                break
            default:
                Task {
                    await account.refresh(account: accountID, force: false)
                    self.scheduleSync()
                }
            }
        }) { [self] in
            await dispatch(action, accountID: accountID)
        }
        if receipt.status == .done, account.accountID == accountID {
            switch action.kind {
            case .read, .markUnread, .archive, .unarchive:
                await account.refresh(account: accountID, force: false)
                scheduleSync()
            default:
                break
            }
        }
        return receipt
    }

    private func dispatch(_ action: MessagingRelayAction, accountID: String) async -> MessagingRelayAction {
        let account = MacWhatsAppAccount.shared
        var receipt = action
        do {
            guard isAccessAllowed, account.accountID == accountID,
                  (account.names.linkedJID ?? accountID) == action.ownerJID,
                  account.connection != .revoked, account.connection != .failed else {
                throw WhatsAppRelayHostError.unavailable
            }
            switch action.kind {
            case .send where action.attachment != nil:
                guard let attachment = action.attachment, let file = Self.uploads.file(for: attachment) else {
                    throw WhatsAppRelayHostError.actionFailed(WhatsAppRelayUploadFailure.stalled.localizedDescription)
                }
                let send = action.whatsAppAttachment(file: file)
                receipt = action.unconfirmedReceipt
                let data = try await account.read(send, account: accountID)
                await account.resolveReceiptIdentity(data, target: action.chatJID, account: accountID)
                guard account.accountID == accountID, let serverID = send.acknowledgedID(data, in: action.chatJID, names: account.names) else {
                    throw WhatsAppRelayHostError.invalidMessage
                }
                Self.uploads.remove(attachment.uploadID)
                receipt.messageID = serverID
                receipt.deliveryUnconfirmed = nil
            case .send:
                guard let text = action.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw WhatsAppRelayHostError.invalidMessage
                }
                receipt = action.unconfirmedReceipt
                let data = try await account.read(action.whatsAppMessage(text), account: accountID)
                await account.resolveReceiptIdentity(data, target: action.chatJID, account: accountID)
                guard account.accountID == accountID,
                      let serverID = try WhatsAppInbox.acceptedMessageID(data, in: action.chatJID, names: account.names) else {
                    throw WhatsAppRelayHostError.invalidMessage
                }
                receipt.messageID = serverID
                receipt.deliveryUnconfirmed = nil
            case .react:
                guard let messageID = action.messageID, let emoji = action.text else {
                    throw WhatsAppRelayHostError.invalidMessage
                }
                let data = try await account.read(
                    .react(chat: action.chatJID, message: messageID, sender: action.senderJID ?? "", emoji: emoji),
                    account: accountID
                )
                await account.resolveReceiptIdentity(data, target: action.chatJID, account: accountID)
                guard try WhatsAppInbox.acceptedReaction(data, in: action.chatJID, target: messageID, emoji: emoji, names: account.names) else {
                    throw WhatsAppRelayHostError.actionFailed("Reaction failed")
                }
            case .vote:
                guard let messageID = action.messageID, let options = action.options else {
                    throw WhatsAppRelayHostError.invalidMessage
                }
                let data = try await account.read(.vote(chat: action.chatJID, poll: messageID, options: options), account: accountID)
                await account.resolveReceiptIdentity(data, target: action.chatJID, account: accountID)
                guard try WhatsAppInbox.acceptedVote(data, in: action.chatJID, target: messageID, options: options, names: account.names) else {
                    throw WhatsAppRelayHostError.actionFailed("Vote failed")
                }
            case .read:
                let through = action.messageID.flatMap { $0.isEmpty ? nil : $0 }
                try await account.applyRead(chat: action.chatJID, through: through, account: accountID, read: true)
            case .archive:
                try await account.changeChat(action.chatJID, action: .archive, account: accountID)
            case .unarchive:
                try await account.changeChat(action.chatJID, action: .unarchive, account: accountID)
            case .markUnread:
                try await account.applyRead(chat: action.chatJID, through: nil, account: accountID, read: false)
            case .forward:
                guard let messageID = action.messageID, !messageID.isEmpty,
                      let destination = action.destinationChatJID, !destination.isEmpty else {
                    throw WhatsAppRelayHostError.invalidMessage
                }
                receipt = action.unconfirmedReceipt
                let forwardAction = WhatsAppAction.forward(chat: action.chatJID, message: messageID, to: destination)
                let data = try await account.read(forwardAction, account: accountID)
                await account.resolveReceiptIdentity(data, target: destination, account: accountID)
                guard account.accountID == accountID,
                      let serverID = forwardAction.acknowledgedID(data, in: destination, names: account.names) else {
                    throw WhatsAppRelayHostError.actionFailed("Forward failed")
                }
                receipt.messageID = serverID
                receipt.deliveryUnconfirmed = nil
            case .edit:
                guard let messageID = action.messageID, !messageID.isEmpty,
                      let text = action.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                    throw WhatsAppRelayHostError.invalidMessage
                }
                let editAction = WhatsAppAction.edit(chat: action.chatJID, message: messageID, text: text)
                let data = try await account.read(editAction, account: accountID)
                await account.resolveReceiptIdentity(data, target: action.chatJID, account: accountID)
                guard account.accountID == accountID,
                      editAction.acknowledged(data, in: action.chatJID, names: account.names) else {
                    throw WhatsAppRelayHostError.actionFailed("Edit failed")
                }
            case .revoke:
                guard let messageID = action.messageID, !messageID.isEmpty else {
                    throw WhatsAppRelayHostError.invalidMessage
                }
                let revokeAction = WhatsAppAction.revoke(chat: action.chatJID, message: messageID)
                let data = try await account.read(revokeAction, account: accountID)
                await account.resolveReceiptIdentity(data, target: action.chatJID, account: accountID)
                guard account.accountID == accountID,
                      revokeAction.acknowledged(data, in: action.chatJID, names: account.names) else {
                    throw WhatsAppRelayHostError.actionFailed("Delete failed")
                }
            }
            receipt.status = .done
            receipt.error = nil
        } catch let rejection as MacWhatsAppAccount.WhatsAppRejectedError {
            receipt.status = .failed
            receipt.deliveryUnconfirmed = nil
            receipt.error = rejection.message
        } catch {
            receipt.status = .failed
            if receipt.deliveryUnconfirmed != true {
                receipt.error = error.localizedDescription
            }
        }

        receipt.updatedAtMS = Self.nowMS()
        return receipt
    }

    func syncSnapshotMessagingStates() -> [String: MessagingRelayState] {
        guard isAccessAllowed, AppSettings.currentWhatsAppCloudSyncEnabled else { return [:] }
        return publishedStates
    }

    func syncSnapshotMessagingThreads() -> [String: MessagingRelayThread] {
        guard isAccessAllowed, AppSettings.currentWhatsAppCloudSyncEnabled else { return [:] }
        return publishedThreads
    }

    func syncSnapshotMessagingActions() -> [String: MessagingRelayAction] {
        guard isAccessAllowed, AppSettings.currentWhatsAppCloudSyncEnabled else { return [:] }
        return publishedActions
    }

    func adoptSyncedMessagingStates(_ incoming: [(id: String, state: MessagingRelayState)]) -> [String: SyncApplied] {
        var result: [String: SyncApplied] = [:]
        for (id, _) in incoming {
            result[id] = .taken
        }
        return result
    }

    func adoptSyncedMessagingThreads(_ incoming: [(id: String, thread: MessagingRelayThread)]) -> [String: SyncApplied] {
        var result: [String: SyncApplied] = [:]
        for (id, _) in incoming {
            result[id] = .taken
        }
        return result
    }

    func adoptSyncedMessagingActions(_ incoming: [(id: String, action: MessagingRelayAction)]) -> [String: SyncApplied] {
        var result: [String: SyncApplied] = [:]
        let cloudEnabled = isAccessAllowed && AppSettings.currentWhatsAppCloudSyncEnabled
        for (recordID, action) in incoming {
            result[recordID] = .taken
            guard cloudEnabled else { continue }
            if action.claimedBy == nil {
                publishedRegistry.actionIDs.insert(recordID)
                if action.status != .pending { publishedActions[recordID] = action }
            }
            claims.adopt(recordID: recordID, action: action)
        }
        savePersistedRegistryAndCache()
        return result
    }

    func removeSyncedMessagingRecords(type: String, ids: [String]) {
        guard !ids.isEmpty else { return }
        switch type {
        case MessagingSyncAdapter.actionType:
            for id in ids {
                publishedActions.removeValue(forKey: id)
                publishedRegistry.actionIDs.remove(id)
            }
            claims.remove(recordIDs: ids)
        case MessagingSyncAdapter.stateType:
            for id in ids {
                publishedRegistry.stateIDs.remove(id)
                publishedStates.removeValue(forKey: id)
                if id == MessagingSyncAdapter.whatsAppStateID { publishedStateDigest = nil }
            }
        case MessagingSyncAdapter.threadType:
            for id in ids {
                publishedRegistry.threadIDs.remove(id)
                publishedThreads.removeValue(forKey: id)
                publishedThreadMarkers.removeValue(forKey: id)
                publishedThreadDigests.removeValue(forKey: id)
            }
        default:
            break
        }
        savePersistedRegistryAndCache()
    }

    func noteMissingMessagingSyncKey() {}

    func clearAllLocalData() {
        scheduledSyncTask?.cancel()
        scheduledSyncTask = nil
        publishedStates.removeAll()
        publishedThreads.removeAll()
        publishedActions.removeAll()
        deliveries.reset()
        publishedRegistry = WhatsAppPublicationRegistry()
        publishedStateDigest = nil
        publishedThreadDigests.removeAll()
        publishedThreadMarkers.removeAll()
        claims.reset()
        try? FileManager.default.removeItem(at: Self.hubDirectory)
    }

    private func periodicTick() async {
        guard isAccessAllowed else { return }
        let account = MacWhatsAppAccount.shared
        if let accountID = account.accountID, !accountID.isEmpty,
           account.connection == .online || account.connection == .offline {
            await account.refresh(account: accountID, force: false, unreadOnly: false)
        }
        if AppSettings.currentWhatsAppCloudSyncEnabled {
            await syncCloudStateIfNeeded(force: false)
        } else if !publishedRegistry.isEmpty {
            purgeCloudRecords(reason: "whatsapp-cloud-disabled")
        }
    }

    private func handleCloudSettingChange() {
        guard isAccessAllowed else { return }
        if AppSettings.currentWhatsAppCloudSyncEnabled {
            scheduleSync(force: true)
        } else {
            purgeCloudRecords(reason: "whatsapp-cloud-disabled")
        }
    }

    private func scheduleSync(force: Bool = false) {
        guard isAccessAllowed else { return }
        if force { pendingForceSync = true }
        scheduledSyncTask?.cancel()
        scheduledSyncTask = Task { [weak self] in
            guard let self else { return }
            let forceRun = self.pendingForceSync
            self.pendingForceSync = false
            await self.syncCloudStateIfNeeded(force: forceRun)
        }
    }

    func disconnectAccount() {
        guard isAccessAllowed else { return }
        MacWhatsAppAccount.shared.disconnect()
        if cloudUpdate(disconnecting: true) == .remove, !publishedRegistry.isEmpty {
            purgeCloudRecords(reason: "whatsapp-unlinked")
        }
    }

    private func cloudUpdate(disconnecting: Bool = false) -> WhatsAppCloudUpdate {
        guard isAccessAllowed else { return .pause }
        let connection = MacWhatsAppAccount.shared.connection
        let ready = connection == .online || connection == .offline
        return .plan(enabled: AppSettings.currentWhatsAppCloudSyncEnabled,
                     linkedAccount: ready ? try? Self.linkedAccount() : nil, disconnecting: disconnecting)
    }

    private func syncCloudStateIfNeeded(force: Bool) async {
        let accountID: String
        switch cloudUpdate() {
        case .remove:
            if !publishedRegistry.isEmpty { purgeCloudRecords(reason: "whatsapp-cloud-disabled") }
            return
        case .pause:
            return
        case .publish(let id):
            accountID = id
        }
        guard !isSyncingCloud else { return }
        isSyncingCloud = true
        defer { isSyncingCloud = false }

        let account = MacWhatsAppAccount.shared
        guard let state = await buildState(), state.accountID == accountID,
              cloudUpdate() == .publish(accountID) else { return }
        var updates: [(id: String, marker: String, digest: String, thread: MessagingRelayThread)] = []
        let topChats = Array(state.chats.prefix(Self.maxPublishedChats))
        var activeThreadIDs: Set<String> = []
        var changedThreadIDs: [String] = []

        for chat in topChats {
            let recordID = MessagingSyncAdapter.threadRecordID(ownerJID: state.ownerJID, chatJID: chat.jid)
            activeThreadIDs.insert(recordID)
            let marker = "\(chat.lastMessageMS):\(chat.preview):\(chat.unread):\(chat.archived)"
            if !force, publishedThreads[recordID] != nil,
               publishedRegistry.matchesThread(recordID, value: marker, cached: publishedThreadMarkers[recordID]) {
                continue
            }
            guard !Task.isCancelled, cloudUpdate() == .publish(accountID) else { return }
            guard let data = try? await account.read(.history(chat.jid), account: accountID),
                  let records = try? WhatsAppInbox.records(data) else {
                continue
            }
            let sorted = records.sorted { lhs, rhs in
                let lDate = lhs.Timestamp ?? .distantPast
                let rDate = rhs.Timestamp ?? .distantPast
                if lDate != rDate { return lDate < rDate }
                return lhs.MsgID < rhs.MsgID
            }
            let recent = Array(sorted.suffix(MessagingRelayThread.maxMessages))
            await account.resolveNames(WhatsAppInbox.identities(recent), account: accountID)
            let cursor = (try? WhatsAppInbox.cursor(data)) ?? nil
            let thread = MessagingRelayThread(
                ownerJID: state.ownerJID,
                chatJID: chat.jid,
                updatedAtMS: Self.nowMS(),
                hasEarlierOnMac: cursor != nil || records.count > recent.count,
                messages: recent.map(MessagingRelayMessage.init)
            ).capped()
            let digest = Self.digest(for: thread)
            updates.append((recordID, marker, digest, thread))
        }

        guard !Task.isCancelled, cloudUpdate() == .publish(accountID) else { return }
        var syncNeeded = false

        let stateDigest = Self.digest(for: state)
        if force || publishedStates[MessagingSyncAdapter.whatsAppStateID] == nil ||
            !publishedRegistry.matchesState(MessagingSyncAdapter.whatsAppStateID, digest: stateDigest, cached: publishedStateDigest) {
            publishedStates[MessagingSyncAdapter.whatsAppStateID] = state
            publishedStateDigest = stateDigest
            publishedRegistry.stateIDs.insert(MessagingSyncAdapter.whatsAppStateID)
            SyncReport.changed(MessagingSyncAdapter.stateType, [MessagingSyncAdapter.whatsAppStateID])
            syncNeeded = true
        }

        for update in updates {
            publishedThreadMarkers[update.id] = update.marker
            if force || publishedThreads[update.id] == nil ||
                !publishedRegistry.matchesThread(update.id, value: update.digest, cached: publishedThreadDigests[update.id]) {
                publishedThreads[update.id] = update.thread
                publishedThreadDigests[update.id] = update.digest
                publishedRegistry.threadIDs.insert(update.id)
                changedThreadIDs.append(update.id)
            }
        }

        let staleThreadIDs = Array(publishedRegistry.threadIDs.subtracting(activeThreadIDs)).sorted()
        for id in staleThreadIDs {
            publishedThreads.removeValue(forKey: id)
            publishedThreadDigests.removeValue(forKey: id)
            publishedThreadMarkers.removeValue(forKey: id)
            publishedRegistry.threadIDs.remove(id)
        }

        if !changedThreadIDs.isEmpty {
            SyncReport.changed(MessagingSyncAdapter.threadType, changedThreadIDs)
            syncNeeded = true
        }
        if !staleThreadIDs.isEmpty {
            SyncReport.deleted(MessagingSyncAdapter.threadType, staleThreadIDs)
            syncNeeded = true
        }

        let cutoff = Self.nowMS() - Self.actionRetentionMS
        let expiredActionIDs = publishedActions
            .filter { $0.value.updatedAtMS < cutoff }
            .map(\.key)
            .sorted()
        if !expiredActionIDs.isEmpty {
            for id in expiredActionIDs {
                publishedActions.removeValue(forKey: id)
                publishedRegistry.actionIDs.remove(id)
            }
            SyncReport.deleted(MessagingSyncAdapter.actionType, expiredActionIDs)
            syncNeeded = true
        }

        if syncNeeded {
            savePersistedRegistryAndCache()
            SpaceSyncLaunch.sync(reason: "whatsapp-publish")
        }
    }

    private func claimingOwner() async -> String? {
        let account = MacWhatsAppAccount.shared
        guard isAccessAllowed, AppSettings.currentWhatsAppCloudSyncEnabled,
              let accountID = account.accountID, !accountID.isEmpty,
              account.connection != .revoked, account.connection != .failed else { return nil }
        let owner = await resolvedOwnerJID(accountID: accountID)
        return account.accountID == accountID ? owner : nil
    }

    private func executeQueuedCloudAction(_ action: MessagingRelayAction) async -> MessagingRelayAction {
        do {
            return try await executeLiveAction(action)
        } catch {
            var failed = action.missingReceipt(error: error.localizedDescription)
            failed.updatedAtMS = Self.nowMS()
            return failed
        }
    }

    private func publishAction(recordID: String, _ action: MessagingRelayAction) {
        guard isAccessAllowed, AppSettings.currentWhatsAppCloudSyncEnabled else { return }
        publishedActions[recordID] = action
        publishedRegistry.actionIDs.insert(recordID)
        savePersistedRegistryAndCache()
        SyncReport.changed(MessagingSyncAdapter.actionType, [recordID])
        SpaceSyncLaunch.sync(reason: "whatsapp-action-receipt")
    }

    private func withdrawActions(_ recordIDs: [String]) {
        let held = recordIDs.filter { publishedActions.removeValue(forKey: $0) != nil || publishedRegistry.actionIDs.contains($0) }
        guard !held.isEmpty else { return }
        held.forEach { publishedRegistry.actionIDs.remove($0) }
        savePersistedRegistryAndCache()
        SyncReport.deleted(MessagingSyncAdapter.actionType, held)
        SpaceSyncLaunch.sync(reason: "whatsapp-action-claim")
    }

    private func purgeCloudRecords(reason: String) {
        claims.reset()
        let stateIDs = Array(publishedRegistry.stateIDs.union([MessagingSyncAdapter.whatsAppStateID])).sorted()
        let threadIDs = Array(publishedRegistry.threadIDs).sorted()
        let actionIDs = Array(publishedRegistry.actionIDs.union(publishedActions.keys)).sorted()

        publishedStates.removeAll()
        publishedThreads.removeAll()
        publishedActions.removeAll()
        publishedRegistry = WhatsAppPublicationRegistry()
        publishedStateDigest = nil
        publishedThreadDigests.removeAll()
        publishedThreadMarkers.removeAll()
        savePersistedRegistryAndCache()

        if !stateIDs.isEmpty {
            SyncReport.deleted(MessagingSyncAdapter.stateType, stateIDs)
        }
        if !threadIDs.isEmpty {
            SyncReport.deleted(MessagingSyncAdapter.threadType, threadIDs)
        }
        if !actionIDs.isEmpty {
            SyncReport.deleted(MessagingSyncAdapter.actionType, actionIDs)
        }
        SpaceSyncLaunch.sync(reason: reason)
    }

    private func unreadBeyondTheList() async -> [WhatsAppChat] {
        let account = MacWhatsAppAccount.shared
        let limit = MessagingRelayState.maxChats + MessagingRelayState.maxUnreadBeyond
        guard isAccessAllowed, account.hasMoreChats, let accountID = account.accountID, !accountID.isEmpty,
              let data = try? await account.read(.inboxChats(limit + 1, unreadOnly: true), account: accountID),
              let page = try? WhatsAppInbox.chatPage(data, limit: limit), account.accountID == accountID else { return [] }
        let listed = Set(account.chats.map(\.jid))
        return page.chats.filter { !listed.contains($0.jid) }
    }

    private func buildState(including unread: [WhatsAppChat]? = nil) async -> MessagingRelayState? {
        guard isAccessAllowed else { return nil }
        let account = MacWhatsAppAccount.shared
        guard let accountID = account.listing.publishable(
            linked: account.accountID,
            usable: account.connection != .revoked && account.connection != .failed
        ) else {
            return nil
        }
        let ownerJID = await resolvedOwnerJID(accountID: accountID)
        let listed = Set(account.chats.map(\.jid))
        let chats = account.chats + (unread ?? []).filter { !listed.contains($0.jid) }
        let shown = chats.map(\.jid)
        await account.resolveNames(Set(shown), account: accountID)
        await account.resolvePreviews(chats, account: accountID)
        guard account.accountID == accountID, account.listing.readFor == accountID else { return nil }
        let directory = account.names.relayDirectory(including: shown)
        let mappedChats = chats.map { chat -> MessagingRelayChat in
            var adjusted = chat
            if let shownRead = account.shownRead(for: chat, account: accountID) {
                adjusted.unread = !shownRead
                if shownRead { adjusted.unread_count = 0 }
            }
            return MessagingRelayChat(adjusted, title: account.names.title(adjusted), preview: account.preview(for: adjusted))
        }
        return MessagingRelayState(
            ownerJID: ownerJID,
            accountID: accountID,
            macOnline: account.connection == .online,
            updatedAtMS: Self.nowMS(),
            chats: mappedChats,
            names: directory.names,
            groups: directory.groups,
            aliases: directory.aliases
        ).capped(maxUnreadBeyond: unread == nil ? 0 : MessagingRelayState.maxUnreadBeyond)
    }

    private func resolvedOwnerJID(accountID: String) async -> String {
        let account = MacWhatsAppAccount.shared
        if let owner = account.names.linkedJID, !owner.isEmpty {
            return owner
        }
        await account.resolveNames([], account: accountID)
        if let owner = account.names.linkedJID, !owner.isEmpty {
            return owner
        }
        return accountID
    }

    private func findMessage(chatJID: String, messageID: String, accountID: String) async throws -> WhatsAppText {
        let account = MacWhatsAppAccount.shared
        if let contextData = try? await account.read(.context(chat: chatJID, message: messageID), account: accountID),
           let row = (try? WhatsAppInbox.messages(contextData, in: chatJID, names: account.names))?.first(where: { $0.id == messageID }) {
            return row
        }
        let historyData = try await account.read(.history(chatJID), account: accountID)
        if let row = try WhatsAppInbox.messages(historyData, in: chatJID, names: account.names).first(where: { $0.id == messageID }) {
            return row
        }
        throw WhatsAppRelayHostError.invalidMessage
    }

    private func loadPersistedState() {
        Self.ensureHubDirectory()
        if let data = try? Data(contentsOf: Self.registryURL),
           let loaded = try? JSONDecoder().decode(WhatsAppPublicationRegistry.self, from: data) {
            publishedRegistry = loaded
        }
        if let data = try? Data(contentsOf: Self.cacheURL),
           let loaded = try? JSONDecoder().decode(PublishedCache.self, from: data) {
            publishedStates = loaded.states
            publishedThreads = loaded.threads
            publishedActions = loaded.actions
            publishedStateDigest = loaded.stateDigest
            publishedThreadDigests = loaded.threadDigests
            publishedThreadMarkers = loaded.threadMarkers
        }
    }

    private func savePersistedRegistryAndCache() {
        Self.ensureHubDirectory()
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(publishedRegistry) {
            try? data.write(to: Self.registryURL, options: .atomic)
        }
        let cache = PublishedCache(
            states: publishedStates,
            threads: publishedThreads,
            actions: publishedActions,
            stateDigest: publishedStateDigest,
            threadDigests: publishedThreadDigests,
            threadMarkers: publishedThreadMarkers
        )
        if let data = try? encoder.encode(cache) {
            try? data.write(to: Self.cacheURL, options: .atomic)
        }
    }

    private static var hubDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "WhatsAppHub", directoryHint: .isDirectory)
    }

    private static var executedURL: URL { hubDirectory.appending(path: "relay-executed.json") }
    private static var registryURL: URL { hubDirectory.appending(path: "relay-published.json") }
    private static var cacheURL: URL { hubDirectory.appending(path: "published-cache.json") }

    private static func ensureHubDirectory() {
        var dir = hubDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
    }

    private static func nowMS() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1_000).rounded())
    }

    private static func digest(for state: MessagingRelayState) -> String {
        var copy = state
        copy.updatedAtMS = 0
        return stableDigest(copy)
    }

    private static func digest(for thread: MessagingRelayThread) -> String {
        var copy = thread
        copy.updatedAtMS = 0
        return stableDigest(copy)
    }

    private static func stableDigest<Value: Encodable>(_ value: Value) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(value) else { return UUID().uuidString }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static nonisolated func encodeMediaChunk(at url: URL, offset: Int, maxChunkBytes: Int, maxTotalBytes: Int) throws -> MessagingRelayMediaPayload {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        let total = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard total > 0, total <= maxTotalBytes, offset >= 0, offset < total else {
            throw WhatsAppRelayHostError.invalidMessage
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        let count = min(maxChunkBytes, total - offset)
        guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else {
            throw WhatsAppRelayHostError.invalidMessage
        }
        let ext = url.pathExtension
        let filename = url.lastPathComponent
        let defaultMime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        return MessagingRelayMediaPayload(
            filename: filename,
            mimeType: defaultMime,
            dataBase64: chunk.base64EncodedString(),
            offset: offset,
            totalBytes: total
        )
    }

    private static nonisolated func encodeMediaFile(at url: URL, maxBytes: Int) throws -> MessagingRelayMediaPayload {
        let raw = try Data(contentsOf: url)
        let ext = url.pathExtension
        let filename = url.lastPathComponent
        let defaultMime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"

        if raw.count <= maxBytes {
            return MessagingRelayMediaPayload(
                filename: filename,
                mimeType: defaultMime,
                dataBase64: raw.base64EncodedString()
            )
        }

        guard let source = CGImageSourceCreateWithData(raw as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw WhatsAppRelayHostError.invalidMessage
        }

        for maxPixel in [1600, 1200, 800] {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) ?? cgImage
            for quality in [0.78, 0.58, 0.4] {
                let output = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
                    continue
                }
                CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                if CGImageDestinationFinalize(destination), output.length <= maxBytes {
                    let jpegData = output as Data
                    let stem = url.deletingPathExtension().lastPathComponent
                    return MessagingRelayMediaPayload(
                        filename: (stem.isEmpty ? "media" : stem) + ".jpg",
                        mimeType: "image/jpeg",
                        dataBase64: jpegData.base64EncodedString()
                    )
                }
            }
        }

        throw WhatsAppRelayHostError.invalidMessage
    }
}
#endif

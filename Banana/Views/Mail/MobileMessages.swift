#if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import Combine
import CoreImage.CIFilterBuiltins
import MobileWhatsAppBridge
import SwiftUI
import QuickLook
import ImageIO
import PhotosUI
import UniformTypeIdentifiers

private actor MobileWhatsAppTransport {
    struct Request: Encodable {
        let op: String
        var directory = ""
        var deviceLabel: String?
        var phone = ""
        var owner = ""
        var chat = ""
        var text = ""
        var message = ""
        var limit = 100
        var unread = false
        var options: [String] = []
        var mentions: [String] = []
        var file = ""
        var mime = ""
        var quote = ""
        var quoteSender = ""
        var quoteText = ""
        var destination = ""
    }

    func timeline(_ reader: inout WhatsAppInbox.HistoryReader, names: WhatsAppNames) throws -> WhatsAppInbox.Timeline? {
        try Task.checkCancellation()
        let data = try Self.execute(.init(op: reader.anchor == nil ? "history" : "context", chat: reader.chat,
                                          message: reader.anchor ?? "", limit: reader.limit))
        try Task.checkCancellation()
        let store = URL.applicationSupportDirectory.appending(path: "WhatsApp")
        return try reader.update(data, names: names, repair: WhatsAppHistoryRepair(store: store)) { directory, ids in
            let aliases = try directory.mergePairs(Self.execute(.init(op: "identities", options: Array(ids))))
            guard let contacts = WhatsAppSessionContacts.available(database: store.appending(path: "session.db"),
                                                                    owner: names.linkedJID, identities: ids.union(aliases)) else { return false }
            directory.mergeProfiles(contacts)
            return true
        }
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
        if request.op == "send" { return data }
        struct Receipt: Decodable { let success: Bool; let error: String? }
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard receipt.success else { throw NSError(domain: "WhatsApp", code: 1, userInfo: [NSLocalizedDescriptionKey: receipt.error ?? "WhatsApp could not complete this action."]) }
        return data
    }
}

@MainActor final class MobileWhatsApp: ObservableObject {
    static let shared = MobileWhatsApp()
    enum Destination: Equatable {
        case chat(WhatsAppChat, String?), mail(MailConversationID), mailResults(String)
    }
    @Published var destination: Destination?
    @Published var pendingPrivateReply: (chatJID: String, context: WhatsAppPrivateReplyContext)?
    let relayClient = MobileWhatsAppRelayClient.shared
    #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
    @Published private(set) var historyStatus = ""
    private var hubArchiveTask: Task<Bool, Never>?
    private var hubArchiveGeneration = 0
    private var hubArchiveJournal = (started: false, caughtUp: false, pause: "")
    private var hubArchivePace: WhatsAppArchivePace?
    private var hubRecentDeclinedUntil = Date.distantPast

    private var hubRecentPlan: [String]? {
        guard relayClient.liveStateAt != nil, hubRecentDeclinedUntil <= Date(), let chats = relayClient.state?.chats else { return nil }
        return WhatsAppArchiveRecent.plan(chats.map { .init(jid: $0.jid, unread: $0.unread, lastMessageMS: $0.lastMessageMS) }, now: Date())
    }

    private var hubArchiveFailures = 0
    private var hubArchiveMeasured = (messages: 0, seconds: 0.0)

    private func showBackfill(_ progress: WhatsAppArchiveProgress?, paused: Bool) {
        guard let progress else { return }
        let rate = hubArchiveMeasured.seconds > 0 ? Double(hubArchiveMeasured.messages) / hubArchiveMeasured.seconds : nil
        let line = WhatsAppArchiveStatus.line(left: progress.left, rate: rate, caughtUp: progress.caughtUp, paused: paused)
        if MessagesBackfill.shared.line != line { MessagesBackfill.shared.line = line }
    }

    func backfillPause(more: Bool) -> Int {
        guard isUsingMacHub else { return more ? 1 : 60 }
        if hubArchiveFailures > 0 { return WhatsAppArchivePace.retry(after: hubArchiveFailures) }
        guard let hubArchivePace else { return more ? 1 : 60 }
        return hubArchivePace.pause(more: more)
    }

    private func backfillHubArchive() async -> Bool {
        if relayClient.ownerJID == nil || relayClient.liveStateAt == nil { await relayClient.refreshFromMac() }
        historyStatus = relayClient.statusLabel
        let link = DesktopAssistantLink.shared
        guard link.isPaired, isUsingMacHub else { return false }
        if let hubArchiveTask { return await hubArchiveTask.value }
        let generation = hubArchiveGeneration
        let requestedOwner = hubArchiveOwner
        let requestedAccount = relayClient.state?.accountID
        let task = Task { @MainActor [weak self] () -> Bool in
            guard let self else { return false }
            let time = AppBackgroundTask(named: "WhatsApp history") { [weak self] in self?.hubArchiveTask?.cancel() }
            defer { time.end() }
            do {
                guard let store = try await self.prepareHubArchive(), generation == self.hubArchiveGeneration else { return false }
                if !self.hubArchiveJournal.started {
                    self.hubArchiveJournal.started = true
                    let saved = WhatsAppArchiveProgress.load(Self.hubArchiveFile)
                    PlaybackDiagnostics.shared.log("💬 archive", "starting, \(saved?.delivered ?? 0) messages so far, \(saved?.caughtUp == true ? "caught up" : "walking")")
                }
                while true {
                    let began = ContinuousClock.now
                    let walk = try await link.walkWhatsAppArchive(owner: store.owner, directory: store.folder, recent: self.hubRecentPlan) {
                        generation == self.hubArchiveGeneration && self.hubArchiveOwner == store.owner
                    }
                    guard generation == self.hubArchiveGeneration, self.hubArchiveOwner == store.owner,
                          requestedAccount == self.relayClient.state?.accountID else { return false }
                    self.hubArchiveFailures = 0
                    self.relayClient.setHistoryPaused(false)
                    self.noteHubArchive(walk.pass, pace: walk.pace, duration: began.duration(to: .now))
                    guard walk.pass.more, UIApplication.shared.applicationState != .active else { return walk.pass.more }
                    try await Task.sleep(for: .seconds(walk.pace.pause(more: true)))
                    guard generation == self.hubArchiveGeneration else { return false }
                }
            } catch {
                let reason = error is CancellationError || Task.isCancelled ? "" : error.localizedDescription
                if !reason.isEmpty, generation == self.hubArchiveGeneration, requestedOwner != nil,
                   requestedOwner == self.hubArchiveOwner, requestedAccount == self.relayClient.state?.accountID {
                    self.hubArchiveFailures += 1
                    self.relayClient.setHistoryPaused(true)
                    self.showBackfill(self.hubArchive ?? WhatsAppArchiveProgress.load(Self.hubArchiveFile), paused: true)
                    if self.hubArchiveJournal.pause != reason {
                        self.hubArchiveJournal.pause = reason
                        PlaybackDiagnostics.shared.log("💬 archive", "paused: \(reason), next try in \(WhatsAppArchivePace.retry(after: self.hubArchiveFailures)) s")
                    }
                }
                return false
            }
        }
        hubArchiveTask = task
        let more = await task.value
        if generation == hubArchiveGeneration { hubArchiveTask = nil }
        return more
    }

    private func noteHubArchive(_ pass: WhatsAppArchivePass, pace: WhatsAppArchivePace, duration: Duration) {
        hubArchive = pass.progress
        hubArchiveJournal.pause = ""
        if pass.delivered > 0 {
            hubArchiveMeasured.messages += pass.delivered
            hubArchiveMeasured.seconds += Double(WhatsAppSyncJournal.milliseconds(duration)) / 1_000 + Double(pace.pause(more: true))
        }
        showBackfill(pass.progress, paused: false)
        if hubArchivePace != pace {
            hubArchivePace = pace
            PlaybackDiagnostics.shared.log("💬 archive", "pace \(pace.rawValue): \(pace.requests) requests a pass, \(WhatsAppPeerArchive.rows(pace.rows)) rows a request, \(pace.pause(more: true)) s between passes")
        }
        if pass.delivered > 0 || pass.removed > 0 || pass.restarted || pass.switched {
            PlaybackDiagnostics.shared.log("💬 archive", "pass: \(pass.delivered) messages and \(pass.removed) removals in \(pass.requests) requests, \(WhatsAppSyncJournal.pace(delivered: pass.delivered, duration: duration)), \(pass.progress.delivered) so far, \(pass.progress.sources.count) Mac archives\(pass.restarted ? ", position expired" : "")\(pass.switched ? ", another Mac answered" : "")")
        }
        if pass.recentDeclined {
            hubRecentDeclinedUntil = Date().addingTimeInterval(WhatsAppArchiveRecent.declinedPause)
            PlaybackDiagnostics.shared.log("💬 archive", "recent declined by this Mac's build, walking as before")
        }
        let planned = pass.progress.current.flatMap { pass.progress.sources[$0]?.recent }
        if pass.recentRequests > 0 {
            PlaybackDiagnostics.shared.log("💬 archive", WhatsAppSyncJournal.recentPass(
                chats: pass.recentChats, messages: pass.recentDelivered, requests: pass.recentRequests,
                left: planned?.pending.count ?? 0, duration: duration))
        }
        if pass.recentFinished, let planned {
            let now = ContinuousClock.now
            PlaybackDiagnostics.shared.log("💬 archive", WhatsAppSyncJournal.recentComplete(
                chats: planned.chats, messages: planned.delivered,
                sinceState: relayClient.liveStateAt.map { $0.duration(to: now) },
                sinceStart: relayClient.startedAt.map { $0.duration(to: now) }))
        }
        if pass.progress.caughtUp != hubArchiveJournal.caughtUp {
            hubArchiveJournal.caughtUp = pass.progress.caughtUp
            if pass.progress.caughtUp {
                PlaybackDiagnostics.shared.log("💬 archive", "caught up, \(pass.progress.delivered) messages")
            }
        }
    }

    func backfill() async -> Bool {
        guard isAccessAllowed else { return false }
        guard hasSavedSession else { return await backfillHubArchive() }
        let link = DesktopAssistantLink.shared
        guard link.isPaired else { historyStatus = "Pair a Mac in Desktop Link"; return false }
        do {
            let more = try await link.backfillWhatsApp()
            historyStatus = more ? "Importing history" : "Up to date with paired Mac"
            MessagesBackfill.shared.line = WhatsAppArchiveStatus.line(left: nil, rate: nil, caughtUp: !more, paused: false)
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
    @Published private(set) var status = Status() {
        didSet { if status.Online && !oldValue.Online { readChanges.retryWaiting() } }
    }
    @Published private(set) var directStatus = Status()
    @Published var error: String?
    @Published var setup = false
    private struct Inbox: Equatable, Sendable {
        var owner: String?
        var viaRelay = false
        var chats = [WhatsAppChat]()
        var previews = [String: WhatsAppChatPreview]()
        var book = WhatsAppPreviewBook()
        var names = WhatsAppNames()
        var unreadChats: [WhatsAppChat]?
        var moreChats = false
        var moreUnreadChats = false

        func summary(for chat: WhatsAppChat, pending: [WhatsAppPendingMessage]) -> MessagesChatSummary {
            let shown = WhatsAppChatPreview.latest(previews[names.key(chat.jid)], pending: pending)
            return MessagesChatSummary(
                jid: chat.jid,
                title: names.title(chat),
                preview: shown?.text ?? "",
                lastDate: shown?.date ?? chat.last_message_ts,
                isUnread: chat.unread,
                isArchived: chat.archived,
                isGroup: chat.kind == "group",
                isDraft: false,
                unreadCount: chat.unread_count
            )
        }
    }

    @Published private var inbox = Inbox()
    private var activeInbox: Inbox {
        guard isAccessAllowed, let owner = inbox.owner else { return Inbox() }
        let current = inbox.viaRelay ? relayClient.ownerJID : (directStatus.linked_jid ?? savedLinkedJID)
        return owner == current ? inbox : Inbox()
    }
    var chats: [WhatsAppChat] { activeInbox.chats }
    var names: WhatsAppNames { activeInbox.names }

    private func publish(_ next: Inbox) {
        if next.viaRelay || next.owner == nil || (inbox.owner != nil && inbox.owner != next.owner) {
            cancelPreviewHydration()
        }
        if next.viaRelay || next.owner == nil { contactRefresh = nil }
        guard inbox != next else { return }
        inbox = next
        chatsSubject.send()
    }

    private var listLimit = 50
    private var contactRefresh: WhatsAppInbox.ContactRefresh?
    private var previewHydrationTask: Task<Void, Never>?
    private var previewHydrationGeneration = 0

    private func cancelPreviewHydration() {
        previewHydrationGeneration += 1
        previewHydrationTask?.cancel()
        previewHydrationTask = nil
    }
    private static let legacyOwnerKey = "whatsapp.mobile.legacyDraftOwner"
    private static let outboxKey = "whatsapp.mobile.outbox.v1"
    @Published private(set) var outbox: WhatsAppOutbox = {
        guard let data = UserDefaults.standard.data(forKey: outboxKey),
              var decoded = try? JSONDecoder().decode(WhatsAppOutbox.self, from: data) else {
            return WhatsAppOutbox()
        }
        decoded.markInterruptedAsUnconfirmed()
        return decoded
    }() {
        didSet {
            guard outbox.items != oldValue.items else { return }
            chatsSubject.send()
            stagedMedia.release(before: oldValue.items.map(\.attachmentPath), after: outbox.items.map(\.attachmentPath))
        }
    }
    let stagedMedia = WhatsAppStagedMedia(root: URL.applicationSupportDirectory.appending(path: "WhatsApp", directoryHint: .isDirectory)
        .appending(path: "outbox", directoryHint: .isDirectory))
    let composerDrafts = WhatsAppComposerDraftStore()
    @Published private(set) var sendCompletionRevision = 0
    private let outboxQueue = WhatsAppOutboxQueue()
    private let chatsSubject = PassthroughSubject<Void, Never>()
    private let readChanges = WhatsAppReadChanges(file: AppSupport.directory.appending(path: "pending-whatsapp-reads.json"),
                                                  journal: { PlaybackDiagnostics.shared.log("💬 read", $0) })
    private let transport = MobileWhatsAppTransport()
    private var cancellables: Set<AnyCancellable> = []
    private var accessObservation: AnyCancellable?
    private var isAccessAllowed: Bool { FeatureAccessStore.shared.whatsAppAvailable }
    private var opened = false
    @Published private(set) var directLinking = false
    @Published private(set) var hasSavedSession = false
    @Published private(set) var hasCheckedDirectStatus = false
    @Published private(set) var isPairedToMac = false
    private var linkTime: UIBackgroundTaskIdentifier = .invalid

    private static var whatsAppFolder: URL {
        URL.applicationSupportDirectory.appending(path: "WhatsApp")
    }

    private static var linkedMarkerURL: URL {
        whatsAppFolder.appending(path: "linked")
    }

    private static var sessionDatabaseURL: URL {
        whatsAppFolder.appending(path: "session.db")
    }

    #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
    private static var hubArchiveFile: URL { WhatsAppArchiveProgress.file(in: whatsAppFolder) }
    private var hubArchive: WhatsAppArchiveProgress?

    private var hubArchiveOwner: String? {
        guard isAccessAllowed, isUsingMacHub, !directLinking, savedLinkedJID == nil,
              let owner = relayClient.ownerJID.map(WhatsAppNames.userIdentity), owner.hasSuffix("@s.whatsapp.net") else { return nil }
        return owner
    }

    private func prepareHubArchive() async throws -> (owner: String, folder: URL)? {
        guard hubArchiveOwner != nil else { return nil }
        try await open()
        if !hasCheckedDirectStatus { _ = try await refreshDirectStatus(resumingIfNeeded: true) }
        guard let owner = hubArchiveOwner, !directStatus.Linked else { return nil }
        let folder = Self.whatsAppFolder
        let foreign: Bool
        if let saved = WhatsAppArchiveProgress.load(Self.hubArchiveFile) {
            foreign = saved.owner != owner
        } else {
            let archive = WhatsAppPeerArchive(directory: folder, receiver: owner)
            foreign = try await Task.detached(priority: .utility) { try archive.holdsMessages() }.value
        }
        if foreign {
            guard hubArchiveOwner == owner else { return nil }
            try await removeHubArchive()
            try await open()
            guard hubArchiveOwner == owner else { return nil }
        }
        return (owner, folder)
    }

    private func removeHubArchive() async throws {
        let store = WhatsAppPeerArchive(directory: Self.whatsAppFolder)
        guard savedLinkedJID == nil, !directStatus.Linked,
              try await Task.detached(priority: .utility, operation: { try store.linkedDevices() }).value == 0 else { return }
        _ = try await transport.run(.init(op: "unlink", directory: Self.whatsAppFolder.path(percentEncoded: false)))
        try? FileManager.default.removeItem(at: Self.hubArchiveFile)
        hubArchive = nil
        MessagesBackfill.shared.line = nil
        opened = false
        hasCheckedDirectStatus = false
    }

    func discardHubArchive() async {
        guard savedLinkedJID == nil else { return }
        let store = WhatsAppPeerArchive(directory: Self.whatsAppFolder)
        let held = await Task.detached(priority: .utility) { (try? store.holdsMessages()) ?? false }.value
        guard held || FileManager.default.fileExists(atPath: Self.hubArchiveFile.path(percentEncoded: false)) else { return }
        hubArchiveGeneration += 1
        hubArchiveFailures = 0
        relayClient.setHistoryPaused(false)
        let running = hubArchiveTask
        hubArchiveTask = nil
        running?.cancel()
        _ = await running?.value
        try? await removeHubArchive()
        if hubArchiveJournal.started {
            hubArchiveJournal = (false, false, "")
            PlaybackDiagnostics.shared.log("💬 archive", "removed")
        }
    }

    private func holdHubArchiveForLinking() async {
        guard savedLinkedJID == nil else { return }
        hubArchiveGeneration += 1
        hubArchiveFailures = 0
        relayClient.setHistoryPaused(false)
        let running = hubArchiveTask
        hubArchiveTask = nil
        running?.cancel()
        _ = await running?.value
        let file = Self.hubArchiveFile
        let store = WhatsAppPeerArchive(directory: Self.whatsAppFolder)
        await Task.detached(priority: .utility) {
            guard var progress = WhatsAppArchiveProgress.load(file), let top = try? store.highestRow() else { return }
            progress.copiedThrough = top
            try? progress.save(file)
        }.value
    }

    private func settleHubArchive(linked owner: String?) async {
        let file = Self.hubArchiveFile
        guard let owner = owner.map(WhatsAppNames.userIdentity), !owner.isEmpty,
              FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return }
        hubArchiveGeneration += 1
        hubArchiveFailures = 0
        relayClient.setHistoryPaused(false)
        hubArchive = nil
        MessagesBackfill.shared.line = nil
        let store = WhatsAppPeerArchive(directory: Self.whatsAppFolder)
        let kept = await Task.detached(priority: .utility) { () -> Bool? in
            guard let progress = WhatsAppArchiveProgress.load(file) else {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            let same = progress.owner == owner
            if !same {
                guard let through = progress.copiedThrough ?? (try? store.highestRow()),
                      (try? store.removeCopied(through: through)) != nil else { return nil }
            }
            try? FileManager.default.removeItem(at: file)
            return same
        }.value
        if let kept {
            PlaybackDiagnostics.shared.log("💬 archive", kept ? "kept for the linked account" : "removed for another account")
        }
    }

    private func hubArchiveProgress() async -> WhatsAppArchiveProgress? {
        guard let owner = hubArchiveOwner,
              let progress = hubArchive ?? WhatsAppArchiveProgress.load(Self.hubArchiveFile),
              progress.owner == owner, progress.started else { return nil }
        hubArchive = progress
        guard (try? await open()) != nil, hubArchiveOwner == owner else { return nil }
        return progress
    }
    #endif

    private init() {
        syncSavedSessionFromDisk()
        let staged = stagedMedia
        let kept = outbox.items.map(\.attachmentPath)
        let launched = Date()
        Task.detached(priority: .utility) { staged.sweep(keeping: kept, stagedBefore: launched) }
        isPairedToMac = isAccessAllowed && relayClient.isPairedToMac

        relayClient.$state.combineLatest(relayClient.$macReachable)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncFromRelayIfUsingHub() }
            .store(in: &cancellables)

        relayClient.$actions.combineLatest(relayClient.$threadRevisions, relayClient.$needsSyncKey)
            .dropFirst()
            .sink { [weak self] _ in
                guard let self, self.isUsingMacHub else { return }
                self.followRelayedReactions()
                self.objectWillChange.send()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: AppSettings.whatsAppCloudSyncDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
                self?.chatsSubject.send()
            }
            .store(in: &cancellables)

        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        NotificationCenter.default.publisher(for: DesktopAssistantLink.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let paired = self.isAccessAllowed && self.relayClient.isPairedToMac
                if self.isPairedToMac != paired {
                    self.isPairedToMac = paired
                }
            }
            .store(in: &cancellables)
        #endif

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

        if isAccessAllowed {
            if !hasSavedSession {
                syncFromRelayIfUsingHub()
            }
            let defaults = UserDefaults.standard
            if defaults.string(forKey: Self.legacyOwnerKey) == nil {
                defaults.set(ownerAccount ?? "", forKey: Self.legacyOwnerKey)
            }
            resumeReactions()
        }
    }

    func chatRoster(_ chat: String, owner: String) async -> [String] {
        guard owner == ownerAccount else { return [] }
        let repair = WhatsAppHistoryRepair(store: Self.whatsAppFolder)
        let roster = await Task.detached(priority: .utility) { repair.participantIDs(in: chat) }.value
        return owner == ownerAccount && !Task.isCancelled ? roster : []
    }

    func mentionMembers(in chat: String, senders: [String]) async -> [String] {
        let repair = WhatsAppHistoryRepair(store: Self.whatsAppFolder)
        let roster = await Task.detached(priority: .utility) { repair.participantIDs(in: chat) }.value
        let names = names
        let members = Set((roster.isEmpty ? senders : roster).map { names.key($0) })
            .filter { ($0.hasSuffix("@lid") || $0.hasSuffix("@s.whatsapp.net")) && $0 != names.linkedJID }
        return members.sorted { names.person($0, suggested: "").localizedStandardCompare(names.person($1, suggested: "")) == .orderedAscending }
    }

    private var draftRefresh: Task<Void, Never>?

    private func draftIndex(owner: String) -> [String: WhatsAppChat] {
        let key = "whatsappMobileDraftChats:" + owner
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: WhatsAppChat].self, from: data)) ?? [:]
    }

    static func draftKey(owner: String, chat: String) -> String {
        "whatsappMobileDraft:" + MessagingSyncAdapter.threadRecordID(ownerJID: owner, chatJID: chat)
    }

    private func draftPreview(owner: String, chat: String) -> String? {
        let saved = UserDefaults.standard.string(forKey: Self.draftKey(owner: owner, chat: chat))
            ?? legacyDraft(owner: owner, chat: chat)
        return saved.split(whereSeparator: \.isNewline).first.map(String.init)
            .flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
    }

    func noteDraftChanged(owner: String, chat: WhatsAppChat, text: String) {
        guard owner == ownerAccount else { return }
        let hasDraft = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var indexed = draftIndex(owner: owner)
        if (indexed[chat.id] != nil) != hasDraft {
            indexed[chat.id] = hasDraft ? chat : nil
            UserDefaults.standard.set(try? JSONEncoder().encode(indexed), forKey: "whatsappMobileDraftChats:" + owner)
        }
        draftRefresh?.cancel()
        draftRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self, self.ownerAccount == owner else { return }
            self.chatsSubject.send()
        }
    }

    func legacyDraft(owner: String, chat: String) -> String {
        let defaults = UserDefaults.standard
        guard !owner.isEmpty, defaults.string(forKey: Self.legacyOwnerKey) == owner else { return "" }
        return defaults.string(forKey: "whatsapp.mobile.draft." + chat) ?? ""
    }

    private func handleFeatureAccessChanged(_ allowed: Bool) {
        if allowed {
            syncSavedSessionFromDisk()
            let paired = relayClient.isPairedToMac
            if isPairedToMac != paired { isPairedToMac = paired }
            if !hasSavedSession { startHubSync() }
            chatsSubject.send()
        } else {
            cancelPreviewHydration()
            outboxQueue.cancelAll()
            endLinkTime()
            directLinking = false
            hasCheckedDirectStatus = false
            hasSavedSession = false
            if isPairedToMac { isPairedToMac = false }
            directStatus = Status()
            status = Status()
            inbox = Inbox()
            listLimit = 50
            contactRefresh = nil
            setup = false
            error = nil
            if MessagesInboxController.shared.accountScope == .whatsApp {
                MessagesInboxController.shared.accountScope = .all
            }
            chatsSubject.send()
        }
        objectWillChange.send()
    }

    private var startedChats: [String: WhatsAppChat] = [:]

    func startedChat(_ jid: String, owner: String?) -> WhatsAppChat? {
        guard let owner, owner == ownerAccount else { return nil }
        return startedChats[owner + ":" + names.key(jid)]
    }

    func openDirectChat(for jid: String, name: String, besides open: String?) -> (() -> Void)? {
        let canonical = names.key(jid)
        guard isAccessAllowed, let owner = ownerAccount, EntityReference.isWhatsAppPerson(canonical),
              open.map(names.key) != canonical else { return nil }
        let existing = chats.first { $0.kind == "dm" && names.key($0.jid) == canonical }
        let peer = existing ?? WhatsAppChat(jid: canonical, name: names.person(canonical, suggested: name), kind: "dm",
                                            last_message_ts: Date(), archived: false, unread: false)
        return { [weak self] in
            guard let self, self.isAccessAllowed, self.ownerAccount == owner else { return }
            if existing == nil { self.startedChats[owner + ":" + canonical] = peer }
            if MessagesInboxController.shared.accountScope == .email {
                MessagesInboxController.shared.accountScope = .all
            }
            self.destination = .chat(peer, nil)
        }
    }

    var isUsingMacHub: Bool { !hasSavedSession }
    var directSessionLinked: Bool { isAccessAllowed && hasSavedSession && directStatus.Linked }
    var canSendNow: Bool { isAccessAllowed && (status.Online || (isUsingMacHub && isLinked && AppSettings.currentWhatsAppCloudSyncEnabled)) }

    func relayThreadRevision(for chatJID: String) -> Int {
        guard isAccessAllowed else { return 0 }
        return relayClient.threadRevision(for: chatJID)
    }

    func queuedActions(for chatJID: String) -> [MessagingRelayAction] {
        guard isAccessAllowed, isUsingMacHub else { return [] }
        return relayClient.queuedActions(for: chatJID)
    }

    func cancelQueuedAction(id: String) {
        guard isAccessAllowed else { return }
        relayClient.cancelAction(id: id)
    }

    func retryQueuedAction(id: String) async {
        guard isAccessAllowed else { return }
        do {
            try await relayClient.retryAction(id: id)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func startHubSync() {
        guard isAccessAllowed, isUsingMacHub else { return }
        relayClient.start()
        syncFromRelayIfUsingHub()
    }

    private func syncFromRelayIfUsingHub() {
        guard isAccessAllowed, isUsingMacHub else { return }
        if !directLinking {
            var next = Status()
            next.linked_jid = relayClient.ownerJID
            next.Linked = relayClient.hasLinkedMac
            next.Online = relayClient.macOnline
            if status != next { status = next }
        }
        guard let owner = relayClient.ownerJID else { publish(Inbox()); return }
        publish(Inbox(owner: owner, viaRelay: true, chats: relayClient.chats, previews: relayClient.previews, names: relayClient.names))
    }

    private var hasDirectStoreFiles: Bool {
        FileManager.default.fileExists(atPath: Self.sessionDatabaseURL.path(percentEncoded: false))
    }

    private var savedLinkedJID: String? {
        guard let raw = try? String(contentsOf: Self.linkedMarkerURL, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func syncSavedSessionFromDisk() {
        let saved = isAccessAllowed && savedLinkedJID != nil
        if hasSavedSession != saved { hasSavedSession = saved }
    }

    private func writeLinkedMarkerFallback(_ owner: String?) {
        guard let owner = owner?.trimmingCharacters(in: .whitespacesAndNewlines), !owner.isEmpty else { return }
        guard savedLinkedJID != owner else { return }
        try? Data(owner.utf8).write(to: Self.linkedMarkerURL, options: .atomic)
    }

    private func endLinkTime() {
        if linkTime != .invalid { UIApplication.shared.endBackgroundTask(linkTime); linkTime = .invalid }
    }

    func open() async throws {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        guard !opened else { return }
        var folder = Self.whatsAppFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let label = WhatsAppDeviceLabel.make(UIDevice.current.name)
        _ = try await transport.run(.init(op: "open", directory: folder.path(percentEncoded: false), deviceLabel: label))
        _ = try await transport.run(.init(op: "resume"))
        opened = true
    }

    func resume() async throws {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        try await open()
        _ = try await transport.run(.init(op: "resume"))
    }

    func recoverDirectSessionIfPresent() async {
        guard isAccessAllowed else { return }
        syncSavedSessionFromDisk()
        guard hasSavedSession || hasDirectStoreFiles else { return }
        _ = try? await refreshDirectStatus(resumingIfNeeded: true)
    }

    @discardableResult
    private func refreshDirectStatus(resumingIfNeeded: Bool) async throws -> Data {
        try await open()
        struct Response: Decodable { let data: Status }
        let statusData = try await transport.run(.init(op: "status"))
        let next = try JSONDecoder().decode(Response.self, from: statusData).data
        hasCheckedDirectStatus = true
        if next.Linked {
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            await settleHubArchive(linked: next.linked_jid)
            #endif
            writeLinkedMarkerFallback(next.linked_jid)
        }
        syncSavedSessionFromDisk()
        let transition = WhatsAppDirectLinkTransition.evaluate(
            linked: next.Linked,
            online: next.Online,
            phase: next.Phase,
            hasSavedSession: hasSavedSession,
            wasDirectLinking: directLinking,
            allowResume: resumingIfNeeded
        )
        if transition.endBackgroundTask { endLinkTime() }
        if directLinking != transition.keepDirectLinking {
            directLinking = transition.keepDirectLinking
        }
        if transition.shouldResume {
            _ = try? await transport.run(.init(op: "resume"))
        }
        if directStatus != next {
            directStatus = next
            contactRefresh = nil
        }
        if transition.shouldAdoptStatus {
            if status != next { status = next }
        } else {
            syncFromRelayIfUsingHub()
        }
        if inbox.owner != nil && (inbox.owner != ownerAccount || (inbox.viaRelay && !isUsingMacHub)) {
            listLimit = 50
            publish(Inbox())
        }
        return statusData
    }

    @discardableResult func refreshStatus() async throws -> Data {
        guard isAccessAllowed else { return Data() }
        syncSavedSessionFromDisk()
        if isUsingMacHub && !directLinking {
            if hasDirectStoreFiles && !hasCheckedDirectStatus {
                let data = try await refreshDirectStatus(resumingIfNeeded: true)
                if !isUsingMacHub { return data }
            }
            relayClient.start()
            await relayClient.ensureSyncKeyAndRefresh()
            return Data()
        }
        return try await refreshDirectStatus(resumingIfNeeded: !directLinking)
    }

    func refresh(unread: Bool, limit: Int, polling: Bool = false) async throws {
        guard isAccessAllowed else { return }
        if isUsingMacHub {
            relayClient.start()
            await relayClient.refreshFromMac()
            return
        }
        let statusData = try await refreshStatus()
        guard let owner = ownerAccount, !isUsingMacHub else { return }
        let requested = max(listLimit, limit)
        cancelPreviewHydration()
        let generation = previewHydrationGeneration
        let (page, contacts) = try await directInbox(owner: owner, statusData: statusData, unread: unread,
                                                     requested: requested, limit: polling ? limit : requested,
                                                     current: activeInbox, previous: contactRefresh)
        guard !Task.isCancelled, isAccessAllowed, !isUsingMacHub, generation == previewHydrationGeneration,
              owner == ownerAccount, requested >= listLimit else { return }
        contactRefresh = contacts
        publish(page)
        hydratePreviews(for: page)
    }

    private func hydratePreviews(for page: Inbox) {
        cancelPreviewHydration()
        guard let owner = page.owner, !page.viaRelay else { return }
        let listed = page.chats + (page.unreadChats ?? [])
        let directory = page.names
        let snapshot = page.book
        guard !snapshot.unresolved(listed, names: directory).isEmpty else { return }
        let generation = previewHydrationGeneration
        let transport = transport
        previewHydrationTask = Task.detached(priority: .utility) { [weak self] in
            await snapshot.histories(listed, names: directory) { chat in
                try WhatsAppInbox.records(await transport.run(.init(op: "history", chat: chat.jid, limit: Self.previewHistoryLimit)))
            } onBatch: { @MainActor [weak self] batch in
                self?.applyHydratedPreviews(batch, owner: owner, generation: generation)
            }
            await MainActor.run { [weak self] in
                guard let self, self.previewHydrationGeneration == generation else { return }
                self.previewHydrationTask = nil
            }
        }
    }

    private func applyHydratedPreviews(_ batch: [WhatsAppPreviewBook.ChatHistory], owner: String, generation: Int) {
        guard isAccessAllowed, !isUsingMacHub, previewHydrationGeneration == generation,
              ownerAccount == owner, inbox.owner == owner, !inbox.viaRelay, !batch.isEmpty else { return }
        var next = inbox
        next.book.absorb(batch, names: next.names)
        let listed = next.chats + (next.unreadChats ?? [])
        next.previews = next.book.previews(listed, names: next.names)
        publish(next)
    }

    private nonisolated func directInbox(owner: String, statusData: Data, unread: Bool, requested: Int,
                                        limit: Int, current: Inbox, previous: WhatsAppInbox.ContactRefresh?) async throws
        -> (Inbox, WhatsAppInbox.ContactRefresh) {
        try Task.checkCancellation()
        let now = ContinuousClock.now
        let pollLimit = previous?.pollLimit(owner: owner, requested: requested, limit: limit, at: now) ?? requested
        let all = try await WhatsAppInbox.refreshChatPage(requested: requested, limit: pollLimit,
                                                         previous: current.chats, hasMore: current.moreChats) { count in
            try await transport.run(.init(op: "chats", limit: count))
        }
        let filtered = unread ? try await WhatsAppInbox.refreshChatPage(
            requested: requested, limit: pollLimit, previous: current.unreadChats, hasMore: current.moreUnreadChats
        ) { count in
            try await transport.run(.init(op: "chats", limit: count, unread: true))
        } : nil
        try Task.checkCancellation()
        let data = try await transport.run(.init(op: "recent", limit: pollLimit))
        var directory = current.names
        try directory.setLinkedAccount(statusData)
        let records = try WhatsAppInbox.records(data)
        let ids = WhatsAppInbox.identities(records).union(all.chats.map(\.jid)).union(filtered?.chats.map(\.jid) ?? [])
        try Task.checkCancellation()
        var contacts: WhatsAppInbox.ContactRefresh
        if let previous, previous.covers(owner: owner, identities: ids, at: now) {
            contacts = previous
        } else {
            let aliases = try directory.mergePairs(await transport.run(.init(op: "identities", options: Array(ids))))
            let database = URL.applicationSupportDirectory.appending(path: "WhatsApp/session.db")
            directory.mergeProfiles(WhatsAppSessionContacts.read(database: database, owner: directory.linkedJID, identities: ids.union(aliases)))
            contacts = WhatsAppInbox.ContactRefresh(owner: owner, identities: ids, checkedAt: now)
        }
        contacts.expandedAt = pollLimit == requested ? now : previous?.expandedAt
        directory.rememberSenders(records)
        let listed = all.chats + (filtered?.chats ?? [])
        var book = current.owner == owner && !current.viaRelay ? current.book : WhatsAppPreviewBook()
        book.absorb(recent: records, complete: records.count < pollLimit, chats: listed, names: directory)
        let page = Inbox(owner: owner, chats: all.chats, previews: book.previews(listed, names: directory), book: book, names: directory,
                         unreadChats: filtered?.chats, moreChats: all.hasMore, moreUnreadChats: filtered?.hasMore ?? false)
        return (page, contacts)
    }

    nonisolated static let previewHistoryLimit = 50

    func link(_ phone: String) async {
        guard isAccessAllowed else { return }
        directLinking = true
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        await holdHubArchiveForLinking()
        #endif
        do {
            try await open()
            if !phone.isEmpty && linkTime == .invalid {
                linkTime = UIApplication.shared.beginBackgroundTask(withName: "WhatsApp pairing") { [weak self] in self?.endLinkTime() }
            }
            _ = try await transport.run(.init(op: "link", phone: phone))
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func cancelLink() async {
        endLinkTime()
        let wasDirectLinking = directLinking
        if wasDirectLinking || opened {
            _ = try? await transport.run(.init(op: "cancelLink"))
        }
        if wasDirectLinking {
            _ = try? await refreshDirectStatus(resumingIfNeeded: true)
        }
        if !directSessionLinked {
            directLinking = false
        }
        syncSavedSessionFromDisk()
        if directSessionLinked {
            Task { [weak self] in
                try? await self?.refresh(unread: false, limit: 50)
            }
        } else if isUsingMacHub {
            syncFromRelayIfUsingHub()
        }
    }

    func searchMessages(_ query: String, limit: Int, cursor: String?) async throws -> (messages: [WhatsAppText], cursor: String?) {
        guard isAccessAllowed else { return ([], nil) }
        if isUsingMacHub {
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            if let progress = await hubArchiveProgress() {
                let transport = transport
                return try await relayClient.search(query, limit: limit, cursor: cursor, archive: .init(complete: progress.complete) { position in
                    let data = try await transport.run(.init(op: "search", text: query, message: position ?? "", limit: limit))
                    return (try WhatsAppInbox.records(data), try WhatsAppInbox.cursor(data))
                })
            }
            #endif
            return try await relayClient.search(query, limit: limit, cursor: cursor)
        }
        let data = try await transport.run(.init(op: "search", text: query, message: cursor ?? "", limit: limit))
        return (try WhatsAppInbox.records(data), try WhatsAppInbox.cursor(data))
    }

    func history(_ reader: inout WhatsAppInbox.HistoryReader) async throws -> WhatsAppInbox.Timeline? {
        guard ownerAccount == reader.owner else { throw MobileWhatsAppRelayError.unavailable }
        if isUsingMacHub {
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            if let progress = await hubArchiveProgress() {
                let held: WhatsAppInbox.Timeline?
                do {
                    held = try await transport.timeline(&reader, names: names) ?? reader.cachedTimeline
                } catch {
                    held = nil
                }
                guard ownerAccount == reader.owner, isUsingMacHub else { throw MobileWhatsAppRelayError.unavailable }
                return try await relayClient.history(reader.chat, limit: reader.limit, anchor: reader.anchor,
                                                     archive: held, archiveComplete: progress.complete)
            }
            #endif
            return try await relayClient.history(reader.chat, limit: reader.limit, anchor: reader.anchor)
        }
        try await open()
        try Task.checkCancellation()
        guard ownerAccount == reader.owner, !isUsingMacHub else { throw MobileWhatsAppRelayError.unavailable }
        return try await transport.timeline(&reader, names: names)
    }

    func chat(_ id: String) async throws -> WhatsAppChat {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        struct Response: Decodable { let data: WhatsAppChat }
        if isUsingMacHub {
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            if let known = try? relayClient.chat(id) { return known }
            guard await hubArchiveProgress() != nil else { throw MobileWhatsAppRelayError.unavailable }
            let held = try await transport.run(.init(op: "chat", chat: id))
            guard isUsingMacHub else { throw MobileWhatsAppRelayError.unavailable }
            let archived = JSONDecoder()
            archived.dateDecodingStrategy = .iso8601
            return try archived.decode(Response.self, from: held).data
            #else
            return try relayClient.chat(id)
            #endif
        }
        let data = try await transport.run(.init(op: "chat", chat: id))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Response.self, from: data).data
    }

    func media(_ row: WhatsAppText, recover: Bool = false) async throws -> URL {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        if isUsingMacHub {
            return try await relayClient.media(row, recover: recover)
        }
        struct Result: Decodable { let data: String }
        let data = try await transport.run(.init(op: "media", chat: row.ChatJID, message: row.id))
        let raw = URL(filePath: try JSONDecoder().decode(Result.self, from: data).data)
        let mime = row.MimeType
        return await Task.detached(priority: .userInitiated) { WhatsAppMediaFile.linked(raw, mimeType: mime) }.value
    }

    private func react(_ emoji: String, to messageID: String, sender: String, in chat: String) async throws -> MobileWhatsAppDelivery {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        if isUsingMacHub {
            return try await relayClient.perform(kind: .react, chatJID: chat, text: emoji, messageID: messageID, senderJID: sender)
        }
        _ = try await transport.run(.init(op: "react", chat: chat, text: emoji, message: messageID))
        return .sent(serverID: nil)
    }

    func vote(_ options: [String], on row: WhatsAppText) async throws {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        if isUsingMacHub {
            try await relayClient.perform(kind: .vote, chatJID: row.ChatJID, messageID: row.id, options: options)
            return
        }
        _ = try await transport.run(.init(op: "vote", chat: row.ChatJID, message: row.id, options: options))
    }

    func changeChat(_ chat: String, action: String) async throws {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        if isUsingMacHub {
            switch action {
            case "archive": try await relayClient.perform(kind: .archive, chatJID: chat)
            case "unarchive": try await relayClient.perform(kind: .unarchive, chatJID: chat)
            default: throw MobileWhatsAppRelayError.unavailable
            }
            return
        }
        _ = try await transport.run(.init(op: action, chat: chat))
    }

    func unreadDivider(for chat: WhatsAppChat, owner: String) -> WhatsAppInbox.UnreadDivider? {
        WhatsAppInbox.UnreadDivider(chat: chat, shownRead: readChanges.shownRead(account: owner, chat: chat.id, lastMessage: chat.last_message_ts))
    }

    func isUnread(_ chat: WhatsAppChat, owner: String) -> Bool {
        if let shownRead = readChanges.shownRead(account: owner, chat: chat.id, lastMessage: chat.last_message_ts) {
            return !shownRead
        }
        return chat.unread || (chat.unread_count ?? 0) > 0
    }

    @discardableResult
    func read(_ chat: String, through message: String?, owner: String, read isRead: Bool = true) throws -> UUID {
        guard isAccessAllowed, ownerAccount == owner else { throw MobileWhatsAppRelayError.unavailable }
        let id = try readChanges.record(WhatsAppReadChange(account: owner, chat: chat, through: message, read: isRead))
        chatsSubject.send()
        return id
    }

    private func deliverRead(_ change: WhatsAppReadChange) async throws {
        guard isAccessAllowed, let owner = ownerAccount else { throw WhatsAppReadDelivery.waiting("WhatsApp is not linked here yet.") }
        guard owner == change.account else { throw WhatsAppReadDelivery.refused("The linked WhatsApp account changed.") }
        let started = ContinuousClock.now
        if isUsingMacHub {
            do {
                let delivery = try await relayClient.perform(kind: change.read ? .read : .markUnread, chatJID: change.chat,
                                                             messageID: change.read ? change.through : nil)
                let elapsed = WhatsAppSyncJournal.milliseconds(started.duration(to: .now))
                switch delivery {
                case .sent: PlaybackDiagnostics.shared.log("💬 read", "\(change.read ? "read" : "unread") taken by Mac in \(elapsed) ms")
                case .queued: PlaybackDiagnostics.shared.log("💬 read", "\(change.read ? "read" : "unread") queued for Mac in \(elapsed) ms")
                }
            } catch MobileWhatsAppRelayError.actionFailed(let reason) {
                throw WhatsAppReadDelivery.refused(WhatsAppReadReport.withoutIdentities(reason))
            } catch {
                throw WhatsAppReadDelivery.waiting(error.localizedDescription)
            }
            return
        }
        guard status.Online else { throw WhatsAppReadDelivery.waiting("WhatsApp is offline.") }
        let identity = WhatsAppNames.userIdentity(owner)
        if change.read {
            let transport = transport
            let report = await WhatsAppRead.perform(chat: change.chat, names: names, receipts: {
                try await transport.run(.init(op: "read-receipts", owner: identity, chat: change.chat, message: change.through ?? ""))
            }, chatState: {
                if let through = change.through {
                    _ = try await transport.run(.init(op: "read", owner: identity, chat: change.chat, message: through))
                } else {
                    _ = try await transport.run(.init(op: "mark-read", chat: change.chat))
                }
            })
            PlaybackDiagnostics.shared.log("💬 read", report.journal)
            guard report.reachedWhatsApp else {
                let reason = WhatsAppReadReport.withoutIdentities(report.failure)
                throw status.Online ? WhatsAppReadDelivery.refused(reason) : WhatsAppReadDelivery.waiting(reason)
            }
        } else {
            do { _ = try await transport.run(.init(op: "mark-unread", chat: change.chat)) } catch {
                let reason = WhatsAppReadReport.withoutIdentities(error.localizedDescription)
                throw status.Online ? WhatsAppReadDelivery.refused(reason) : WhatsAppReadDelivery.waiting(reason)
            }
        }
    }

    @discardableResult
    func send(_ text: String, in chat: String, mentions: [WhatsAppMention] = [], media: (file: URL, attachment: MessagingRelayAttachment)? = nil, quoteID: String = "", quoteSender: String = "", quoteText: String = "") async throws -> MobileWhatsAppDelivery {
        guard let owner = ownerAccount else { throw MobileWhatsAppRelayError.unavailable }
        if isUsingMacHub {
            return try await relayClient.perform(
                kind: .send,
                chatJID: chat,
                text: text,
                mentions: mentions.isEmpty ? nil : mentions.map(MessagingRelayMention.init),
                media: media,
                quoteID: quoteID.isEmpty ? nil : quoteID,
                quoteSenderJID: quoteSender.isEmpty ? nil : quoteSender
            )
        }
        struct Result: Decodable {
            struct Receipt: Decodable { let serverID: String; let localCopySaved: Bool }
            let success: Bool
            let data: Receipt?
            let error: String?
        }
        let (wireText, mentionJIDs) = WhatsAppMention.outgoing(text, mentions: mentions)
        guard mentionJIDs.allSatisfy(WhatsAppMention.isValidJID) else {
            throw MobileWhatsAppRelayError.actionFailed("Invalid mention recipient.")
        }
        let mime = media.flatMap { UTType(filenameExtension: $0.file.pathExtension)?.preferredMIMEType } ?? ""
        guard let data = try? await transport.run(.init(
            op: "send",
            owner: WhatsAppNames.userIdentity(owner),
            chat: chat,
            text: wireText,
            mentions: mentionJIDs,
            file: media?.file.path(percentEncoded: false) ?? "",
            mime: mime,
            quote: quoteID,
            quoteSender: quoteSender,
            quoteText: quoteText
        )),
              let result = try? JSONDecoder().decode(Result.self, from: data) else { throw MobileWhatsAppRelayError.unconfirmed }
        if !result.success && result.data == nil {
            throw MobileWhatsAppRelayError.actionFailed(result.error ?? "WhatsApp could not send this message.")
        }
        guard let receipt = result.data, !receipt.serverID.isEmpty else { throw MobileWhatsAppRelayError.unconfirmed }
        return .sent(serverID: receipt.serverID, localCopySaved: receipt.localCopySaved)
    }

    func forward(_ message: WhatsAppText, to destinationChatJID: String) async throws {
        guard let owner = ownerAccount else { throw MobileWhatsAppRelayError.unavailable }
        if isUsingMacHub {
            _ = try await relayClient.perform(
                kind: .forward,
                chatJID: message.ChatJID,
                messageID: message.id,
                destinationChatJID: destinationChatJID
            )
            return
        }
        _ = try await transport.run(.init(
            op: "forward",
            owner: WhatsAppNames.userIdentity(owner),
            chat: message.ChatJID,
            message: message.id,
            destination: destinationChatJID
        ))
    }

    func edit(_ message: WhatsAppText, text: String) async throws {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        guard isUsingMacHub else {
            throw MobileWhatsAppRelayError.actionFailed("Editing messages requires a paired Mac.")
        }
        _ = try await relayClient.perform(
            kind: .edit,
            chatJID: message.ChatJID,
            text: text,
            messageID: message.id
        )
    }

    func revoke(_ message: WhatsAppText) async throws {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        guard isUsingMacHub else {
            throw MobileWhatsAppRelayError.actionFailed("Deleting messages for everyone requires a paired Mac.")
        }
        _ = try await relayClient.perform(
            kind: .revoke,
            chatJID: message.ChatJID,
            messageID: message.id
        )
    }

    private var outboxAccountKey: String { ownerAccount ?? "mobile" }

    private func saveOutbox() {
        if outbox.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.outboxKey)
        } else if let data = try? JSONEncoder().encode(outbox) {
            UserDefaults.standard.set(data, forKey: Self.outboxKey)
        }
    }

    func pendingMessages(in chatJID: String) -> [WhatsAppPendingMessage] {
        outbox.items(in: chatJID, account: outboxAccountKey, names: names)
    }

    @discardableResult
    func enqueueSend(_ text: String, in chatJID: String, mentions: [WhatsAppMention] = [], attachment: URL? = nil, quoteID: String = "", quoteSender: String = "", quoteAuthor: String? = nil, quoteExcerpt: String? = nil) -> WhatsAppPendingMessage? {
        guard let owner = ownerAccount else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || attachment != nil else { return nil }
        let (wire, mentionJIDs) = WhatsAppMention.outgoing(text, mentions: mentions)
        let item = WhatsAppPendingMessage(
            account: owner,
            chatJID: chatJID,
            text: text,
            wireText: wire,
            createdAt: Date(),
            quoteID: quoteID,
            quoteSender: quoteSender,
            quoteAuthor: quoteAuthor,
            quoteExcerpt: quoteExcerpt,
            attachmentPath: attachment?.path(percentEncoded: false),
            attachmentName: attachment?.lastPathComponent,
            mentionJIDs: mentionJIDs,
            mentions: mentionJIDs.isEmpty ? [] : mentions,
            status: .sending
        )
        outbox.enqueue(item)
        saveOutbox()

        var next = activeInbox
        if next.owner != owner { next = Inbox(owner: owner, viaRelay: isUsingMacHub) }
        let canonical = next.names.key(chatJID)
        if let index = next.chats.firstIndex(where: { next.names.key($0.jid) == canonical }) {
            let existing = next.chats[index]
            next.chats[index] = WhatsAppChat(
                jid: existing.jid,
                name: existing.name,
                kind: existing.kind,
                last_message_ts: max(existing.last_message_ts, item.createdAt),
                archived: existing.archived,
                unread: existing.unread,
                unread_count: existing.unread_count
            )
            next.chats.sort { $0.last_message_ts > $1.last_message_ts }
        }
        publish(next)
        outboxQueue.scheduleSend(account: item.account, chatJID: item.chatJID, names: names) { [weak self] in
            await self?.deliverPending(id: item.id)
        }
        return item
    }

    func holdReviewMedia(in chatJID: String) {
        guard Self.reviewsMedia, let owner = ownerAccount,
              !outbox.items.contains(where: { $0.chatJID == chatJID && $0.attachmentPath != nil }) else { return }
        for (index, status) in [WhatsAppPendingMessage.Status.failed, .sending].enumerated() {
            guard let file = try? stagedMedia.stage(Self.reviewPhoto(index), named: "photo-review-\(index).jpg") else { continue }
            outbox.enqueue(WhatsAppPendingMessage(account: owner, chatJID: chatJID, text: status == .sending ? "Trail map for Saturday" : "",
                                                  createdAt: Date().addingTimeInterval(Double(index)), attachmentPath: file.path(percentEncoded: false),
                                                  attachmentName: file.lastPathComponent, status: status,
                                                  errorMessage: status == .failed ? "Mac is offline" : nil))
        }
    }

    func retryPending(id: String) {
        guard isAccessAllowed, let item = outbox.items.first(where: { $0.id == id }), item.account == ownerAccount, item.canRetry else { return }
        outbox.markSending(id: id)
        saveOutbox()
        outboxQueue.scheduleSend(account: item.account, chatJID: item.chatJID, names: names) { [weak self] in
            await self?.deliverPending(id: item.id)
        }
    }

    func dismissPending(id: String) {
        outbox.remove(id: id)
        saveOutbox()
    }

    func reconcileOutbox(with messages: [WhatsAppText], in chatJID: String) {
        guard !outbox.items.isEmpty else { return }
        var next = outbox
        if next.reconcile(with: messages, in: chatJID, account: outboxAccountKey, names: names) {
            outbox = next
            saveOutbox()
        }
    }

    func reportedWaiting(in chatJID: String) -> [String] {
        pendingMessages(in: chatJID).map { ReportedConversation.waiting("message", status: $0.status.rawValue, error: $0.errorMessage) }
            + outbox.reactions(in: chatJID, account: outboxAccountKey, names: names).map {
                ReportedConversation.waiting("reaction", status: $0.isQueued ? "queued" : $0.status.rawValue, error: $0.errorMessage)
            }
    }

    func shownReactions(_ confirmed: [String: [String: String]], in chatJID: String) -> [String: [String: String]] {
        outbox.showing(confirmed, in: chatJID, account: outboxAccountKey, names: names)
    }

    func pendingReaction(to messageID: String, in chatJID: String) -> WhatsAppPendingReaction? {
        outbox.reaction(to: messageID, in: chatJID, account: outboxAccountKey, names: names)
    }

    @discardableResult
    func enqueueReaction(_ emoji: String, to row: WhatsAppText) -> WhatsAppPendingReaction? {
        guard isAccessAllowed, let owner = ownerAccount, row.canInteract else { return nil }
        let item = outbox.react(emoji, to: row.id, sender: row.SenderJID, in: row.ChatJID, account: owner, names: names)
        saveOutbox()
        outboxQueue.scheduleReaction(id: item.id, account: item.account, chatJID: item.chatJID, names: names) { [weak self] in
            await self?.deliverReaction(id: item.id)
        }
        return item
    }

    func retryReaction(id: String) {
        guard isAccessAllowed, let item = outbox.reactions.first(where: { $0.id == id }), item.account == ownerAccount, item.canRetry else { return }
        if let action = item.relayActionID { relayClient.cancelAction(id: action) }
        outbox.markReactionSending(id: id)
        saveOutbox()
        outboxQueue.scheduleReaction(id: item.id, account: item.account, chatJID: item.chatJID, names: names) { [weak self] in
            await self?.deliverReaction(id: item.id)
        }
    }

    func dismissReaction(id: String) {
        if let action = outbox.reactions.first(where: { $0.id == id })?.relayActionID { relayClient.cancelAction(id: action) }
        outbox.removeReaction(id: id)
        saveOutbox()
    }

    func reconcileReactions(_ confirmed: [String: [String: String]], in chatJID: String) {
        guard !outbox.reactions.isEmpty else { return }
        var next = outbox
        if next.reconcileReactions(with: confirmed, in: chatJID, account: outboxAccountKey, names: names) {
            outbox = next
            saveOutbox()
        }
        resumeReactions()
    }

    func resumeReactions() {
        guard isAccessAllowed, let owner = ownerAccount else { return }
        outboxQueue.resumeReactions(in: outbox, account: owner, names: names) { [weak self] item in
            await self?.deliverReaction(id: item.id)
        }
    }

    private func followRelayedReactions() {
        var next = outbox
        for item in outbox.reactions where item.isQueued {
            guard let actionID = item.relayActionID else { continue }
            if let action = relayClient.actions[actionID] {
                if action.status == .failed { next.markReactionFailed(id: item.id, message: action.error) }
            } else {
                next.markReactionSent(id: item.id, relayActionID: actionID)
            }
        }
        if next != outbox {
            outbox = next
            saveOutbox()
        }
    }

    private func deliverReaction(id: String) async {
        guard let item = outbox.reactions.first(where: { $0.id == id }), item.status == .sending,
              isAccessAllowed, item.account == ownerAccount, !Task.isCancelled else { return }
        do {
            switch try await react(item.emoji, to: item.messageID, sender: item.senderJID, in: item.chatJID) {
            case .queued(let actionID): outbox.markReactionQueued(id: id, relayActionID: actionID)
            case .sent: outbox.markReactionSent(id: id)
            }
        } catch {
            outbox.markReactionFailed(id: id, message: error.localizedDescription)
        }
        saveOutbox()
    }

    private func deliverPending(id: String) async {
        guard let item = outbox.items.first(where: { $0.id == id }), item.status == .sending else { return }
        defer {
            saveOutbox()
            sendCompletionRevision += 1
        }
        guard isAccessAllowed, item.account == ownerAccount, !Task.isCancelled else {
            outbox.markUnconfirmed(id: id)
            return
        }
        var media: (file: URL, attachment: MessagingRelayAttachment)?
        if let path = item.attachmentPath {
            guard let file = stagedMedia.current(path),
                  let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                outbox.markFailed(id: id, message: WhatsAppRelayUploadFailure.invalid.localizedDescription)
                return
            }
            media = (file, MessagingRelayAttachment(uploadID: item.id, filename: file.lastPathComponent, bytes: bytes))
        }
        do {
            switch try await send(item.text, in: item.chatJID, mentions: item.mentions, media: media,
                                  quoteID: item.quoteID, quoteSender: item.quoteSender, quoteText: item.quoteExcerpt ?? "") {
            case .queued:
                outbox.remove(id: id)
            case .sent(let serverID, let saved):
                outbox.markSent(id: id, serverID: serverID, localCopySaved: saved)
            }
        } catch MobileWhatsAppRelayError.unconfirmed {
            outbox.markUnconfirmed(id: id)
        } catch {
            outbox.markFailed(id: id, message: error.localizedDescription)
        }
    }

    func unlink() async throws {
        cancelPreviewHydration()
        let folder = Self.whatsAppFolder
        _ = try await transport.run(.init(op: "unlink", directory: folder.path(percentEncoded: false)))
        outboxQueue.cancelAll()
        outbox = WhatsAppOutbox()
        saveOutbox()
        composerDrafts.clearAll(staging: stagedMedia)
        listLimit = 50
        opened = false
        directLinking = false
        hasCheckedDirectStatus = false
        syncSavedSessionFromDisk()
        directStatus = Status()
        endLinkTime()
        status = Status()
        error = nil
        if isAccessAllowed && isUsingMacHub { syncFromRelayIfUsingHub() }
        else { publish(Inbox()) }
    }
}

struct MobileWhatsAppSettings: View {
    var showsHistoryNotice = true
    @ObservedObject private var account = MobileWhatsApp.shared
    @ObservedObject private var relay = MobileWhatsAppRelayClient.shared
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    @EnvironmentObject private var settings: AppSettings
    @State private var confirmUnlink = false
    var body: some View {
        if featureAccess.whatsAppAvailable {
            Section("WhatsApp") {
                if account.hasSavedSession {
                    if account.directStatus.Linked || !account.hasCheckedDirectStatus {
                        LabeledContent(
                            "WhatsApp account",
                            value: account.directStatus.Online
                                ? "Connected (this device)"
                                : (account.hasCheckedDirectStatus ? "Offline (this device)" : "Connecting…")
                        )
                    } else {
                        Button("Link WhatsApp") { account.setup = true }
                    }
                    Button("Disconnect WhatsApp", role: .destructive) { confirmUnlink = true }
                    #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
                    if account.status.Linked && !account.historyStatus.isEmpty { LabeledContent("History backfill", value: account.historyStatus) }
                    #endif
                } else {
                    LabeledContent("Status", value: relay.statusLabel)
                    if relay.recovery == nil, let host = relay.hostName {
                        LabeledContent("Sync Mac", value: host)
                    }
                    Toggle("Encrypted cloud sync", isOn: $settings.whatsAppCloudSyncEnabled)
                    if showsHistoryNotice && settings.whatsAppCloudSyncEnabled { CloudHistoryNotice() }
                    if let owner = account.ownerAccount {
                        LabeledContent("Account", value: owner)
                    }
                    #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
                    if account.isPairedToMac {
                        if account.relayClient.needsSyncKey {
                            Button("Sync key from Mac") { Task { _ = await account.relayClient.syncKeyFromMac() } }
                        }
                        Button("Refresh from Mac") { Task { try? await account.refresh(unread: false, limit: 50) } }
                    }
                    #endif
                    Button("Link this device directly…") { account.setup = true }
                }
            }
            .sheet(isPresented: $account.setup) { MobileWhatsAppSetup() }
            .confirmationDialog("Disconnect WhatsApp from this device?", isPresented: $confirmUnlink, titleVisibility: .visible) {
                Button("Disconnect WhatsApp", role: .destructive) {
                    Task { try? await account.unlink() }
                }
                Button("Cancel", role: .cancel) {}
            }
            .task {
                account.startHubSync()
                _ = try? await account.refreshStatus()
            }
        }
    }
}

struct MobileWhatsAppSetup: View {
    @ObservedObject var account = MobileWhatsApp.shared
    @Environment(\.dismiss) private var dismiss
    @State private var phone = ""
    var body: some View {
        NavigationStack {
            Form {
                if account.directSessionLinked { Label("WhatsApp linked directly", systemImage: "checkmark.circle") }
                else if account.directStatus.Phase == "qr" || account.directStatus.Phase == "code" {
                    Section(account.directStatus.Phase == "code" ? "In WhatsApp, choose Link with phone number instead" : "WhatsApp → Linked devices → Link a device") {
                        if account.directStatus.Phase == "code" {
                            Text(account.directStatus.Code).font(.title.monospaced()).textSelection(.enabled)
                            Button("Copy linking code", systemImage: "doc.on.doc") {
                                UIPasteboard.general.setItems([["public.utf8-plain-text": account.directStatus.Code]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                            }
                        } else {
                            if let image = Self.qrImage(for: account.directStatus.Code) {
                                Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit().padding().background(.white)
                            }
                        }
                    }
                } else if account.directStatus.Phase == "connecting" { ProgressView("Connecting…") }
                else {
                    if account.relayClient.hasLinkedMac {
                        Section {
                            Text("Your paired Mac is already sharing WhatsApp with this device without using another linked-device slot.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Section("Link with phone number") {
                        TextField("Number with country code", text: $phone).keyboardType(.phonePad)
                        Button("Get linking code") { Task { await account.link(phone.filter(\.isNumber)) } }
                            .disabled(phone.filter(\.isNumber).count < 7)
                    }
                    Button("Show QR code") { Task { await account.link("") } }
                    if account.directStatus.Phase == "failed" { Text("Linking failed. Try again.") }
                }
                if let error = account.error { Text(error) }
            }.navigationTitle("Link WhatsApp")
                .toolbar { SheetClose { dismiss() } }
        }
        .onDisappear { Task { await account.cancelLink() } }
        .task(id: account.directLinking || account.hasSavedSession) {
            guard account.directLinking || account.hasSavedSession else { return }
            while !Task.isCancelled {
                _ = try? await account.refreshStatus()
                if account.directSessionLinked {
                    Task { try? await account.refresh(unread: false, limit: 50) }
                    dismiss()
                    return
                }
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

private struct WhatsAppEmptyRelayThread: View {
    @ObservedObject var relay: MobileWhatsAppRelayClient
    var owner: String
    var chat: String
    var reload: () -> Void

    var body: some View {
        Group {
            if relay.recovery != nil {
                WhatsAppSyncRecovery(relay: relay, owner: owner, chat: chat, reload: reload)
            } else if !relay.macReachable {
                ProgressView("Checking Mac…")
            } else {
                Text("No messages yet")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("whatsapp.reader.empty")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct WhatsAppSyncRecovery: View {
    @ObservedObject private var sync = SpaceSyncQuestions.shared
    @ObservedObject var relay: MobileWhatsAppRelayClient
    var owner: String
    var chat: String
    var reload: () -> Void
    @State private var checking = false
    @State private var showSettings = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let message = relay.recovery {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.xs))
                : AnyLayout(HStackLayout(spacing: DS.Space.s))
            layout {
                let waiting = AppSettings.currentWhatsAppCloudSyncEnabled && !sync.blockedTypes.isDisjoint(with: MessagingSyncAdapter.allTypes)
                Text(waiting ? message + " Some changes are waiting for cloud space. Banana will retry." : message)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: DS.Space.s) {
                    if relay.isPairedToMac {
                        Button(checking ? "Checking…" : "Retry") {
                            checking = true
                            Task {
                                defer { checking = false }
                                if await relay.retrySync(chat: chat, owner: owner) { reload() }
                            }
                        }
                        .disabled(checking)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("whatsapp.sync.retry")
                    }
                    Button { showSettings = true } label: {
                        Label("WhatsApp settings", systemImage: "gearshape")
                    }
                    .labelStyle(.iconOnly)
                    .iconButton()
                    .accessibilityIdentifier("whatsapp.sync.settings")
                }
            }
            .padding(.horizontal, DS.Space.l)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("whatsapp.sync.recovery")
            .sheet(isPresented: $showSettings) {
                NavigationStack {
                    Form {
                        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
                        NavigationLink("Desktop Link") { DesktopLinkSettings() }
                        #endif
                        MobileWhatsAppSettings()
                    }
                        .navigationTitle("WhatsApp")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { SheetClose { showSettings = false } }
                }
            }
        }
    }
}

struct MobileWhatsAppGlassButton: ViewModifier {
    func body(content: Content) -> some View {
        content
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .glassEffect(.regular.interactive(), in: .circle)
    }
}

struct MobileWhatsAppChatTitle: View {
    let chat: WhatsAppChat
    let title: String
    let online: Bool

    var body: some View {
        let jid = chat.id
        HStack(spacing: 8) {
            MobileWhatsAppPortrait(jid: jid, size: 32) {
                Monogram(initial: MailFace.initial(name: title, address: jid), hue: MailFace.hue(jid), size: 32)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline).lineLimit(1)
                if !online {
                    Text("Offline").font(.caption).foregroundStyle(DS.Palette.quietText)
                }
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct MobileWhatsAppReader: View {
    let owner: String
    let chat: WhatsAppChat
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.toastBottomInset) private var shellInset
    @ObservedObject private var account = MobileWhatsApp.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.sectionInFront) private var inFront
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var readerWidth: CGFloat = 390
    @State private var messages = [WhatsAppText]()
    @State private var limit = 75
    @State private var hasEarlier = false
    @State private var atBottom = false
    @State private var hold: WhatsAppInbox.ReadingHold
    @State private var unread: WhatsAppInbox.UnreadDivider?
    @State private var unreadPending: Bool
    @State private var unreadFits: Bool?
    @State private var layout = ReaderLayout()
    @State private var readBoundary = WhatsAppInbox.ReadBoundary()
    @State private var highlightedID: String?
    @State private var highlightTask: Task<Void, Never>?
    @State private var pendingAnchorHighlight: String?
    private enum RetryComposerAction {
        case attach(PhotosPickerItem)
        case vote(WhatsAppText, [String])
        case send
    }

    @State private var checkRevision = 0
    @State private var threadLoad = WhatsAppThreadLoadState()
    @State private var errors = WhatsAppMobileComposerErrors()
    @State private var retryComposerAction: RetryComposerAction?
    @State private var quotes: [String: WhatsAppInbox.Quote] = [:]
    @State private var reactions: [String: [String: String]] = [:]
    @State private var items: [WhatsAppInbox.ChatItem] = []
    @State private var preview: URL?
    @State private var photoPreview: MobileWhatsAppPhotoPreviewItem?
    @State private var albumLoadTask: Task<Void, Never>?
    @State private var replyQuote: (id: String, sender: String, author: String, excerpt: String)?
    @State private var privateReply: WhatsAppPrivateReplyContext?
    @State private var forwardTarget: WhatsAppText?
    @State private var editTarget: WhatsAppText?
    @State private var editText = ""
    @State private var savingEdit = false
    @State private var showsPhotoPicker = false
    @State private var showsDocumentPicker = false
    @State private var deleteTarget: WhatsAppText?

    private var mediaPreviewBinding: Binding<URL?> {
        Binding(
            get: { photoPreview?.url ?? preview },
            set: { next in
                guard let next else {
                    photoPreview = nil
                    preview = nil
                    return
                }
                if MobileWhatsAppPhotoLightbox.isPhotoURL(next) {
                    photoPreview = MobileWhatsAppPhotoPreviewItem(url: next)
                    preview = nil
                } else {
                    photoPreview = nil
                    preview = next
                }
            }
        )
    }
    @AppStorage private var draft: String
    @State private var mentions: [WhatsAppMention] = []
    @State private var members: [String] = []
    @State private var attachment: WhatsAppComposerAttachment?
    @State private var picked: PhotosPickerItem?
    @Binding var anchor: String?
    var marksRead = true
    var onReading: (() -> Void)? = nil
    var onMarkRead: (() -> Void)? = nil

    @FocusState private var replyFocused: Bool
    let replyRequests: AnyPublisher<Void, Never>
    var inspectorPresentation: Binding<Bool>?
    var inspector: (([WhatsAppText]) -> AnyView)?

    init(owner: String, chat: WhatsAppChat, anchor: Binding<String?>, replyRequests: AnyPublisher<Void, Never>, marksRead: Bool = true, onReading: (() -> Void)? = nil, onMarkRead: (() -> Void)? = nil,
         inspectorPresentation: Binding<Bool>? = nil, inspector: (([WhatsAppText]) -> AnyView)? = nil) {
        self.owner = owner
        self.inspectorPresentation = inspectorPresentation
        self.inspector = inspector
        _anchor = anchor
        self.replyRequests = replyRequests
        self.marksRead = marksRead
        self.onReading = onReading
        self.onMarkRead = onMarkRead
        self.chat = chat
        _hold = State(initialValue: WhatsAppInbox.ReadingHold(anchor: anchor.wrappedValue))
        _unreadPending = State(initialValue: anchor.wrappedValue == nil)
        let initial = MobileWhatsApp.shared.legacyDraft(owner: owner, chat: chat.id)
        let draftKey = MobileWhatsApp.draftKey(owner: owner, chat: chat.id)
        let currentDraft = UserDefaults.standard.string(forKey: draftKey) ?? initial
        _draft = AppStorage(wrappedValue: initial, draftKey)
        let restored = MobileWhatsApp.shared.composerDrafts.load(owner: owner, chat: chat.id, staging: MobileWhatsApp.shared.stagedMedia)
        let restoredMentions = WhatsAppMention.afterEditing(currentDraft, to: currentDraft, mentions: restored.mentions.map(\.whatsAppMention))
        _mentions = State(initialValue: restoredMentions)
        _attachment = State(initialValue: restored.attachment.map { WhatsAppComposerAttachment(isVideo: $0.isVideo, file: $0.file, thumbnail: nil) })
    }
    var body: some View {
        if account.ownerAccount == owner {
            conversation.sheet(isPresented: inspectorPresentation ?? .constant(false)) {
                inspector?(messages)
            }
        } else {
            ContentUnavailableView("WhatsApp account unavailable", systemImage: "person.crop.circle.badge.exclamationmark")
        }
    }

    private var conversation: some View {
        let shownReactions = account.shownReactions(reactions, in: chat.id)
        let pendingList = WhatsAppOutbox.unechoed(account.pendingMessages(in: chat.id), in: messages, names: account.names)
        let queued = account.queuedActions(for: chat.id)
        let hasDisplayedContent = !items.isEmpty || !pendingList.isEmpty || !queued.isEmpty
        return VStack {
            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if hasEarlier {
                        Button("Earlier messages", action: loadEarlier)
                            .frame(minHeight: 44)
                            .onScrollVisibilityChange(threshold: 0.3) { visible in
                                if visible && hold.target == nil { loadEarlier() }
                            }
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let band = unread?.band
                        let starts = item.startsSenderRun || band?.item == item.id
                        let ends = item.endsSenderRun || (index + 1 < items.count && band?.item == items[index + 1].id)
                        VStack(spacing: 0) {
                            if item.startsDay, let date = item.message.Timestamp {
                                WhatsAppDayHeader(date: date)
                            }
                            if let band, band.item == item.id {
                                WhatsAppUnreadBand(band: band)
                                    .id(WhatsAppInbox.UnreadBand.identifier)
                                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.content)).minY } action: { top in
                                        layout.bandTop = top
                                        measureUnreadRun()
                                    }
                            }
                            if let notice = item.message.BananaNotice {
                                WhatsAppSystemNoticePill(text: notice)
                                    .accessibilityIdentifier("whatsapp.notice." + item.id)
                            } else {
                                messageRow(item, starts: starts, ends: ends, shownReactions: shownReactions, proxy: proxy)
                            }
                        }
                        .padding(.top, index == 0 || item.startsDay ? 0 : item.message.BananaNotice != nil || items[index - 1].message.BananaNotice != nil ? 14 : starts ? 10 : 2)
                        .id(item.id)
                    }
                    ForEach(pendingList) { pending in
                        let problem = pending.status == .failed || pending.status == .unconfirmed || pending.errorMessage != nil
                        let mediaType = pending.attachmentPath.map { WhatsAppPendingMessage.mediaType(of: $0) }
                        let isVisual = mediaType == "image" || mediaType == "video"
                        pendingRow(drawBubble: !isVisual) {
                            if isVisual {
                                pendingVisualBubble(pending)
                            } else {
                                if let quote = pending.quote {
                                    WhatsAppQuoteCard(author: quote.author, excerpt: quote.excerpt, fromMe: true, accentKey: quote.author ?? "")
                                }
                                if let path = pending.attachmentPath {
                                    WhatsAppPendingMedia(file: account.stagedMedia.current(path), isVideo: pending.isVideo, preview: mediaPreviewBinding)
                                }
                                if !pending.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Text(pending.text).textSelection(.enabled)
                                }
                                if !problem {
                                    WhatsAppPendingFooter(pending: pending, onRetry: {}, onCheck: {}, onDismiss: {})
                                }
                            }
                        } action: {
                            if problem {
                                MobileWhatsAppPendingAction(
                                    title: pending.errorMessage ?? "Delivery unconfirmed",
                                    actionTitle: pending.canRetry ? "Try Again" : "Check",
                                    retry: {
                                        if pending.canRetry { account.retryPending(id: pending.id) }
                                        else { checkRevision += 1 }
                                    },
                                    delete: { account.dismissPending(id: pending.id) }
                                )
                            }
                        }
                    }
                    ForEach(queued, id: \.id) { pending in
                        pendingRow {
                            Text(pending.text ?? "")
                            if pending.status != .failed {
                                Label("Queued for Mac", systemImage: "clock")
                                    .font(.caption2)
                                    .foregroundStyle(WhatsAppTheme.outgoingMetaInk(colorScheme))
                            }
                        } action: {
                            MobileWhatsAppPendingAction(
                                title: pending.status == .failed ? pending.error ?? "Not delivered" : "Queued for Mac",
                                actionTitle: "Try Again",
                                retry: pending.status == .failed && pending.deliveryUnconfirmed != true ? { Task { await account.retryQueuedAction(id: pending.id) } } : nil,
                                delete: { account.cancelQueuedAction(id: pending.id) },
                                failed: pending.status == .failed
                            )
                        }
                    }
                    Color.clear.frame(height: 0).id(Self.end)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: 740)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { readerWidth = $0 }
                .coordinateSpace(.named(Self.content))
                .frame(maxWidth: .infinity)
            }
            .clipped()
            .overlay {
                if !hasDisplayedContent {
                    if threadLoad.isInitialLoading {
                        ProgressView("Loading conversation\u{2026}")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityIdentifier("whatsapp.reader.loading")
                    } else if let initialError = threadLoad.initialFailureMessage {
                        VStack(spacing: DS.Space.m) {
                            Text(initialError)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            HStack(spacing: DS.Space.m) {
                                Button("Retry") { retryHistory() }
                                    .buttonStyle(.borderedProminent)
                                    .accessibilityIdentifier("whatsapp.reader.historyError.retry")
                                Button("Dismiss") { dismissHistoryError() }
                                    .accessibilityIdentifier("whatsapp.reader.historyError.dismiss")
                            }
                        }
                        .padding(.horizontal, DS.Space.l)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("whatsapp.reader.historyError")
                    } else if threadLoad.isEmpty && account.isUsingMacHub {
                        WhatsAppEmptyRelayThread(relay: account.relayClient, owner: owner, chat: chat.id, reload: retryHistory)
                    } else if threadLoad.isEmpty {
                        Text("No messages yet")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityIdentifier("whatsapp.reader.empty")
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if (!atBottom || anchor != nil) && hasDisplayedContent {
                    WhatsAppScrollToLatestButton(unreadCount: unread?.band?.count ?? 0) {
                        anchor = nil
                        hold.show(anchor: nil)
                        follow(proxy)
                    }
                    .padding(12)
                    .padding(.trailing, 4)
                    .frame(maxWidth: 740, alignment: .trailing)
                    .frame(maxWidth: .infinity)
                }
            }
            .defaultScrollAnchor(keepsLatestInView ? .bottom : nil, for: .sizeChanges)
            .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height > 0 && $0.visibleRect.maxY >= $0.contentSize.height - 8 } action: { _, value in atBottom = value }
            .onScrollGeometryChange(for: Extent.self) { Extent(content: $0.contentSize.height, shown: $0.containerSize.height) } action: { _, extent in
                layout.extent = extent
                measureUnreadRun()
                follow(proxy)
            }
            .onScrollPhaseChange { _, phase in
                switch phase {
                case .interacting, .animating: hold.userMoved()
                case .idle: hold.userStopped(atLatest: atBottom)
                default: break
                }
            }
            .onChange(of: items, initial: true) { _, _ in
                reconcileUnreadHold()
                follow(proxy)
                settlePendingAnchorHighlight(proxy: proxy)
            }
            .onChange(of: hold) { _, _ in follow(proxy) }
            .onChange(of: unreadFits) { _, _ in follow(proxy) }
            .onChange(of: readTarget, initial: true) { _, _ in markReadIfReady() }
            .onChange(of: account.pendingMessages(in: chat.id).last?.id) { _, last in
                guard anchor == nil, last != nil else { return }
                hold.show(anchor: nil)
                follow(proxy)
            }
            .onChange(of: anchor) { _, target in hold.show(anchor: target) }
            .onDisappear {
                highlightTask?.cancel()
                albumLoadTask?.cancel()
            }
            }
            if account.isUsingMacHub && hasDisplayedContent && errors.history == nil {
                WhatsAppSyncRecovery(relay: account.relayClient, owner: owner, chat: chat.id, reload: retryHistory)
            }
            if let historyError = errors.history, threadLoad.initialFailureMessage == nil {
                HStack(spacing: DS.Space.s) {
                    Text(historyError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Retry") { retryHistory() }
                        .font(.caption.weight(.medium))
                        .accessibilityIdentifier("whatsapp.reader.historyError.retry")
                    Button("Dismiss") { dismissHistoryError() }
                        .font(.caption)
                        .accessibilityIdentifier("whatsapp.reader.historyError.dismiss")
                }
                .padding(.horizontal, DS.Space.l)
                .accessibilityIdentifier("whatsapp.reader.historyError")
            }
            if let composerError = errors.composer {
                HStack(spacing: DS.Space.s) {
                    Text(composerError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if retryComposerAction != nil {
                        Button("Retry") { retryComposer() }
                            .font(.caption.weight(.medium))
                            .accessibilityIdentifier("whatsapp.composer.error.retry")
                    }
                    Button("Dismiss") { dismissComposerError() }
                        .font(.caption)
                        .accessibilityIdentifier("whatsapp.composer.error.dismiss")
                }
                .padding(.horizontal, DS.Space.l)
                .accessibilityIdentifier("whatsapp.composer.error")
            }
            if !account.status.Online {
                WhatsAppSystemNoticePill(text: composerPolicy.statusNotice ?? (account.isUsingMacHub ? "Mac offline" : "WhatsApp offline")) {
                    retryHistory()
                    if !account.isUsingMacHub { Task { await account.recoverDirectSessionIfPresent() } }
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("whatsapp.composer.offlineMediaNotice")
            }
            mentionSuggestions
            composer
        }
        .modifier(MobileWhatsAppPhotos())
        .photosPicker(isPresented: $showsPhotoPicker, selection: $picked, matching: .any(of: [.images, .videos]), preferredItemEncoding: .compatible)
        .fileImporter(isPresented: $showsDocumentPicker, allowedContentTypes: [.item]) { result in
            attachDocument(result)
        }
        .onChange(of: draft) { _, text in
            account.noteDraftChanged(owner: owner, chat: chat, text: text)
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            attach(item)
        }
        .task(id: attachment?.file) {
            guard let current = attachment, let file = current.file, current.thumbnail == nil else { return }
            let thumbnail = await WhatsAppMediaPreparation.thumbnail(of: file, video: current.isVideo)
            guard attachment?.id == current.id else { return }
            attachment?.thumbnail = thumbnail
        }
        .task {
            guard MobileWhatsApp.reviewsMedia else { return }
            account.holdReviewMedia(in: chat.id)
            if attachment == nil, let file = try? account.stagedMedia.stage(MobileWhatsApp.reviewPhoto(2), named: "photo-review-composer.jpg") {
                attachment = WhatsAppComposerAttachment(isVideo: false, file: file,
                                                        thumbnail: await WhatsAppMediaPreparation.thumbnail(of: file, video: false))
            }
        }
        .environment(\.whatsAppChatOnScreen, chat.id)
        .modifier(ProvidesConversationReport(page: .mail) {
            ReportedConversation(service: "whatsapp", kind: chat.kind, transport: account.isUsingMacHub ? "mac" : "direct",
                                 online: account.status.Online, messageIDs: messages.map(\.id), waiting: account.reportedWaiting(in: chat.id))
        })
        .quickLookPreview($preview)
        .fullScreenCover(item: $photoPreview) { item in
            MobileWhatsAppPhotoLightbox(urls: item.urls, initialIndex: item.initialIndex)
        }
        .sheet(item: $forwardTarget) { target in
            MobileWhatsAppForwardSheet(account: account, message: target) { destination in
                onReading?()
                try await account.forward(target, to: destination)
            }
        }
        .confirmationDialog(
            "Delete this message for everyone?",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete for Everyone", role: .destructive) {
                guard let target = deleteTarget else { return }
                deleteTarget = nil
                onReading?()
                Task {
                    do {
                        try await account.revoke(target)
                        checkRevision += 1
                    } catch {
                        errors.setComposer(error.localizedDescription)
                    }
                }
            }
            Button("Cancel", role: .cancel) { deleteTarget = nil }
        }
        .onChange(of: account.pendingPrivateReply?.chatJID, initial: true) { _, pendingChat in
            guard let pending = account.pendingPrivateReply,
                  pendingChat == account.names.key(chat.jid) else { return }
            privateReply = pending.context
            replyQuote = nil
            account.pendingPrivateReply = nil
            replyFocused = true
        }
        .task(id: chat.kind == "group" && WhatsAppMention.query(in: draft) != nil) {
            guard chat.kind == "group", WhatsAppMention.query(in: draft) != nil else { return }
            members = await account.mentionMembers(in: chat.id, senders: messages.filter { !$0.FromMe }.map(\.SenderJID))
        }
        .task(id: refreshRequest) {
            guard inFront, phase == .active else { return }
            account.startHubSync()
            var reader = WhatsAppInbox.HistoryReader(owner: owner, chat: chat.id, limit: limit, anchor: anchor)
            while !Task.isCancelled {
                await refreshHistoryPage(&reader)
                let interval = account.isUsingMacHub ? 8 : 3
                do { try await Task.sleep(for: .seconds(interval), tolerance: .milliseconds(300)) } catch { return }
            }
        }
    }

    private func pendingVisualBubble(_ pending: WhatsAppPendingMessage) -> some View {
        let caption = pending.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : pending.text
        let frameless = caption == nil && pending.quote == nil
        let shape = visualBubbleShape(frameless: frameless, fromMe: true, starts: true, ends: true)
        let delivery: WhatsAppDeliveryVisual = pending.status == .sending ? .sending : pending.status == .sent ? .sent : .none
        let meta = WhatsAppBubbleMeta(timestamp: pending.createdAt, edited: false, delivery: delivery, receiptSpoken: nil,
                                      fromMe: true, overMedia: frameless, showsSendingProgress: true)
        return VStack(alignment: .leading, spacing: 0) {
            if let quote = pending.quote {
                WhatsAppQuoteCard(author: quote.author, excerpt: quote.excerpt, fromMe: true, accentKey: quote.author ?? "")
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
            }
            WhatsAppPendingMedia(file: pending.attachmentPath.flatMap(account.stagedMedia.current),
                                 isVideo: pending.isVideo, preview: mediaPreviewBinding, width: visualMediaWidth)
            if !frameless {
                VStack(alignment: .leading, spacing: 3) {
                    if let caption { Text(caption).textSelection(.enabled) }
                    trailingMeta(meta)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
        }
        .frame(width: visualMediaWidth)
        .foregroundStyle(WhatsAppTheme.outgoingPrimaryInk(colorScheme))
        .background(frameless ? .clear : WhatsAppTheme.outgoingFill(colorScheme), in: shape)
        .clipShape(shape)
        .overlay(alignment: .bottomTrailing) {
            if frameless { meta.padding(5).allowsHitTesting(false) }
        }
        .overlay {
            if frameless { shape.strokeBorder(.primary.opacity(0.15), lineWidth: 0.5).allowsHitTesting(false) }
        }
    }

    private func pendingRow<Content: View, Action: View>(
        drawBubble: Bool = true,
        @ViewBuilder content: () -> Content,
        @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(alignment: .bottom, spacing: 2) {
            Spacer(minLength: 0)
            action()
            MobileWhatsAppBubbleMeasure(width: bubbleWidth) {
                VStack(alignment: .leading, spacing: 4, content: content)
                    .padding(.horizontal, drawBubble ? 10 : 0)
                    .padding(.vertical, drawBubble ? 7 : 0)
                    .foregroundStyle(WhatsAppTheme.outgoingPrimaryInk(colorScheme))
                    .background(drawBubble ? WhatsAppTheme.outgoingFill(colorScheme) : .clear,
                                in: visualBubbleShape(frameless: false, fromMe: true, starts: true, ends: true))
            }
        }
        .padding(.top, 10)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 4) {
            Menu {
                Button { showsPhotoPicker = true } label: { Label("Photos & Videos", systemImage: "photo.on.rectangle") }
                Button { showsDocumentPicker = true } label: { Label("Document", systemImage: "doc") }
            } label: {
                Image(systemName: "plus").font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(WhatsAppTheme.composerSurface(colorScheme), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .tint(.primary)
            .disabled(editTarget != nil)
            .accessibilityLabel("Add attachment")
            .accessibilityIdentifier("whatsapp.composer.attach")
            VStack(alignment: .leading, spacing: 0) {
                if let editTarget {
                    MobileWhatsAppReplyBar(title: "Editing message", excerpt: editTarget.Text, onCancel: cancelComposerContext)
                } else if let quote = replyQuote {
                    MobileWhatsAppReplyBar(title: "Replying to \(quote.author)", excerpt: quote.excerpt, onCancel: cancelComposerContext)
                } else if let privateReply {
                    MobileWhatsAppReplyBar(title: "Replying privately to \(privateReply.senderName)", excerpt: privateReply.excerpt, onCancel: cancelComposerContext)
                }
                if editTarget == nil, let attachment {
                    WhatsAppAttachmentChip(attachment: attachment, remove: discardAttachment)
                }
                HStack(spacing: 2) {
                    TextField("Message", text: composerText, prompt: Text("Message").foregroundStyle(DS.Palette.quietText), axis: .vertical)
                        .focused($replyFocused)
                        .onReceive(replyRequests) { replyFocused = true }
                        .textFieldStyle(.plain)
                        .lineLimit(1...5)
                        .padding(.vertical, 8)
                        .frame(minHeight: 44, alignment: .center)
                        .onKeyPress(.escape) {
                            guard editTarget != nil || replyQuote != nil || privateReply != nil else { return .ignored }
                            cancelComposerContext()
                            return .handled
                        }
                    Button(action: submitComposer) {
                        Image(systemName: editTarget == nil ? "arrow.up" : "checkmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(WhatsAppTheme.sendButtonFill(colorScheme), in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityLabel(editTarget == nil ? "Send" : "Save edit")
                    .disabled(!canSubmitComposer)
                    .opacity(canSubmitComposer ? 1 : 0.48)
                }
            }
            .padding(.leading, 12)
            .background(WhatsAppTheme.composerSurface(colorScheme), in: RoundedRectangle(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(WhatsAppTheme.composerBorder(colorScheme), lineWidth: 0.5).allowsHitTesting(false) }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: 740)
        .padding(.bottom, bottomBarShell ? shellInset + DS.Space.xs : DS.Space.xs)
    }

    private var composerText: Binding<String> {
        if editTarget != nil { return $editText }
        return Binding(get: { draft }, set: { value in
            let updated = WhatsAppMention.afterEditing(draft, to: value, mentions: mentions)
            let changed = updated != mentions
            mentions = updated
            draft = value
            if changed { persistComposerDraft() }
        })
    }

    private var canSubmitComposer: Bool {
        if editTarget == nil { return canSend }
        return !savingEdit && !editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func cancelComposerContext() {
        editTarget = nil
        editText = ""
        replyQuote = nil
        privateReply = nil
    }

    private func submitComposer() {
        guard let target = editTarget else { send(); return }
        guard canSubmitComposer else { return }
        let text = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        savingEdit = true
        onReading?()
        Task {
            defer { savingEdit = false }
            do {
                try await account.edit(target, text: text)
                if editTarget?.id == target.id && editText.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                    cancelComposerContext()
                }
                checkRevision += 1
                dismissComposerError()
            } catch {
                errors.setComposer(error.localizedDescription)
            }
        }
    }

    private func attachDocument(_ result: Result<URL, Error>) {
        let staging = account.stagedMedia
        Task {
            do {
                let source = try result.get()
                let file = try await Task.detached(priority: .userInitiated) {
                    try WhatsAppMediaPreparation.document(source, staging: staging)
                }.value
                discardAttachment()
                attachment = WhatsAppComposerAttachment(isVideo: false, file: file, thumbnail: nil)
                persistComposerDraft()
                dismissComposerError()
            } catch {
                errors.setComposer(error.localizedDescription)
            }
        }
    }

    private func loadEarlier() {
        guard hasEarlier, let first = items.first?.id else { return }
        hold.keepAtTop(first)
        limit += 75
    }

    private var bubbleWidth: CGFloat { min(readerWidth * 0.76, 480) }

    private func messageRow(_ item: WhatsAppInbox.ChatItem, starts: Bool, ends: Bool, shownReactions: [String: [String: String]], proxy: ScrollViewProxy) -> some View {
        let message = item.message
        let sender = account.names.key(message.SenderJID)
        let name = senderName(for: message)
        let group = chat.kind == "group" && !message.FromMe
        let reference = EntityReference.whatsAppParticipant(sender, name: name)
            ?? EntityReference(endpoint: .whatsApp(sender), name: name, context: "WhatsApp", allowsMatching: false)
        let plain = message.BananaPoll == nil && message.BananaLocation == nil && item.photos.isEmpty
            && quotes[message.id] == nil && !message.isPhoto && !message.isSticker && !message.canOpenAttachment
            && (message.mentions ?? []).isEmpty && !MobileWhatsAppBody.containsLink(message.body)
        return HStack(alignment: .bottom, spacing: 4) {
            if message.FromMe { Spacer(minLength: 0) }
            if group {
                if ends {
                    EntityNameButton(reference: reference) {
                        MobileWhatsAppPortrait(jid: sender, size: 28) {
                            Monogram(initial: MailFace.initial(name: name, address: sender), hue: MailFace.hue(sender), size: 28)
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(name)
                    .accessibilityIdentifier("whatsapp.sender." + message.id)
                } else {
                    Color.clear.frame(width: 44, height: 1).accessibilityHidden(true)
                }
            }
            VStack(alignment: message.FromMe ? .trailing : .leading, spacing: 2) {
                if group && starts {
                    Text(name).font(.caption.weight(.semibold))
                        .foregroundStyle(WhatsAppTheme.senderColor(for: sender, scheme: colorScheme))
                        .padding(.leading, 4)
                }
                messageBubble(item, starts: starts, ends: ends, proxy: proxy)
                    .modifier(MobileWhatsAppReactions(
                        message: message,
                        reactions: mergedReactions(for: item, shown: shownReactions),
                        pending: account.pendingReaction(to: message.id, in: chat.id),
                        readsAsOne: plain,
                        name: { account.names.person($0, suggested: "") },
                        react: { if account.enqueueReaction($0, to: message) != nil { onReading?() } },
                        retry: { account.retryReaction(id: $0.id) },
                        dismiss: { account.dismissReaction(id: $0.id) },
                        onReply: message.canInteract ? { beginReply(to: message) } : nil,
                        onReplyPrivately: privateReplyAction(for: message),
                        onForward: canForward(message) ? { forwardTarget = message } : nil,
                        onEdit: canEdit(message) ? { editTarget = message; editText = message.Text; replyFocused = true } : nil,
                        onDeleteForEveryone: canDeleteForEveryone(message) ? { deleteTarget = message } : nil
                    ))
            }
            if !message.FromMe { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity)
    }

    private func messageBubble(_ item: WhatsAppInbox.ChatItem, starts: Bool, ends: Bool, proxy: ScrollViewProxy) -> some View {
        let message = item.message
        let quote = quotes[message.id]
        let caption = ([message] + item.photos).compactMap(\.MediaCaption)
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let visual = !message.Revoked && (!item.photos.isEmpty || message.isPhoto || message.isSticker || ["video", "gif"].contains(message.MediaType))
        let frameless = visual && caption == nil && quote == nil && message.IsForwarded != true
        let shape = visualBubbleShape(frameless: frameless, fromMe: message.FromMe, starts: starts, ends: ends)
        let meta = WhatsAppBubbleMeta(timestamp: message.Timestamp, edited: message.Edited == true,
                                      delivery: WhatsAppDeliveryVisual(message: message), receiptSpoken: message.receiptLabel,
                                      fromMe: message.FromMe, overMedia: frameless)
        return VStack(alignment: .leading, spacing: 0) {
            if visual && (frameless || (quote == nil && message.IsForwarded != true)) {
                visualMedia(item)
            }
            if !frameless {
                VStack(alignment: .leading, spacing: 3) {
                    if message.IsForwarded == true {
                        Label("Forwarded", systemImage: "arrowshape.turn.up.right")
                            .font(.caption.italic()).foregroundStyle(DS.Palette.quietText)
                    }
                    if let quote {
                        let card = WhatsAppQuoteCard(author: quote.author, excerpt: quote.excerpt,
                                                    fromMe: message.FromMe, accentKey: message.quoted_sender_jid ?? quote.author ?? "")
                        if quote.messageID.isEmpty {
                            card
                        } else {
                            Button { jumpToQuoted(quote.messageID, proxy: proxy) } label: { card }
                                .buttonStyle(.plain)
                                .accessibilityHint("Jump to quoted message")
                        }
                    }
                    if visual {
                        if quote != nil || message.IsForwarded == true { visualMedia(item) }
                        if let caption { MobileWhatsAppBody(message: message, text: caption) }
                        trailingMeta(meta)
                    } else if message.Revoked {
                        WhatsAppDeletedMessageLabel(fromMe: message.FromMe)
                        trailingMeta(meta)
                    } else if let poll = message.BananaPoll {
                        pollContent(poll, message: message)
                        trailingMeta(meta)
                    } else if let location = message.BananaLocation, let url = location.mapsURL {
                        Link(destination: url) {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(location.name.isEmpty ? "Open in Maps" : location.name, systemImage: "mappin.and.ellipse")
                                if !location.address.isEmpty { Text(location.address).font(.caption) }
                                if location.live { Label("Live location", systemImage: "location.fill").font(.caption) }
                            }
                            .frame(minHeight: 44)
                        }
                        trailingMeta(meta)
                    } else if message.canOpenAttachment {
                        MobileWhatsAppMedia(row: message, preview: mediaPreviewBinding, width: bubbleWidth - 20)
                        if let caption { Text(caption) }
                        trailingMeta(meta)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .lastTextBaseline, spacing: 8) {
                                MobileWhatsAppBody(message: message).fixedSize(horizontal: true, vertical: false)
                                meta
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                MobileWhatsAppBody(message: message)
                                trailingMeta(meta)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
        }
        .foregroundStyle(message.FromMe ? WhatsAppTheme.outgoingPrimaryInk(colorScheme) : .primary)
        .background(frameless ? .clear : message.FromMe ? WhatsAppTheme.outgoingFill(colorScheme) : WhatsAppTheme.incomingFill(colorScheme), in: shape)
        .clipShape(shape)
        .overlay(alignment: .bottomTrailing) {
            if frameless { meta.padding(5).allowsHitTesting(false) }
        }
        .overlay {
            if highlightedID == item.id {
                shape.strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false)
            } else if frameless && !message.isSticker {
                shape.strokeBorder(.primary.opacity(0.15), lineWidth: 0.5).allowsHitTesting(false)
            }
        }
        .frame(maxWidth: bubbleWidth, alignment: message.FromMe ? .trailing : .leading)
    }

    private func visualBubbleShape(frameless: Bool, fromMe: Bool, starts: Bool, ends: Bool) -> UnevenRoundedRectangle {
        if frameless {
            return UnevenRoundedRectangle(cornerRadii: .init(topLeading: 14, bottomLeading: 14, bottomTrailing: 14, topTrailing: 14), style: .continuous)
        }
        return WhatsAppTheme.bubbleShape(fromMe: fromMe, startsRun: starts, endsRun: ends, outerRadius: 14)
    }

    private var visualMediaWidth: CGFloat { min(bubbleWidth, 340) }

    private func trailingMeta(_ meta: WhatsAppBubbleMeta) -> some View {
        meta.frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder private func visualMedia(_ item: WhatsAppInbox.ChatItem) -> some View {
        if !item.photos.isEmpty {
            MobileWhatsAppAlbumGrid(photos: item.photos, width: min(bubbleWidth, 360)) { index, url in
                openAlbumGallery(item.photos, initialIndex: index, loadedURL: url)
            }
        } else {
            MobileWhatsAppMedia(row: item.message, preview: mediaPreviewBinding, width: visualMediaWidth)
        }
    }

    private func pollContent(_ poll: WhatsAppPoll, message: WhatsAppText) -> some View {
        MobileWhatsAppPoll(poll: poll, names: account.names) { option in
            var votes = poll.selection(names: account.names)
            if votes.contains(option) { votes.remove(option) }
            else if poll.limit == 1 { votes = [option] }
            else if poll.limit == 0 || votes.count < poll.limit { votes.insert(option) }
            onReading?()
            let selected = poll.options.filter(votes.contains)
            Task {
                do {
                    try await account.vote(selected, on: message)
                } catch {
                    errors.setComposer(error.localizedDescription)
                    retryComposerAction = .vote(message, selected)
                }
            }
        }
    }

    private static let end = "whatsapp.reader.end"
    private static let content = "whatsapp.reader.content"

    private struct Extent: Equatable {
        let content: CGFloat
        let shown: CGFloat
    }

    private final class ReaderLayout {
        var extent = Extent(content: 0, shown: 0)
        var bandTop: CGFloat?
    }

    private var holdsUnreadBand: Bool {
        if case .unread = hold.target { return true }
        return false
    }

    private var keepsLatestInView: Bool { hold.target == .latest || (holdsUnreadBand && unreadFits != false) }

    private var defersReadForBand: Bool { unreadPending || unread?.settled == false || (holdsUnreadBand && unreadFits != true) }

    private static let wholeChatReadKey = "__whole_chat__"

    private var readTarget: String? {
        guard marksRead, inFront, phase == .active, anchor == nil, atBottom, !defersReadForBand,
              !messages.isEmpty else { return nil }
        if let inbound = messages.last(where: \.isInboundReadBoundary)?.id {
            return inbound
        }
        return account.isUnread(chat, owner: owner) ? Self.wholeChatReadKey : nil
    }

    private func markReadIfReady() {
        guard let key = readTarget, readBoundary.begin(key) else { return }
        let through = key == Self.wholeChatReadKey ? nil : key
        onReading?()
        do {
            _ = try account.read(chat.id, through: through, owner: owner)
            readBoundary.finish(key, accepted: true)
            onMarkRead?()
        } catch {
            readBoundary.finish(key, accepted: false)
        }
    }

    private func reconcileUnreadHold() {
        guard case let .unread(targetID) = hold.target,
              threadLoad.hasLoadedHistory,
              !items.contains(where: { $0.id == targetID }) else { return }
        hold.userMoved()
    }

    private func jumpToQuoted(_ targetID: String, proxy: ScrollViewProxy) {
        if let match = items.first(where: { $0.contains(messageID: targetID) }) {
            hold.userMoved()
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                proxy.scrollTo(match.id, anchor: .center)
            }
            pulseHighlight(match.id)
        } else {
            pendingAnchorHighlight = targetID
            anchor = targetID
        }
    }

    private func settlePendingAnchorHighlight(proxy: ScrollViewProxy) {
        guard let pending = pendingAnchorHighlight else { return }
        if let match = items.first(where: { $0.contains(messageID: pending) }) {
            pendingAnchorHighlight = nil
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                proxy.scrollTo(match.id, anchor: .center)
            }
            pulseHighlight(match.id)
        }
    }

    private func pulseHighlight(_ id: String) {
        highlightTask?.cancel()
        highlightedID = id
        highlightTask = Task {
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                if highlightedID == id { highlightedID = nil }
            }
        }
    }

    private func measureUnreadRun() {
        guard holdsUnreadBand, let top = layout.bandTop else { return }
        let fits = WhatsAppInbox.UnreadBand.runFits(bandTop: top, contentHeight: layout.extent.content, visibleHeight: layout.extent.shown)
        if unreadFits != fits { unreadFits = fits }
    }

    private func revealUnmeasuredUnread(_ item: String, proxy: ScrollViewProxy) {
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            guard hold.target == .unread(item), unreadFits == nil else { return }
            proxy.scrollTo(item, anchor: UnitPoint(x: 0.5, y: WhatsAppInbox.UnreadBand.contextAbove))
        }
    }

    private func follow(_ proxy: ScrollViewProxy) {
        switch hold.target {
        case .latest: proxy.scrollTo(Self.end, anchor: .bottom)
        case let .unread(item):
            if unreadFits == nil {
                revealUnmeasuredUnread(item, proxy: proxy)
            } else if unreadFits == false {
                proxy.scrollTo(WhatsAppInbox.UnreadBand.identifier, anchor: UnitPoint(x: 0.5, y: WhatsAppInbox.UnreadBand.contextAbove))
            } else {
                proxy.scrollTo(Self.end, anchor: .bottom)
            }
        case let .message(id):
            if let match = items.first(where: { $0.contains(messageID: id) }) {
                proxy.scrollTo(match.id, anchor: .center)
            }
        case let .top(id):
            if items.first?.id != id, items.contains(where: { $0.id == id }) { proxy.scrollTo(id, anchor: .top) }
        case nil: break
        }
    }

    private struct RefreshRequest: Equatable {
        let owner: String
        let chat: String
        let limit: Int
        let anchor: String?
        let relayRevision: Int?
        let sendRevision: Int
        let checkRevision: Int
        let marksRead: Bool
    }

    private var refreshRequest: RefreshRequest? {
        guard inFront, phase == .active else { return nil }
        return RefreshRequest(owner: owner, chat: chat.id, limit: limit, anchor: anchor,
                              relayRevision: account.isUsingMacHub ? account.relayThreadRevision(for: chat.id) : nil,
                              sendRevision: account.sendCompletionRevision, checkRevision: checkRevision, marksRead: marksRead)
    }

    private func retryHistory() {
        errors.clearHistory()
        threadLoad.retry(hasExistingMessages: !messages.isEmpty)
        checkRevision += 1
    }

    private func dismissHistoryError() {
        errors.clearHistory()
        threadLoad.dismissError(hasExistingMessages: !messages.isEmpty)
    }

    private func refreshHistoryPage(_ reader: inout WhatsAppInbox.HistoryReader) async {
        guard owner == account.ownerAccount else { return }
        let kind: WhatsAppThreadLoadState.LoadKind = threadLoad.hasLoadedHistory ? .refresh : .initial
        threadLoad.beginLoad(hasExistingMessages: !messages.isEmpty)
        do {
            let page = try await account.history(&reader)
            guard !Task.isCancelled, owner == account.ownerAccount, inFront, phase == .active else { return }
            errors.clearHistory()
            if let page {
                if hasEarlier != (page.cursor != nil) { hasEarlier = page.cursor != nil }
                if messages != page.messages { messages = page.messages; items = WhatsAppInbox.chatItems(messages, names: account.names) }
                if unreadPending {
                    let opened = (try? await account.chat(chat.id)) ?? chat
                    guard !Task.isCancelled, owner == account.ownerAccount else { return }
                    unreadPending = false
                    unread = anchor == nil ? account.unreadDivider(for: opened, owner: owner) : nil
                }
                placeUnreadBand(hasEarlier: page.cursor != nil)
                account.reconcileOutbox(with: messages, in: chat.id)
                account.reconcileReactions(page.reactions, in: chat.id)
                if quotes != page.quotes { quotes = page.quotes }
                if reactions != page.reactions { reactions = page.reactions }
            }
            threadLoad.finishLoad(hasMessages: !messages.isEmpty)
            reconcileUnreadHold()
            if let pending = pendingAnchorHighlight, anchor == pending,
               !items.contains(where: { $0.contains(messageID: pending) }) {
                pendingAnchorHighlight = nil
                anchor = nil
                errors.setHistory("Original message unavailable")
            }
            markReadIfReady()
        } catch {
            guard !Task.isCancelled, owner == account.ownerAccount else { return }
            threadLoad.failLoad(error, kind: kind, hasExistingMessages: !messages.isEmpty, isCancelled: Task.isCancelled)
            if let message = threadLoad.activeErrorMessage {
                errors.setHistory(message)
            }
        }
    }
    private func placeUnreadBand(hasEarlier: Bool) {
        guard var divider = unread, !divider.settled, anchor == nil else { return }
        let step = divider.place(in: items, hasEarlier: hasEarlier, canGrow: limit < WhatsAppInbox.UnreadDivider.longestPage)
        unread = divider
        if step == .earlier { limit = WhatsAppInbox.UnreadDivider.grown(limit) }
        hold.showUnread(divider.band)
    }

    private var composerPolicy: WhatsAppMobileComposerPolicy {
        WhatsAppMobileComposerPolicy(
            isUsingMacHub: account.isUsingMacHub,
            isOnline: account.status.Online,
            canSendNow: account.canSendNow,
            draft: draft,
            hasAttachment: attachment != nil,
            attachmentReady: attachment?.file != nil
        )
    }

    private var canSend: Bool { composerPolicy.canSend }

    private func send() {
        guard canSend, account.ownerAccount == owner else { return }
        let outgoingText = privateReply.map { $0.formattedOutgoingText(draft) } ?? draft
        let quote = replyQuote
        guard account.enqueueSend(
            outgoingText,
            in: chat.id,
            mentions: mentions,
            attachment: attachment?.file,
            quoteID: quote?.id ?? "",
            quoteSender: quote?.sender ?? "",
            quoteAuthor: quote?.author,
            quoteExcerpt: quote?.excerpt
        ) != nil else {
            errors.setComposer("Message couldn’t be sent")
            retryComposerAction = .send
            return
        }
        onReading?()
        account.composerDrafts.clearOnSend(owner: owner, chat: chat.id)
        draft = ""
        mentions = []
        attachment = nil
        picked = nil
        replyQuote = nil
        privateReply = nil
        dismissComposerError()
    }

    private func mergedReactions(for item: WhatsAppInbox.ChatItem, shown: [String: [String: String]]) -> [String: String] {
        guard !item.photos.isEmpty else { return shown[item.message.id] ?? [:] }
        var combined: [String: String] = [:]
        for row in item.allMessages {
            for (actor, emoji) in shown[row.id] ?? [:] where !emoji.isEmpty {
                combined[actor] = emoji
            }
        }
        return combined
    }

    private func openAlbumGallery(_ photos: [WhatsAppText], initialIndex: Int, loadedURL: URL) {
        albumLoadTask?.cancel()
        let item = MobileWhatsAppPhotoPreviewItem(urls: [loadedURL], initialIndex: 0)
        let targetID = item.id
        photoPreview = item
        guard photos.count > 1 else { return }
        let tappedPhotoID = photos.indices.contains(initialIndex) ? photos[initialIndex].id : nil
        albumLoadTask = Task {
            var ordered: [URL] = []
            var resolvedIndex = 0
            for photo in photos {
                guard !Task.isCancelled else { return }
                let resolved: URL?
                if photo.id == tappedPhotoID {
                    resolved = loadedURL
                } else {
                    resolved = try? await MobileWhatsApp.shared.media(photo, recover: false)
                }
                if let resolved, MobileWhatsAppPhotoLightbox.isPhotoURL(resolved) {
                    if photo.id == tappedPhotoID { resolvedIndex = ordered.count }
                    ordered.append(resolved)
                }
            }
            guard !Task.isCancelled, photoPreview?.id == targetID, ordered.count > 1 else { return }
            photoPreview = MobileWhatsAppPhotoPreviewItem(urls: ordered, initialIndex: resolvedIndex)
        }
    }

    private func senderName(for message: WhatsAppText) -> String {
        if message.FromMe { return "You" }
        if chat.kind == "dm" {
            return account.names.person(chat.jid, suggested: WhatsAppNames.human(chat.name) ?? message.SenderName)
        }
        return account.names.person(message.SenderJID, suggested: message.SenderName)
    }

    private func replySenderJID(for message: WhatsAppText) -> String {
        if message.FromMe { return account.names.linkedJID ?? "" }
        if chat.kind == "dm" { return account.names.key(chat.jid) }
        return account.names.key(message.SenderJID)
    }

    private func beginReply(to message: WhatsAppText) {
        privateReply = nil
        replyQuote = (
            id: message.id,
            sender: replySenderJID(for: message),
            author: senderName(for: message),
            excerpt: message.body
        )
        replyFocused = true
    }

    private func privateReplyAction(for message: WhatsAppText) -> (() -> Void)? {
        guard message.canInteract, chat.kind == "group", !message.FromMe else { return nil }
        let name = senderName(for: message)
        guard let openDM = account.openDirectChat(for: message.SenderJID, name: name, besides: chat.id) else { return nil }
        let canonical = account.names.key(message.SenderJID)
        let groupTitle = account.names.title(chat)
        let context = WhatsAppPrivateReplyContext(
            groupJID: chat.jid,
            groupName: groupTitle,
            messageID: message.id,
            senderJID: canonical,
            senderName: name,
            excerpt: message.body
        )
        return {
            account.pendingPrivateReply = (chatJID: canonical, context: context)
            openDM()
        }
    }

    private func canForward(_ message: WhatsAppText) -> Bool {
        guard message.canInteract, message.BananaPoll == nil, message.albumTitle == nil else { return false }
        if !message.Text.isEmpty && message.MediaType.isEmpty { return true }
        return account.isUsingMacHub && ["image", "video", "document", "audio", "sticker"].contains(message.MediaType)
    }

    private func canEdit(_ message: WhatsAppText) -> Bool {
        guard account.isUsingMacHub, message.canInteract, message.FromMe,
              !message.Text.isEmpty, message.MediaType.isEmpty, message.BananaPoll == nil,
              let timestamp = message.Timestamp else { return false }
        return (0...1200).contains(Date.now.timeIntervalSince(timestamp))
    }

    private func canDeleteForEveryone(_ message: WhatsAppText) -> Bool {
        account.isUsingMacHub && message.canInteract && message.FromMe
    }

    private func attach(_ item: PhotosPickerItem) {
        if let file = attachment?.file { account.stagedMedia.remove(file.path(percentEncoded: false)) }
        let preparing = WhatsAppComposerAttachment(isVideo: WhatsAppMediaPreparation.isVideo(item))
        attachment = preparing
        dismissComposerError()
        let staging = account.stagedMedia
        Task {
            do {
                let file = try await WhatsAppMediaPreparation.prepare(item, staging: staging)
                let thumbnail = await WhatsAppMediaPreparation.thumbnail(of: file, video: preparing.isVideo)
                guard attachment?.id == preparing.id else {
                    staging.remove(file.path(percentEncoded: false))
                    return
                }
                attachment?.file = file
                attachment?.thumbnail = thumbnail
                persistComposerDraft()
            } catch {
                guard attachment?.id == preparing.id else { return }
                attachment = nil
                picked = nil
                persistComposerDraft()
                errors.setComposer(error.localizedDescription)
                retryComposerAction = .attach(item)
            }
        }
    }

    private func discardAttachment() {
        if let file = attachment?.file { account.stagedMedia.remove(file.path(percentEncoded: false)) }
        attachment = nil
        picked = nil
        account.composerDrafts.discardAttachment(owner: owner, chat: chat.id, mentions: mentions.map(MessagingRelayMention.init), staging: account.stagedMedia)
    }

    private func persistComposerDraft() {
        let staged = attachment?.file.map { WhatsAppComposerDraftStore.RestoredAttachment(file: $0, isVideo: attachment?.isVideo ?? false) }
        account.composerDrafts.save(owner: owner, chat: chat.id, mentions: mentions.map(MessagingRelayMention.init), attachment: staged)
    }

    private func dismissComposerError() {
        errors.dismissComposer()
        retryComposerAction = nil
    }

    private func retryComposer() {
        guard let action = retryComposerAction else { return }
        dismissComposerError()
        switch action {
        case let .attach(item):
            attach(item)
        case .send:
            send()
        case let .vote(message, selected):
            Task {
                do {
                    try await account.vote(selected, on: message)
                } catch {
                    errors.setComposer(error.localizedDescription)
                    retryComposerAction = .vote(message, selected)
                }
            }
        }
    }

    @ViewBuilder private var mentionSuggestions: some View {
        if chat.kind == "group", let typed = WhatsAppMention.query(in: draft) {
            let matches = members.filter { typed.isEmpty || account.names.person($0, suggested: "").localizedCaseInsensitiveContains(typed) }
            if !matches.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(matches, id: \.self) { jid in
                            let name = account.names.person(jid, suggested: "")
                            Button {
                                (draft, mentions) = WhatsAppMention.picking(jid: jid, name: name, in: draft, mentions: mentions)
                                persistComposerDraft()
                            } label: {
                                Text(name)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .padding(.horizontal, DS.Space.l)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Mention " + name)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 44 * min(CGFloat(matches.count), 3.5))
                .background(.bar, in: RoundedRectangle(cornerRadius: 22))
                .padding(.horizontal, DS.Space.l)
            }
        }
    }
}

private struct MobileWhatsAppBubbleMeasure: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposedWidth = min(width, proposal.width ?? width)
        return subviews.first?.sizeThatFits(.init(width: proposedWidth, height: nil)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

private struct MobileWhatsAppPendingAction: View {
    let title: String
    let actionTitle: String
    let retry: (() -> Void)?
    let delete: () -> Void
    var failed = true
    @State private var showsActions = false

    var body: some View {
        Button { showsActions = true } label: {
            Image(systemName: failed ? "exclamationmark.circle.fill" : "ellipsis.circle")
                .font(.title3)
                .foregroundStyle(failed ? DS.Palette.danger : DS.Palette.quietText)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(failed ? "Message delivery options" : "Queued message options")
        .confirmationDialog(title, isPresented: $showsActions, titleVisibility: .visible) {
            if let retry { Button(actionTitle, action: retry) }
            Button("Delete Message", role: .destructive, action: delete)
            Button("Cancel", role: .cancel) {}
        }
    }
}

private struct MobileWhatsAppPoll: View {
    let poll: WhatsAppPoll
    let names: WhatsAppNames
    let vote: (String) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsVotes = false

    var body: some View {
        let selected = poll.selection(names: names)
        let counts = poll.options.map(poll.count(for:))
        let total = Double(max(1, counts.reduce(0, +)))
        VStack(alignment: .leading, spacing: 3) {
            Text(poll.question).font(.headline)
            Text(poll.limit == 1 ? "Select one" : "Select one or more")
                .font(.caption).foregroundStyle(DS.Palette.quietText)
            ForEach(Array(poll.options.enumerated()), id: \.offset) { index, option in
                let count = counts[index]
                Button { vote(option) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: selected.contains(option) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(WhatsAppTheme.sendButtonFill(colorScheme))
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(option)
                                Spacer(minLength: 8)
                                Text(count, format: .number).monospacedDigit().foregroundStyle(DS.Palette.quietText)
                            }
                            ProgressView(value: Double(count), total: total)
                                .tint(WhatsAppTheme.sendButtonFill(colorScheme))
                                .accessibilityHidden(true)
                        }
                    }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected.contains(option) ? .isSelected : [])
                .disabled(poll.limit > 1 && selected.count >= poll.limit && !selected.contains(option))
            }
            if !poll.ballots.isEmpty {
                Divider()
                Button("View votes") { showsVotes = true }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
        }
        .frame(width: 220)
        .sheet(isPresented: $showsVotes) {
            NavigationStack {
                List {
                    ForEach(poll.options, id: \.self) { option in
                        Section(option) {
                            ForEach(poll.ballots.keys.filter { poll.ballots[$0]?.contains(option) == true }.sorted(), id: \.self) { jid in
                                Text(names.person(jid, suggested: ""))
                            }
                        }
                    }
                }
                .navigationTitle("Poll votes")
                .toolbar { Button("Done") { showsVotes = false } }
            }
        }
    }
}

private struct MobileWhatsAppBody: View {
    let message: WhatsAppText
    var text: String? = nil
    @Environment(\.openEntityCard) private var openEntityCard
    @Environment(\.whatsAppChatOnScreen) private var chatOnScreen
    @State private var formatted: AttributedString?
    @State private var contact: WhatsAppMention?
    static func containsLink(_ text: String) -> Bool {
        (text.contains(".") || text.contains("://"))
            && MacWhatsAppText.formatted(text, mentions: []).runs.contains { $0.link != nil }
    }

    var body: some View {
        Text(formatted ?? AttributedString(text ?? message.body))
            .task(id: text ?? message.body) {
                let body = text ?? message.body
                let value = await Task.detached { MacWhatsAppText.formatted(body, mentions: message.mentions ?? []) }.value
                if !Task.isCancelled { formatted = value }
            }
            .environment(\.openURL, OpenURLAction { url in
                if url.scheme == "banana-mention", let index = Int(url.lastPathComponent), let mentions = message.mentions, mentions.indices.contains(index) {
                    let mention = mentions[index]
                    if let openEntityCard {
                        openEntityCard(EntityCardRequest(reference: EntityReference(endpoint: .whatsApp(mention.jid), name: mention.name, context: "WhatsApp", phone: mention.phone), chatOnScreen: chatOnScreen))
                    } else {
                        contact = mention
                    }
                    return .handled
                }
                return LinkPolicy.allowed(url) == nil ? .discarded : .systemAction
            })
            .sheet(isPresented: Binding(get: { contact != nil }, set: { if !$0 { contact = nil } })) {
                if let contact {
                    MobileEntityCard(reference: EntityReference(endpoint: .whatsApp(contact.jid), name: contact.name, context: "WhatsApp", phone: contact.phone), chatOnScreen: chatOnScreen)
                }
            }
    }
}

private struct MobileWhatsAppMedia: View {
    let row: WhatsAppText
    @Binding var preview: URL?
    let width: CGFloat
    @State private var thumbnail: UIImage?
    @State private var file: URL?
    @State private var loading = false
    @State private var failed = false
    @State private var attempt = 0

    private var label: WhatsAppText.MediaDisplay { row.mediaDisplay }
    private var showsPlayBadge: Bool { row.MediaType == "video" || row.MediaType == "gif" }
    private var visual: Bool { row.isPhoto || showsPlayBadge }
    private var spokenLabel: String {
        if failed { return "Retry " + label.title }
        guard visual, thumbnail != nil else { return label.title }
        return row.isPhoto ? "Photo" : row.MediaType == "gif" ? "GIF" : "Video"
    }

    var body: some View {
        Group {
            if row.isSticker, let file {
                MobileWhatsAppSticker(file: file, thumbnail: thumbnail)
                    .frame(width: 144, height: 144)
                    .accessibilityLabel("Sticker")
            } else if row.MediaType == "audio", let file {
                MobileWhatsAppVoiceNote(url: file)
            } else {
                Button {
                    if let file, !row.isSticker, row.MediaType != "audio" { preview = file }
                    else { Task { await load(open: true, recover: attempt > 0) } }
                } label: {
                    if visual || row.isSticker {
                        visualLabel
                    } else {
                        documentLabel
                    }
                }
                .buttonStyle(.plain)
                .disabled(loading)
                .accessibilityLabel(spokenLabel)
            }
        }
        .task(id: row.id) {
            if visual || row.isSticker || row.MediaType == "audio" {
                await load(open: false, recover: false)
            }
        }
    }

    private var visualLabel: some View {
        let size = row.isSticker ? 144 : width
        return Color.clear
            .frame(width: size, height: row.isSticker ? size : size * 0.75)
            .overlay {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else {
                    ZStack {
                        if !row.isSticker { Rectangle().fill(.quaternary) }
                        if loading { ProgressView() }
                        else { Image(systemName: failed ? "arrow.clockwise" : label.symbol) }
                    }
                }
            }
            .clipped()
            .overlay {
                if showsPlayBadge && thumbnail != nil {
                    Image(systemName: "play.circle.fill").font(.system(size: 44))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.55))
                }
            }
            .contentShape(Rectangle())
    }

    private var documentLabel: some View {
        HStack(spacing: 8) {
            Group {
                if loading { ProgressView().controlSize(.small) }
                else { Image(systemName: failed ? "arrow.clockwise" : label.symbol) }
            }
            .frame(width: 36, height: 36)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(failed ? "Retry " + label.title : label.title).lineLimit(2)
                let ext = (label.title as NSString).pathExtension
                if !ext.isEmpty {
                    Text(ext.uppercased()).font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
            }
        }
        .font(.subheadline)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func load(open: Bool, recover: Bool) async {
        guard !loading else { return }
        loading = true
        failed = false
        attempt += 1
        defer { loading = false }
        do {
            let url = try await MobileWhatsApp.shared.media(row, recover: recover)
            guard !Task.isCancelled else { return }
            if row.isPhoto || row.isSticker {
                let rendered = await Task.detached {
                    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 480] as CFDictionary) else { return nil as UIImage? }
                    return UIImage(cgImage: image)
                }.value
                guard !Task.isCancelled else { return }
                guard let rendered else {
                    failed = true
                    return
                }
                thumbnail = rendered
            } else if showsPlayBadge {
                thumbnail = await WhatsAppMediaPreparation.thumbnail(of: url, video: true)
            }
            file = url
            if open && !row.isSticker && row.MediaType != "audio" { preview = url }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
    }
}

private struct MobileWhatsAppAlbumGrid: View {
    let photos: [WhatsAppText]
    let width: CGFloat
    let onOpen: (Int, URL) -> Void

    var body: some View {
        let half = (width - 2) / 2
        VStack(spacing: 2) {
            switch photos.count {
            case 0: EmptyView()
            case 1: tile(0, width: width, height: width * 0.75)
            case 2: HStack(spacing: 2) { tile(0, width: half, height: half); tile(1, width: half, height: half) }
            case 3:
                tile(0, width: width, height: width * 0.47)
                HStack(spacing: 2) { tile(1, width: half, height: half); tile(2, width: half, height: half) }
            default:
                HStack(spacing: 2) { tile(0, width: half, height: half); tile(1, width: half, height: half) }
                HStack(spacing: 2) { tile(2, width: half, height: half); tile(3, width: half, height: half) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("whatsapp.album.grid")
    }

    private func tile(_ index: Int, width: CGFloat, height: CGFloat) -> some View {
        MobileWhatsAppAlbumTile(row: photos[index], overflowCount: index == 3 ? max(0, photos.count - 4) : 0,
                                width: width, height: height) { onOpen(index, $0) }
    }
}

struct MobileWhatsAppAlbumTile: View {
    let row: WhatsAppText
    let overflowCount: Int
    let width: CGFloat
    let height: CGFloat
    let onOpen: (URL) -> Void
    @State private var thumbnail: UIImage?
    @State private var file: URL?
    @State private var loading = false
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Button {
            guard !loading else { return }
            if let file {
                onOpen(file)
            } else {
                Task { await load(open: true, recover: attempt > 0) }
            }
        } label: {
            Color.clear.frame(width: width, height: height).overlay {
                ZStack {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color.secondary.opacity(0.12)
                        if loading {
                            ProgressView().controlSize(.small)
                        } else if failed {
                            Image(systemName: "arrow.clockwise")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            Image(systemName: "photo")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if overflowCount > 0 {
                        Color.black.opacity(0.45)
                        Text("+\(overflowCount)")
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(.ultraThinMaterial, in: Capsule())
                            .environment(\.colorScheme, .dark)
                    }
                }
            }
            .clipped()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(loading)
        .accessibilityLabel(overflowCount > 0 ? "Photo, plus \(overflowCount) more" : "Photo")
        .task(id: row.id) {
            await load(open: false, recover: false)
        }
    }

    private func load(open: Bool, recover: Bool) async {
        guard !loading else { return }
        loading = true
        failed = false
        attempt += 1
        defer { loading = false }
        do {
            let url = try await MobileWhatsApp.shared.media(row, recover: recover)
            guard !Task.isCancelled else { return }
            let rendered = await Task.detached {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 480,
                      ] as CFDictionary) else { return nil as UIImage? }
                return UIImage(cgImage: image)
            }.value
            guard !Task.isCancelled else { return }
            guard let rendered else {
                failed = true
                return
            }
            thumbnail = rendered
            file = url
            if open { onOpen(url) }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
    }
}

private struct MobileWhatsAppReplyBar: View {
    let title: String
    let excerpt: String
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: DS.Space.s) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color.accentColor)
                .frame(width: 3, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(excerpt)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            Spacer(minLength: DS.Space.xs)
            Button(action: onCancel) {
                PaletteDismissIcon(size: 17)
                    .frame(width: DS.Row.minHeight, height: DS.Row.minHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel reply")
            .accessibilityIdentifier("whatsapp.composer.cancelReply")
        }
        .padding(.top, DS.Space.xs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("whatsapp.composer.replyBar")
    }
}

private struct MobileWhatsAppForwardSheet: View {
    @ObservedObject var account: MobileWhatsApp
    let message: WhatsAppText
    let onForward: (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var sendingTo: String?
    @State private var error: String?

    private var candidates: [WhatsAppChat] {
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return account.chats.filter { candidate in
            trimmed.isEmpty || account.names.title(candidate).localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                Section {
                    ForEach(candidates) { candidate in
                        let title = account.names.title(candidate)
                        Button {
                            guard sendingTo == nil else { return }
                            sendingTo = candidate.jid
                            error = nil
                            Task {
                                defer { sendingTo = nil }
                                do {
                                    try await onForward(candidate.jid)
                                    dismiss()
                                } catch {
                                    self.error = error.localizedDescription
                                }
                            }
                        } label: {
                            HStack(spacing: DS.Space.m) {
                                MobileWhatsAppPortrait(jid: candidate.jid, size: DS.Row.iconTile) {
                                    Monogram(initial: MailFace.initial(name: title, address: candidate.jid),
                                             hue: MailFace.hue(candidate.jid), size: DS.Row.iconTile)
                                }
                                .frame(width: DS.Row.iconTile, height: DS.Row.iconTile)
                                .clipShape(Circle())
                                Text(title)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: DS.Space.s)
                                if sendingTo == candidate.jid {
                                    ProgressView().controlSize(.small)
                                }
                            }
                            .frame(minHeight: DS.Row.minHeight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(sendingTo != nil)
                    }
                }
            }
            .searchable(text: $search, prompt: "Search chats")
            .navigationTitle("Forward to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetClose { dismiss() }
            }
        }
    }
}


extension MobileWhatsApp: MessagesChatFeed {
    var isLinked: Bool { isAccessAllowed && (status.Linked || !(ownerAccount ?? "").isEmpty) }
    var ownerAccount: String? {
        guard isAccessAllowed else { return nil }
        if isUsingMacHub { return relayClient.ownerJID }
        if let linked = directStatus.linked_jid, !linked.isEmpty { return linked }
        return savedLinkedJID
    }
    var supportsUnarchive: Bool { true }
    var hasMoreChats: Bool { isAccessAllowed && !isUsingMacHub && activeInbox.moreChats }
    var hasMoreUnreadChats: Bool {
        guard isAccessAllowed, !isUsingMacHub else { return false }
        let current = activeInbox
        return current.unreadChats == nil ? current.moreChats : current.moreUnreadChats
    }

    func requestMoreChats(limit: Int, unreadOnly: Bool) {
        guard isAccessAllowed, !isUsingMacHub, limit > listLimit else { return }
        listLimit = limit
        Task { try? await refresh(unread: unreadOnly, limit: limit) }
    }

    var chatSummaries: [MessagesChatSummary] {
        guard isAccessAllowed else { return [] }
        let current = activeInbox
        return current.chats.map { summaryWithDraft($0, inbox: current) }
    }

    var unreadChatSummaries: [MessagesChatSummary]? {
        guard isAccessAllowed, !isUsingMacHub else { return nil }
        let current = activeInbox
        return current.unreadChats?.map { summaryWithDraft($0, inbox: current) }
    }

    private func summaryWithDraft(_ chat: WhatsAppChat, inbox: Inbox) -> MessagesChatSummary {
        let owner = ownerAccount
        var summary = readChanges.applying(to: inbox.summary(for: chat, pending: pendingMessages(in: chat.jid)), account: owner)
        summary.draftPreview = owner.flatMap { draftPreview(owner: $0, chat: chat.id) }
        return summary
    }

    var draftChatSummaries: [MessagesChatSummary] {
        guard isAccessAllowed, let owner = ownerAccount else { return [] }
        let current = activeInbox
        var candidates = draftIndex(owner: owner)
        for chat in current.chats { candidates[chat.id] = chat }
        return candidates.values.compactMap { chat in
            guard let preview = draftPreview(owner: owner, chat: chat.id) else { return nil }
            let summary = current.summary(for: chat, pending: [])
            return MessagesChatSummary(jid: summary.jid, title: summary.title, preview: summary.preview, lastDate: summary.lastDate,
                                       isUnread: false, isArchived: summary.isArchived, isGroup: summary.isGroup, isDraft: true,
                                       draftPreview: preview)
        }
    }

    var chatsChanged: AnyPublisher<Void, Never> {
        chatsSubject.eraseToAnyPublisher()
    }

    func setArchived(_ archived: Bool, chatJID: String) async throws {
        guard isAccessAllowed else { throw MobileWhatsAppRelayError.unavailable }
        try await changeChat(chatJID, action: archived ? "archive" : "unarchive")
        try? await refresh(unread: false, limit: max(50, chats.count))
    }

    func setRead(_ isRead: Bool, chatJID: String) async throws {
        guard isAccessAllowed, let owner = ownerAccount else { throw MobileWhatsAppRelayError.unavailable }
        let id = try read(chatJID, through: nil, owner: owner, read: isRead)
        if case .refused(let reason) = await readChanges.settle(id) { throw MobileWhatsAppRelayError.actionFailed(reason) }
        try? await refresh(unread: false, limit: max(50, chats.count))
    }

    func searchChats(query: String, limit: Int) async -> [MessagesChatSummary] {
        guard let owner = ownerAccount else { return [] }
        if isUsingMacHub {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return Array(chatSummaries.prefix(limit)) }
            let archived = await relayClient.archivedChats(matching: trimmed, limit: limit)
            guard ownerAccount == owner, isUsingMacHub else { return [] }
            let inbox = activeInbox
            return archived.map { inbox.summary(for: $0, pending: pendingMessages(in: $0.jid)) } + Array(
                chatSummaries.filter {
                    $0.title.localizedCaseInsensitiveContains(trimmed)
                        || $0.preview.localizedCaseInsensitiveContains(trimmed)
                }
                .prefix(limit)
            )
        }
        do {
            let data = try await transport.run(.init(op: "chats", text: query, limit: limit, unread: false))
            guard owner == ownerAccount, !isUsingMacHub else { return [] }
            let inbox = activeInbox
            return try WhatsAppInbox.chats(data, includingArchived: true).map { inbox.summary(for: $0, pending: pendingMessages(in: $0.jid)) }
        } catch {
            return []
        }
    }
}
#endif

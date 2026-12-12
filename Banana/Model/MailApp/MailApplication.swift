#if !BANANA_PUBLIC
import Foundation
import Combine

@MainActor final class MailApplication: ObservableObject {
    struct PendingPushOpen {
        let conversation: MailConversationID
        let messageID: String?
    }

    static let shared = MailApplication()
    @Published private(set) var session: MailSession?
    @Published private(set) var failed = false
    @Published private(set) var loading = false
    var pendingPushOpen: PendingPushOpen?
    private var startup: Task<Void, Never>?
    private var accessObservation: AnyCancellable?
    private var accessRefresh: Task<Void, Never>?

    func refreshAccount() async {
        await BananaAccount.shared.refreshShared()
    }

    func startIfOutgoingWorkWaits() {
        guard session == nil, MailOutgoingMirror.isSet(), MailPushWake.mailWasOpened else { return }
        start()
    }

    func start() {
        guard session == nil, startup == nil else { return }
        #if DEBUG && targetEnvironment(simulator)
        if MailRemovalReviewFixture.enabled {
            loading = true; failed = false
            startup = Task {
                do { installSession(MailSession.installLive(try await MailRemovalReviewFixture.make())) }
                catch { failed = true }
                loading = false; startup = nil
            }
            return
        }
        #endif
        if let fixture = MailSession.shared { installSession(fixture); return }
        loading = true; failed = false
        startup = Task {
            do {
                let account = BananaAccount.shared
                let needsMembership = account.account == nil && FeatureAccessStore.shared.cachedMailAccounts == nil
                let refresh = Task { await refreshAccount() }
                let access = MailCloudAccess()
                let (stores, intent) = try await Task.detached(priority: .userInitiated) {
                    let root = AppSupport.directory.appendingPathComponent("BananaMail", isDirectory: true)
                    let directories = try MailDirectories(root: root)
                    return (try MailStores.open(directories, migrations: MailSlices.migrations()),
                            try MailIntentStore(directories: directories))
                }.value
                if needsMembership { await refresh.value }
                let api = GmailHTTP(cloudTransport: { path, reference, query, method, body in
                        try await BananaAccount.shared.mailRequest(path: path, reference: reference, query: query, method: method, body: body)
                    }, draftTransport: { reference, body in
                        try await BananaAccount.shared.mailDraftRequest(reference: reference, body: body)
                    }, partTransport: { reference, operation, hash, data in
                        try await BananaAccount.shared.mailAttachmentRequest(reference: reference, operation: operation, hash: hash, data: data)
                    }, networkAllowed: { FeatureAccessStore.network.allows("email") })
                let feed = CloudMailFeed(reference: { account in try await access.mailAccessToken(accountID: account).value },
                    transport: { kind, reference, body in
                        guard FeatureAccessStore.network.allows("email") else { throw GmailError.networkDisabled }
                        return try await BananaAccount.shared.mailFeedRequest(kind: kind, reference: reference, body: body)
                    })
                let source = MailLiveSource(stores: stores, access: access, api: api, cloudFeed: feed,
                    senderPolicyAPI: CloudMailSenderPolicy(feed: feed), deliveryAllowed: { _ in
                        FeatureAccessStore.shared.allows("email")
                    })
                try await source.prepareActions(intent: intent)
                source.reportReadFailure = { PlaybackDiagnostics.shared.log("mail read", $0) }
                accessObservation = BananaAccount.shared.$account.map { $0?.google }.removeDuplicates().dropFirst().map { _ in () }
                    .merge(with: FeatureAccessStore.shared.$publishedMailContext.removeDuplicates().dropFirst().map { _ in () })
                    .sink { [weak self, weak source] _ in
                        guard let self, self.accessRefresh == nil else { return }
                        self.accessRefresh = Task { @MainActor [weak self, weak source] in
                            self?.accessRefresh = nil
                            guard let self, let source else { return }
                            do { try await self.reconcileDrafts(source, intent: intent, api: api) }
                            catch { source.status.value.store = .cannotSave(.unavailable) }
                            source.accessChanged()
                            self.syncVoiceRetention(for: source)
                        }
                    }
                try await reconcileDrafts(source, intent: intent, api: api)
                syncVoiceRetention(for: source)
                installSession(MailSession.installLive(source))
                Task.detached(priority: .utility) { stores.checkpointOversizedLogs() }
            } catch {
                let reason = (error as? MailStoreError).map(String.init(describing:))
                    ?? "\(String(reflecting: type(of: error))); code=\((error as NSError).code)"
                PlaybackDiagnostics.shared.log("mail startup", "failed: \(reason)")
                failed = true
            }
            loading = false; startup = nil
        }
    }

    func readySession() async -> MailSession? {
        start()
        await startup?.value
        return session
    }

    private func reconcileDrafts(_ source: MailLiveSource, intent: MailIntentStore, api: any GmailDraftAPI) async throws {
        let scope = FeatureAccessStore.shared.mailContext
        if source.draftContext != scope, let session {
            session.closeComposer()
            session.keptNewDraft = nil
            session.pendingSend = nil
            session.pendingDeliveryReceipts.removeAll()
            session.pendingDeliveryRetries.removeAll()
        }
        try await source.prepareDrafts(intent: intent, scope: scope, api: api,
            contextAllowed: { await MainActor.run { FeatureAccessStore.shared.mailContext == scope } },
            compose: { try GmailDraftComposition(snapshot: $0) })
    }

    static func voiceFeedback(for source: MailSource) -> (@Sendable (MailVoiceDraftEvent) -> Void)? {
        guard source.liveMailSource != nil else { return nil }
        return { event in
            MailApplication.voiceWrites.async {
                try? MailVoiceFeedbackStore(baseDirectory: MailVoiceFeedbackStore.defaultDirectory).append(event)
            }
        }
    }

    private nonisolated static let voiceWrites = DispatchQueue(label: "MailVoiceFeedback", qos: .utility)

    private func installSession(_ created: MailSession) {
        created.onConversationNotificationClear = { account, thread, message in
            MailPushes.cleared(
                BananaService.MailPushTarget(account: account.lowercased(), thread: thread, message: message),
                tellService: true
            )
        }
        created.onRequestConversationLoad = { [weak self, weak created] id, hintMessageID, reader in
            guard let self, let created else { return }
            self.loadConversation(in: created, id: id, hintMessageID: hintMessageID, reader: reader)
        }
        created.onVoiceFeedback = Self.voiceFeedback(for: created.source)
        if let pending = pendingPushOpen {
            pendingPushOpen = nil
            created.openFromPush(pending.conversation, hintMessageID: pending.messageID)
        }
        session = created
    }

    private func loadConversation(in session: MailSession, id: MailConversationID, hintMessageID: String?, reader: MailReaderModel) {
        guard let source = session.source.liveMailSource else { return }
        reader.setRemoteLoadState(.loading) { [weak self, weak session, weak reader] in
            guard let self, let session, let reader else { return }
            self.loadConversation(in: session, id: id, hintMessageID: hintMessageID, reader: reader)
        }
        Task { @MainActor [weak reader] in
            let result = await source.loadConversationOnDemand(id, hintMessageID: hintMessageID)
            guard let reader else { return }
            switch result {
            case .loaded:
                reader.setRemoteLoadState(.idle)
            case .notFound:
                reader.setRemoteLoadState(.notFound)
            case .failed:
                reader.setRemoteLoadState(.failed)
            }
        }
    }

    private func syncVoiceRetention(for source: MailLiveSource) {
        let connectedIDs = source.accounts.filter { $0.state == .connected }.map(\.id)
        #if os(macOS) && BANANA_AI
        if !connectedIDs.isEmpty {
            MailVoiceAdapterManager.shared.cancelPendingPurge(accounts: connectedIDs)
        } else {
            MailVoiceAdapterManager.shared.sweepExpiredPurges()
        }
        #else
        if !connectedIDs.isEmpty {
            try? MailVoiceDataRetention.shared.cancelPendingPurge(accounts: connectedIDs)
        }
        _ = try? MailVoiceDataRetention.shared.purgeExpired()
        #endif
    }
}

#endif

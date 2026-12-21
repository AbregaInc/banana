#if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
import BananaMCP
import Combine
import CryptoKit
import Foundation
import Network
import Security
#if os(iOS)
import UIKit
#endif

@MainActor
final class DesktopAssistantLink: ObservableObject, DesktopPeerSyncSource {
    static let shared = DesktopAssistantLink()
    static let didChangeNotification = Notification.Name("BananaDesktopAssistantLinkDidChange")

    struct Model: Codable, Equatable, Sendable {
        let modelId: String
        let name: String
        let contextWindow: Int
        let maxTokens: Int
        let thinkingLevel: String
        var directToolUse: Bool? = nil
        var loaded: Bool? = nil

        var agent: [String: Any] {
            var dict: [String: Any] = [
                "modelId": modelId, "name": name, "contextWindow": contextWindow,
                "maxTokens": maxTokens, "thinkingLevel": thinkingLevel,
            ]
            if directToolUse == true { dict["directToolUse"] = true }
            return dict
        }

        var status: [String: Any] {
            ["available": true, "reason": name, "contextWindow": contextWindow, "modelName": name]
        }
    }

    struct LinkedDevice: Identifiable, Codable, Equatable, Sendable {
        enum Source: String, Codable, Equatable, Sendable {
            case account
            case qr
        }

        var id: String
        var name: String
        var platform: String
        var publicKey: String
        var source: Source
        var lastRoute: String?
        var lastSeenAt: Date?
        var isDisconnected: Bool

        var route: DesktopPeerLink.Route? {
            lastRoute.flatMap(DesktopPeerLink.Route.init(rawValue:))
        }
    }

    struct DiscoveredHost: Identifiable, Codable, Equatable, Sendable {
        var id: String
        var name: String
        var publicKey: String
        var tailscaleAddress: String?
        var hostingEnabled: Bool
        var source: LinkedDevice.Source
        var updatedAtMS: Int64
        var whatsAppLinked: Bool? = nil

        var publicKeyData: Data? {
            Data(base64Encoded: publicKey)
        }

        var target: DesktopPeerLink.HostTarget? {
            guard let data = publicKeyData, data.count == 32 else { return nil }
            return DesktopPeerLink.HostTarget(hostDeviceId: id, hostName: name, hostPublicKey: data)
        }
    }

    private struct EnrollmentPayload: Codable, Sendable {
        var deviceId: String
        var name: String
        var platform: String
        var token: String?
        var accountEnvelope: DesktopPeerSyncEnvelope?
    }

    private struct PersistedMacState: Codable {
        var linkedDevices: [String: LinkedDevice] = [:]
        var revokedDeviceIDs: Set<String> = []
        var revokedPublicKeys: Set<String> = []
    }

    private struct PersistedClientState: Codable {
        var enrolledHosts: [String: DiscoveredHost] = [:]
        var selectedHostID: String?
        var locallyDisconnectedHostIDs: Set<String> = []
        var revokedByHostNames: [String: String] = [:]
        var autoTailscaleAddress: String?
        var hostMemory: DesktopHostMemory?
        var answeringHostIDs: [String: String]?
    }

    private static let enroll = "desktop.enroll.v2"
    private static let hello = "desktop.hello.v1"
    private static let describe = "assistant.model.v1"
    private static let infer = "assistant.generate.v1"
    private static let inferStream = "assistant.generate.v2"
    private static let mcp = "desktop.mcp.v1"
    private static let sync = "assistant.sync.v1"

    private static let addressKey = "desktopLink.tailscaleAddress"
    private static let tailscalePreferenceKey = "desktopLink.allowTailscale"
    private static let peerMailKey = "desktopLink.allowPeerMail"
    private static let hostingDisabledKey = "desktopLink.hostingDisabled"
    private static let cloudEnabledKey = "desktopLink.cloudEnabled"
    private static let bootstrapSecretAccount = "desktop-bootstrap-v2"

    static var hasSavedPairing: Bool {
        #if os(macOS)
        !UserDefaults.standard.bool(forKey: hostingDisabledKey)
        #else
        UserDefaults.standard.bool(forKey: "desktopLink.hasPairing")
        #endif
    }

    @Published private(set) var isPaired = false

    private var started = false
    private var accountCancellable: AnyCancellable?
    private var syncedRecords: [String: DesktopPeerRecord] = [:]
    private var lastPublishedOwnRecordID: String?
    private var lastPublishedOwnRecord: DesktopPeerRecord?
    private var storeCaptureInjected = false

    #if os(macOS)
    @Published private(set) var status = ""
    @Published private(set) var hosting = false
    @Published private(set) var hostingEnabled = !UserDefaults.standard.bool(forKey: hostingDisabledKey)
    @Published private(set) var cloudEnabled: Bool = {
        if UserDefaults.standard.object(forKey: cloudEnabledKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: cloudEnabledKey)
    }()
    @Published private(set) var cloudConnected = false
    @Published private(set) var activePeerRequests = 0
    @Published private(set) var linkedDevices: [LinkedDevice] = []
    @Published private(set) var activeDeviceIDs: Set<String> = []

    private var macState = PersistedMacState()
    private var cachedBootstrapSecret: Data?
    private var detectedTailscaleAddress: String?
    private var cloudHost: Task<Void, Never>?
    private var listener: NWListener?
    private var advertisedWhatsAppLinked: Bool?
    private var whatsAppCancellable: AnyCancellable?
    private var hostRetry = DesktopHostRetry()
    private var hostRetryTask: Task<Void, Never>?
    private var connections: [UUID: NWConnection] = [:]
    private var activeConnectionsByDevice: [String: Set<UUID>] = [:]
    private var activeCloudJobsByDevice: [String: Set<String>] = [:]
    private var hostActivity: NSObjectProtocol?
    #else
    @Published private(set) var targetHost: DiscoveredHost? {
        didSet {
            if oldValue?.target != targetHost?.target { mcpTargetGeneration &+= 1 }
            isPaired = targetHost != nil
            PlaybackDiagnostics.shared.log("🖥 link", "host \(targetHost?.name ?? "none"), \(availableHosts.count) available")
            if targetHost != nil {
                UserDefaults.standard.set(true, forKey: "desktopLink.hasPairing")
            } else {
                UserDefaults.standard.removeObject(forKey: "desktopLink.hasPairing")
            }
        }
    }
    @Published private(set) var availableHosts: [DiscoveredHost] = []
    @Published private(set) var disconnectedByHostName: String?
    @Published private(set) var allowTailscale = false
    @Published private(set) var tailscaleAddress = ""
    @Published private(set) var allowPeerMail = true
    @Published private(set) var lastModelError: String?
    @Published private(set) var lastConnectedRoute: DesktopPeerLink.Route?
    @Published private(set) var lastConnectedModel: Model?
    @Published private(set) var isProbingAvailability = false
    @Published private(set) var hasProbedAvailability = false

    private var lastProbeCompletedAt: Date?
    private var activeModelProbe: Task<Model?, Never>?
    private var probeGeneration: UInt64 = 0
    private var clientState = PersistedClientState()
    #endif

    private init() {
        loadPersistedState()
        #if os(macOS)
        isPaired = hostingEnabled
        #else
        restoreTailscaleSettings()
        restorePeerMailSettings()
        reconcileHosts()
        #endif
    }

    var recipient: String? {
        #if os(macOS)
        DesktopDeviceIdentity.shared.serviceName
        #else
        targetHost?.target?.serviceName
        #endif
    }

    func start() {
        guard !started else {
            reconcileForAccountChange()
            return
        }
        started = true
        loadPersistedState()

        accountCancellable = BananaAccount.shared.$account
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.reconcileForAccountChange()
            }

        #if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        let whatsApp = MacWhatsAppAccount.shared
        advertisedWhatsAppLinked = Self.whatsAppLinked(account: whatsApp.accountID, connection: whatsApp.connection)
        whatsAppCancellable = whatsApp.$accountID.combineLatest(whatsApp.$connection)
            .map { Self.whatsAppLinked(account: $0, connection: $1) }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] linked in
                guard let self, self.advertisedWhatsAppLinked != linked else { return }
                self.advertisedWhatsAppLinked = linked
                PlaybackDiagnostics.shared.log("🖥 link", "WhatsApp \(linked ? "linked" : "not linked") on this Mac")
                self.publishOwnPeerRecordIfNeeded()
            }
        #endif

        reconcileForAccountChange()
    }

    #if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    private static func whatsAppLinked(account: String?, connection: MacWhatsAppAccount.Connection) -> Bool {
        DesktopPeerRecord.whatsAppLinked(available: FeatureAccessStore.shared.whatsAppAvailable, account: account,
                                         sessionLost: connection == .revoked || connection == .failed)
    }
    #endif

    func forget() throws {
        #if os(macOS)
        setHostingEnabled(false)
        macState = PersistedMacState()
        savePersistedState()
        rebuildLinkedDevicesList()
        #else
        UserDefaults.standard.removeObject(forKey: Self.addressKey)
        UserDefaults.standard.removeObject(forKey: Self.tailscalePreferenceKey)
        disconnectFromMac()
        restoreTailscaleSettings()
        #endif
        postDidChange()
    }

    func clearSyncedPeerDataForAccountChange() {
        accountKeyRefresh?.cancel()
        accountKeyRefresh = nil
        accountKeyAdopted = false
        syncedRecords.removeAll()
        lastPublishedOwnRecordID = nil
        lastPublishedOwnRecord = nil
        #if os(macOS)
        macState.linkedDevices = macState.linkedDevices.filter { $0.value.source == .qr }
        savePersistedState()
        rebuildLinkedDevicesList()
        #else
        if !storeCaptureInjected {
            clientState.autoTailscaleAddress = nil
            clientState.hostMemory = nil
            savePersistedState()
            reconcileHosts()
        }
        #endif
        postDidChange()
    }

    func syncSnapshotDesktopPeers() -> [String: DesktopPeerRecord] {
        guard BananaAccount.shared.isSignedIn,
              let own = lastPublishedOwnRecord ?? buildOwnPeerRecord() else {
            return [:]
        }
        return [DesktopPeerSyncAdapter.recordID(for: own.deviceId): own]
    }

    func adoptSyncedDesktopPeers(_ incoming: [(id: String, record: DesktopPeerRecord)]) -> [String: SyncApplied] {
        var result: [String: SyncApplied] = [:]
        let myDeviceID = DesktopDeviceIdentity.shared.deviceId
        for (id, record) in incoming {
            result[id] = .taken
            guard record.deviceId != myDeviceID else { continue }
            syncedRecords[id] = record
        }
        #if os(macOS)
        reconcileSyncedClients()
        #else
        PlaybackDiagnostics.shared.log("🖥 link", "adopted \(incoming.count) peer record(s), \(syncedRecords.values.filter { $0.role == .host }.count) host(s) known")
        rememberHosts()
        reconcileHosts()
        #endif
        return result
    }

    func removeSyncedDesktopPeers(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        for id in ids {
            syncedRecords.removeValue(forKey: id)
        }
        #if os(macOS)
        reconcileSyncedClients()
        #else
        rememberHosts()
        reconcileHosts()
        #endif
    }

    #if !os(macOS)
    private func rememberHosts() {
        var memory = clientState.hostMemory ?? DesktopHostMemory()
        guard memory.remember(syncedRecords) else { return }
        clientState.hostMemory = memory
        savePersistedState()
    }
    #endif

    func noteMissingDesktopPeerSyncKey() {
        guard !loggedMissingPeerKey else { return }
        loggedMissingPeerKey = true
        PlaybackDiagnostics.shared.log("🖥 link", "host records wait for the account key")
    }

    private var loggedMissingPeerKey = false

    private func postDidChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    private func reconcileForAccountChange() {
        refreshAccountKey()
        #if os(macOS)
        if BananaAccount.shared.isSignedIn && UserDefaults.standard.object(forKey: Self.hostingDisabledKey) == nil {
            hostingEnabled = true
        }
        isPaired = hostingEnabled
        if hostingEnabled {
            startHosting()
            Task { [weak self] in
                let detected = await DesktopTailscaleAddress.detect()
                guard let self else { return }
                if self.detectedTailscaleAddress != detected {
                    self.detectedTailscaleAddress = detected
                    self.publishOwnPeerRecordIfNeeded()
                }
            }
        } else {
            stopHosting()
        }
        publishOwnPeerRecordIfNeeded()
        #else
        reconcileHosts()
        publishOwnPeerRecordIfNeeded()
        #endif
    }

    private var accountKeyRefresh: Task<Void, Never>?
    private var accountKeyAdopted = false

    private func refreshAccountKey() {
        guard BananaAccount.shared.isSignedIn, !accountKeyAdopted, accountKeyRefresh == nil else { return }
        accountKeyRefresh = Task { [weak self] in
            let raw = await BananaAccount.shared.linkKey()
            guard let self else { return }
            self.accountKeyRefresh = nil
            guard let raw, let changed = DesktopPeerSyncCrypto.shared.adoptAccountKeyBase64(raw) else {
                PlaybackDiagnostics.shared.log("🖥 link", "account key not received")
                return
            }
            self.accountKeyAdopted = true
            PlaybackDiagnostics.shared.log("🖥 link", changed ? "account key adopted" : "account key current")
            guard await SpaceSyncLaunch.adaptersJoined() else { return }
            self.lastPublishedOwnRecord = nil
            self.publishOwnPeerRecordIfNeeded()
            SpaceSyncLaunch.replay(types: [DesktopPeerSyncAdapter.type])
        }
    }

    private func publishOwnPeerRecordIfNeeded() {
        guard BananaAccount.shared.isSignedIn, DesktopPeerSyncCrypto.shared.canSeal() else {
            return
        }
        guard let record = buildOwnPeerRecord() else { return }
        let recordID = DesktopPeerSyncAdapter.recordID(for: record.deviceId)
        if let previousID = lastPublishedOwnRecordID, previousID != recordID {
            SyncReport.deleted(DesktopPeerSyncAdapter.type, [previousID])
        }
        if let existing = lastPublishedOwnRecord, peerRecordsEqualIgnoringTimestamp(existing, record) {
            return
        }
        lastPublishedOwnRecordID = recordID
        lastPublishedOwnRecord = record
        SyncReport.changed(DesktopPeerSyncAdapter.type, [recordID])
        SpaceSyncLaunch.sync(reason: "desktop-peer-publish")
    }

    private func buildOwnPeerRecord() -> DesktopPeerRecord? {
        let identity = DesktopDeviceIdentity.shared
        let nowMS = Int64((Date().timeIntervalSince1970 * 1_000).rounded())
        #if os(macOS)
        return DesktopPeerRecord(
            deviceId: identity.deviceId,
            name: Self.localDeviceName,
            platform: "macos",
            role: .host,
            publicKey: identity.publicKeyBase64,
            serviceName: identity.serviceName,
            tailscaleAddress: detectedTailscaleAddress,
            hostingEnabled: hostingEnabled,
            revokedDeviceIDs: Array(macState.revokedDeviceIDs).sorted(),
            revokedPublicKeys: Array(macState.revokedPublicKeys).sorted(),
            updatedAtMS: nowMS,
            whatsAppLinked: advertisedWhatsAppLinked
        )
        #else
        return DesktopPeerRecord(
            deviceId: identity.deviceId,
            name: Self.localDeviceName,
            platform: Self.localPlatform,
            role: .client,
            publicKey: identity.publicKeyBase64,
            serviceName: nil,
            tailscaleAddress: nil,
            hostingEnabled: nil,
            revokedDeviceIDs: nil,
            revokedPublicKeys: nil,
            updatedAtMS: nowMS
        )
        #endif
    }

    private func peerRecordsEqualIgnoringTimestamp(_ lhs: DesktopPeerRecord, _ rhs: DesktopPeerRecord) -> Bool {
        var a = lhs
        var b = rhs
        a.updatedAtMS = 0
        b.updatedAtMS = 0
        return a == b
    }

    private static var localDeviceName: String {
        #if os(macOS)
        let hostName = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return hostName.isEmpty ? "Mac" : hostName
        #else
        let deviceName = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !deviceName.isEmpty { return deviceName }
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    private static var localPlatform: String {
        #if os(macOS)
        "macos"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        #endif
    }

    private static var desktopLinkDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "DesktopLink", directoryHint: .isDirectory)
    }

    private static var peersStateURL: URL {
        desktopLinkDirectory.appending(path: "peers.json")
    }

    private static func ensureDesktopLinkDirectory() {
        var dir = desktopLinkDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
    }

    #if os(macOS)
    var pairingCode: String? {
        hostingEnabled ? manualPairingCode : nil
    }

    var qrPayload: String {
        guard let qr = DesktopPeerLink.PairingQR(
            hostPublicKey: DesktopDeviceIdentity.shared.publicKeyData,
            bootstrapSecret: bootstrapSecret,
            tailscaleAddress: detectedTailscaleAddress
        ) else {
            return ""
        }
        return qr.payload
    }

    var manualPairingCode: String {
        guard let qr = DesktopPeerLink.PairingQR(
            hostPublicKey: DesktopDeviceIdentity.shared.publicKeyData,
            bootstrapSecret: bootstrapSecret,
            tailscaleAddress: nil
        ) else {
            return ""
        }
        return qr.manualCode
    }

    var connectedDevices: [LinkedDevice] {
        linkedDevices.filter { !$0.isDisconnected }
    }

    var disconnectedDevices: [LinkedDevice] {
        linkedDevices.filter(\.isDisconnected)
    }

    func setHostingEnabled(_ enabled: Bool) {
        hostingEnabled = enabled
        UserDefaults.standard.set(!enabled, forKey: Self.hostingDisabledKey)
        isPaired = enabled
        if enabled {
            startHosting()
        } else {
            stopHosting()
            cloudHost?.cancel()
            cloudHost = nil
            cloudConnected = false
            updateHostActivity()
        }
        publishOwnPeerRecordIfNeeded()
        postDidChange()
    }

    func disconnectDevice(id: String) {
        macState.revokedDeviceIDs.insert(id)
        if var device = macState.linkedDevices[id] {
            macState.revokedPublicKeys.insert(device.publicKey)
            device.isDisconnected = true
            macState.linkedDevices[id] = device
        } else if let synced = syncedRecords[DesktopPeerSyncAdapter.recordID(for: id)] {
            macState.revokedPublicKeys.insert(synced.publicKey)
            macState.linkedDevices[id] = LinkedDevice(
                id: synced.deviceId,
                name: synced.name,
                platform: synced.platform,
                publicKey: synced.publicKey,
                source: .account,
                lastRoute: nil,
                lastSeenAt: nil,
                isDisconnected: true
            )
        }
        if let connectionIDs = activeConnectionsByDevice.removeValue(forKey: id) {
            for connectionID in connectionIDs {
                connections.removeValue(forKey: connectionID)?.cancel()
            }
        }
        activeCloudJobsByDevice.removeValue(forKey: id)
        updateActiveDeviceIDs()
        savePersistedState()
        rebuildLinkedDevicesList()
        publishOwnPeerRecordIfNeeded()
        postDidChange()
    }

    func reconnectDevice(id: String) {
        macState.revokedDeviceIDs.remove(id)
        if var device = macState.linkedDevices[id] {
            macState.revokedPublicKeys.remove(device.publicKey)
            device.isDisconnected = false
            macState.linkedDevices[id] = device
        } else if let synced = syncedRecords[DesktopPeerSyncAdapter.recordID(for: id)] {
            macState.revokedPublicKeys.remove(synced.publicKey)
        }
        savePersistedState()
        rebuildLinkedDevicesList()
        publishOwnPeerRecordIfNeeded()
        postDidChange()
    }

    func removeDisconnectedDevice(id: String) {
        guard let existing = macState.linkedDevices[id], existing.isDisconnected, existing.source == .qr else { return }
        macState.linkedDevices.removeValue(forKey: id)
        savePersistedState()
        rebuildLinkedDevicesList()
        postDidChange()
    }

    func enableHosting() throws {
        setHostingEnabled(true)
    }

    func startHosting() {
        guard hostingEnabled else { return }
        isPaired = true
        let identity = DesktopDeviceIdentity.shared
        _ = bootstrapSecret
        startCloudHost(identity: identity)
        updateHostActivity()
        guard listener == nil else { return }
        do {
            let next = try NWListener(using: DesktopPeerLink.tcpParameters(), on: DesktopPeerLink.port)
            next.service = .init(name: identity.serviceName, type: DesktopPeerLink.serviceType)
            next.stateUpdateHandler = { [weak self, weak next] state in
                MainActor.assumeIsolated {
                    guard let self, let next, self.listener === next else { return }
                    switch state {
                    case .ready:
                        self.hostRetry.started()
                        self.hosting = true
                        self.status = "Ready to connect"
                        self.updateHostActivity()
                    case .failed(let error), .waiting(let error):
                        self.stopHosting()
                        self.status = "Couldn’t start the link. Check Local Network access and try again."
                        self.retryHosting(after: error.localizedDescription)
                    default: break
                    }
                }
            }
            next.newConnectionHandler = { [weak self, weak next] connection in
                MainActor.assumeIsolated {
                    guard let self, let next, self.listener === next else { connection.cancel(); return }
                    self.accept(connection)
                }
            }
            listener = next
            status = "Starting desktop link…"
            next.start(queue: .main)
            LocalModel.shared.refreshStatus()
        } catch {
            status = "Couldn’t start the desktop link."
            retryHosting(after: error.localizedDescription)
        }
    }

    private func retryHosting(after reason: String) {
        let delay = hostRetry.failed()
        PlaybackDiagnostics.shared.log("🖥 link", "host could not listen: \(reason); next try in \(Int(delay))s")
        hostRetryTask?.cancel()
        hostRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.hostingEnabled, self.listener == nil else { return }
            self.startHosting()
        }
    }

    func setCloudRelayEnabled(_ enabled: Bool) {
        guard cloudEnabled != enabled else { return }
        cloudEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.cloudEnabledKey)
        if enabled && hostingEnabled {
            startCloudHost(identity: DesktopDeviceIdentity.shared)
        } else {
            cloudHost?.cancel()
            cloudHost = nil
            cloudConnected = false
        }
        updateHostActivity()
        postDidChange()
    }

    private func updateHostActivity() {
        let shouldHold = hosting || (hostingEnabled && cloudEnabled)
        if shouldHold && hostActivity == nil {
            hostActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .suddenTerminationDisabled],
                reason: "Hosting Banana Desktop Link"
            )
        } else if !shouldHold, let activity = hostActivity {
            ProcessInfo.processInfo.endActivity(activity)
            hostActivity = nil
        }
    }

    private func startCloudHost(identity: DesktopDeviceIdentity) {
        guard hostingEnabled, cloudEnabled, cloudHost == nil else { return }
        cloudHost = Task { [weak self] in
            var delay = 1
            while let self, !Task.isCancelled {
                let challenge = DesktopCloudRelay.nonce()
                if let request = BananaAccount.shared.desktopRelaySocket(link: identity.serviceName, hostChallenge: challenge) {
                    do { try await self.serveCloud(request, identity: identity, challenge: challenge) }
                    catch is CancellationError { return }
                    catch {}
                }
                guard !Task.isCancelled else { return }
                self.cloudConnected = false
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                delay = min(delay * 2, 30)
            }
        }
    }

    private func serveCloud(_ request: URLRequest, identity: DesktopDeviceIdentity, challenge: String) async throws {
        let socket = DesktopCloudRelay.Socket(request)
        let lease = Task {
            try await Task.sleep(for: .seconds(900))
            socket.close()
        }
        var seen: Set<String> = []
        var jobs: [String: Task<Void, Never>] = [:]
        defer {
            lease.cancel()
            socket.close()
            for job in jobs.values { job.cancel() }
        }
        try await withTaskCancellationHandler {
            guard case .string("ready") = try await socket.task.receive() else { throw DesktopPeerLink.Failure.unavailable }
            cloudConnected = true
            while !Task.isCancelled {
                switch try await socket.task.receive() {
                case .string(let control):
                    let id = String(control.dropFirst(7))
                    if control.hasPrefix("cancel:"), DesktopCloudRelay.valid(id) {
                        jobs[id]?.cancel()
                    }
                case .data(let frame):
                    guard let id = try? DesktopCloudRelay.identifier(of: frame),
                          let opened = try? DesktopCloudRelay.openRequestV2(
                              frame: frame,
                              id: id,
                              challenge: challenge,
                              hostPrivateKey: identity.privateKey,
                              authorize: { self.authorizeClient(publicKey: $0) }
                          ),
                          seen.insert(id).inserted else { continue }
                    guard seen.count < 1_024 else { return }
                    guard jobs.count < 8 else { continue }
                    jobs[id] = Task {
                        defer { jobs[id] = nil }
                        var chunkSequence: UInt32 = 0
                        let peer = self.peerForAuthorizedRequest(opened.clientPublicKey)
                        if let peer, opened.authorization == .allowed {
                            self.registerActiveCloudJob(id, deviceID: peer.id)
                            self.noteDeviceActivity(id: peer.id, route: .cloud)
                        }
                        defer {
                            if let peer {
                                self.unregisterActiveCloudJob(id, deviceID: peer.id)
                            }
                        }
                        do {
                            let response = await self.processOpenedRequest(
                                opened,
                                direct: false
                            ) { chunk in
                                let chunkFrame = try DesktopCloudRelay.sealChunkV2(
                                    chunk,
                                    id: id,
                                    sequence: chunkSequence,
                                    session: opened.session
                                )
                                chunkSequence &+= 1
                                try await socket.task.send(.data(chunkFrame))
                            }
                            try Task.checkCancellation()
                            let reply = try DesktopCloudRelay.sealResponseV2(response, id: id, session: opened.session)
                            try await socket.task.send(.data(reply))
                        } catch {}
                    }
                @unknown default: throw DesktopPeerLink.Failure.invalidMessage
                }
            }
        } onCancel: { socket.close() }
    }

    private func stopHosting() {
        hostRetryTask?.cancel()
        hostRetryTask = nil
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        activeConnectionsByDevice.removeAll()
        updateActiveDeviceIDs()
        hosting = false
        status = hostingEnabled ? "Ready to connect" : "Off"
        updateHostActivity()
    }

    private func accept(_ connection: NWConnection) {
        guard listener != nil, connections.count < 16 else { connection.cancel(); return }
        let id = UUID()
        connections[id] = connection
        connection.start(queue: .main)
        Task {
            var activePeerID: String?
            defer {
                connection.cancel()
                connections.removeValue(forKey: id)
                if let activePeerID {
                    unregisterActiveConnection(id, deviceID: activePeerID)
                }
            }
            do {
                let challenge = DesktopCloudRelay.nonce()
                try await DesktopPeerLink.within(.seconds(8), connection: connection) {
                    try await DesktopPeerLink.sendData(Data(challenge.utf8), to: connection)
                }
                let frame = try await DesktopPeerLink.within(.seconds(8), connection: connection) {
                    try await DesktopPeerLink.readData(from: connection)
                }
                guard connections[id] != nil else { return }
                let requestID = try DesktopCloudRelay.identifier(of: frame)
                let opened = try DesktopPeerCrypto.openRequest(
                    DesktopPeerLink.Request.self,
                    payload: Data(frame.dropFirst(32)),
                    requestID: requestID,
                    challenge: challenge,
                    hostPrivateKey: DesktopDeviceIdentity.shared.privateKey,
                    authorize: { self.authorizeClient(publicKey: $0) }
                )
                if opened.authorization == .allowed,
                   let peer = peerForAuthorizedRequest(opened.clientPublicKey) {
                    activePeerID = peer.id
                    registerActiveConnection(id, deviceID: peer.id)
                    let route = DesktopPeerLink.routeForRemoteEndpoint(connection.currentPath?.remoteEndpoint ?? connection.endpoint)
                    noteDeviceActivity(id: peer.id, route: route)
                }
                var chunkSequence: UInt32 = 0
                let task = Task {
                    await processOpenedRequest(opened, direct: true) { chunk in
                        let payload = try DesktopPeerCrypto.sealChunk(chunk, sequence: chunkSequence, session: opened.session)
                        chunkSequence &+= 1
                        var chunkFrame = Data([DesktopPeerCrypto.chunkPrefixByte])
                        chunkFrame.append(payload)
                        try await DesktopPeerLink.within(.seconds(8), connection: connection) {
                            try await DesktopPeerLink.sendData(chunkFrame, to: connection)
                        }
                    }
                }
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in task.cancel() }
                let response = await task.value
                try Task.checkCancellation()
                let sealedResponse = try DesktopPeerCrypto.sealResponse(response, session: opened.session)
                try await DesktopPeerLink.within(.seconds(8), connection: connection) {
                    try await DesktopPeerLink.sendData(sealedResponse, to: connection)
                }
            } catch {}
        }
    }

    var mcpPeers: [MCPPeer] {
        guard hostingEnabled, hosting else { return [] }
        var keys = Set<String>()
        return linkedDevices.compactMap { device in
            guard !device.isDisconnected, !macState.revokedDeviceIDs.contains(device.id),
                  let key = Data(base64Encoded: device.publicKey), key.count == 32,
                  key.base64EncodedString() == device.publicKey,
                  authorizeClient(publicKey: key) == .allowed, keys.insert(device.publicKey).inserted else { return nil }
            return MCPPeer(id: device.publicKey, name: device.name, symbol: device.platform == "ipad" ? "ipad" : "iphone")
        }
    }

    private func processOpenedRequest(
        _ opened: DesktopPeerCrypto.OpenedRequest<DesktopPeerLink.Request>,
        direct: Bool,
        emitChunk: @escaping @MainActor @Sendable (DesktopPeerLink.Response) async throws -> Void
    ) async -> DesktopPeerLink.Response {
        do {
            switch opened.authorization {
            case .revoked:
                if opened.value.operation == Self.enroll,
                   let reply = try tryReenrollWithQR(opened.value.payload, clientPublicKey: opened.clientPublicKey) {
                    return DesktopPeerLink.Response(payload: reply, error: nil)
                }
                return DesktopPeerLink.Response(payload: nil, error: DesktopPeerLink.disconnectedByHostError)
            case .unknown:
                guard opened.value.operation == Self.enroll else {
                    return DesktopPeerLink.Response(payload: nil, error: DesktopPeerLink.unauthorizedError)
                }
                let payload = try handleEnrollment(opened.value.payload, clientPublicKey: opened.clientPublicKey)
                return DesktopPeerLink.Response(payload: payload, error: nil)
            case .allowed:
                if opened.value.operation == Self.enroll {
                    let payload = try handleEnrollment(opened.value.payload, clientPublicKey: opened.clientPublicKey)
                    return DesktopPeerLink.Response(payload: payload, error: nil)
                }
                if opened.value.operation == Self.mcp {
                    guard opened.value.version == 1 else { throw DesktopPeerLink.Failure.incompatible }
                    guard let payload = opened.value.payload else { throw DesktopPeerLink.Failure.invalidMessage }
                    let peer = opened.clientPublicKey.base64EncodedString()
                    guard direct, !Task.isCancelled, mcpPeers.contains(where: { $0.id == peer }) else {
                        throw DesktopPeerLink.Failure.unavailable
                    }
                    AssistantStore.shared.prepareConnections()
                    let reply = await MCPConnections.shared.receive(payload: payload, peer: peer)
                    guard !Task.isCancelled, mcpPeers.contains(where: { $0.id == peer }) else {
                        throw DesktopPeerLink.Failure.unavailable
                    }
                    return DesktopPeerLink.Response(payload: reply, error: nil)
                }
                let payload = try await answer(opened.value, direct: direct, emitChunk: emitChunk)
                return DesktopPeerLink.Response(
                    payload: payload,
                    error: nil,
                    kind: opened.value.operation == Self.inferStream ? "final" : nil
                )
            }
        } catch is CancellationError {
            return DesktopPeerLink.Response(payload: nil, error: DesktopPeerLink.Failure.unavailable.localizedDescription)
        } catch let error as DesktopPeerLink.Failure {
            return DesktopPeerLink.Response(payload: nil, error: error.localizedDescription)
        } catch {
            return DesktopPeerLink.Response(payload: nil, error: error.localizedDescription)
        }
    }

    private func authorizeClient(publicKey: Data) -> DesktopPeerCrypto.PeerAuthorization {
        let base64 = publicKey.base64EncodedString()
        if macState.revokedPublicKeys.contains(base64) {
            return .revoked
        }
        if let local = macState.linkedDevices.values.first(where: { $0.publicKey == base64 }) {
            if local.isDisconnected || macState.revokedDeviceIDs.contains(local.id) {
                return .revoked
            }
            return .allowed
        }
        if let synced = syncedRecords.values.first(where: { $0.role == .client && $0.publicKey == base64 }) {
            if macState.revokedDeviceIDs.contains(synced.deviceId) {
                return .revoked
            }
            return .allowed
        }
        return .unknown
    }

    private func peerForAuthorizedRequest(_ publicKey: Data) -> LinkedDevice? {
        let base64 = publicKey.base64EncodedString()
        if let existing = macState.linkedDevices.values.first(where: { $0.publicKey == base64 }) {
            return existing
        }
        if let synced = syncedRecords.values.first(where: { $0.role == .client && $0.publicKey == base64 }) {
            return LinkedDevice(
                id: synced.deviceId,
                name: synced.name,
                platform: synced.platform,
                publicKey: synced.publicKey,
                source: .account,
                lastRoute: nil,
                lastSeenAt: nil,
                isDisconnected: false
            )
        }
        return nil
    }

    private func tryReenrollWithQR(_ rawPayload: String?, clientPublicKey: Data) throws -> String? {
        guard let rawPayload,
              let request = try? JSONDecoder().decode(EnrollmentPayload.self, from: Data(rawPayload.utf8)),
              let token = request.token,
              !token.isEmpty else {
            return nil
        }
        return try completeQREnrollment(request: request, token: token, clientPublicKey: clientPublicKey)
    }

    private func handleEnrollment(_ rawPayload: String?, clientPublicKey: Data) throws -> String {
        guard let rawPayload,
              let request = try? JSONDecoder().decode(EnrollmentPayload.self, from: Data(rawPayload.utf8)) else {
            throw DesktopPeerLink.Failure.invalidMessage
        }
        let pubBase64 = clientPublicKey.base64EncodedString()
        if let token = request.token, !token.isEmpty {
            return try completeQREnrollment(request: request, token: token, clientPublicKey: clientPublicKey)
        }
        if let envelope = request.accountEnvelope {
            if macState.revokedDeviceIDs.contains(request.deviceId) || macState.revokedPublicKeys.contains(pubBase64) {
                throw DesktopPeerLink.Failure.rejected(DesktopPeerLink.disconnectedByHostError)
            }
            let recordID = DesktopPeerSyncAdapter.recordID(for: request.deviceId)
            guard case .ok(let record) = DesktopPeerSyncCrypto.shared.open(envelope, recordID: recordID),
                  record.role == .client,
                  record.deviceId == request.deviceId,
                  record.publicKey == pubBase64 else {
                throw DesktopPeerLink.Failure.rejected(DesktopPeerLink.unauthorizedError)
            }
            syncedRecords[recordID] = record
            let existing = macState.linkedDevices[record.deviceId]
            macState.linkedDevices[record.deviceId] = LinkedDevice(
                id: record.deviceId,
                name: record.name,
                platform: record.platform,
                publicKey: record.publicKey,
                source: .account,
                lastRoute: existing?.lastRoute,
                lastSeenAt: existing?.lastSeenAt,
                isDisconnected: false
            )
            savePersistedState()
            rebuildLinkedDevicesList()
            return enrollmentResponseJSON()
        }
        throw DesktopPeerLink.Failure.rejected(DesktopPeerLink.unauthorizedError)
    }

    private func completeQREnrollment(request: EnrollmentPayload, token: String, clientPublicKey: Data) throws -> String {
        guard DesktopPeerCrypto.verifyEnrollmentToken(
            token,
            bootstrapSecret: bootstrapSecret,
            clientPublicKey: clientPublicKey,
            deviceId: request.deviceId
        ) else {
            throw DesktopPeerLink.Failure.rejected(DesktopPeerLink.unauthorizedError)
        }
        let pubBase64 = clientPublicKey.base64EncodedString()
        let wasRevoked = macState.revokedDeviceIDs.remove(request.deviceId) != nil
        let keyWasRevoked = macState.revokedPublicKeys.remove(pubBase64) != nil
        let existing = macState.linkedDevices[request.deviceId]
        macState.linkedDevices[request.deviceId] = LinkedDevice(
            id: request.deviceId,
            name: request.name.isEmpty ? "Device" : request.name,
            platform: request.platform.isEmpty ? "iphone" : request.platform,
            publicKey: pubBase64,
            source: existing?.source ?? .qr,
            lastRoute: existing?.lastRoute,
            lastSeenAt: existing?.lastSeenAt ?? Date(),
            isDisconnected: false
        )
        savePersistedState()
        rebuildLinkedDevicesList()
        if wasRevoked || keyWasRevoked {
            publishOwnPeerRecordIfNeeded()
        }
        postDidChange()
        return enrollmentResponseJSON()
    }

    private func enrollmentResponseJSON() -> String {
        let response = DesktopPeerLink.EnrollmentResponse(
            hostDeviceId: DesktopDeviceIdentity.shared.deviceId,
            hostName: Self.localDeviceName,
            tailscaleAddress: detectedTailscaleAddress
        )
        return String(decoding: (try? JSONEncoder().encode(response)) ?? Data("{}".utf8), as: UTF8.self)
    }

    private func noteDeviceActivity(id: String, route: DesktopPeerLink.Route) {
        var entry = macState.linkedDevices[id] ?? peerFromSynced(id: id)
        if entry == nil { return }
        entry?.lastRoute = route.rawValue
        entry?.lastSeenAt = Date()
        if let entry {
            macState.linkedDevices[id] = entry
        }
        savePersistedState()
        rebuildLinkedDevicesList()
    }

    private func peerFromSynced(id: String) -> LinkedDevice? {
        guard let synced = syncedRecords[DesktopPeerSyncAdapter.recordID(for: id)], synced.role == .client else { return nil }
        return LinkedDevice(
            id: synced.deviceId,
            name: synced.name,
            platform: synced.platform,
            publicKey: synced.publicKey,
            source: .account,
            lastRoute: nil,
            lastSeenAt: nil,
            isDisconnected: macState.revokedDeviceIDs.contains(synced.deviceId) || macState.revokedPublicKeys.contains(synced.publicKey)
        )
    }

    private func reconcileSyncedClients() {
        var changed = false
        for synced in syncedRecords.values where synced.role == .client {
            let revoked = macState.revokedDeviceIDs.contains(synced.deviceId) || macState.revokedPublicKeys.contains(synced.publicKey)
            let existing = macState.linkedDevices[synced.deviceId]
            let updated = LinkedDevice(
                id: synced.deviceId,
                name: synced.name,
                platform: synced.platform,
                publicKey: synced.publicKey,
                source: .account,
                lastRoute: existing?.lastRoute,
                lastSeenAt: existing?.lastSeenAt,
                isDisconnected: revoked
            )
            if macState.linkedDevices[synced.deviceId] != updated {
                macState.linkedDevices[synced.deviceId] = updated
                changed = true
            }
        }
        let syncedIDs = Set(syncedRecords.values.filter { $0.role == .client }.map(\.deviceId))
        for (id, device) in macState.linkedDevices where device.source == .account && !syncedIDs.contains(id) && !device.isDisconnected {
            macState.linkedDevices.removeValue(forKey: id)
            changed = true
        }
        if changed {
            savePersistedState()
        }
        rebuildLinkedDevicesList()
    }

    private func rebuildLinkedDevicesList() {
        let next = macState.linkedDevices.values.sorted { lhs, rhs in
            if lhs.isDisconnected != rhs.isDisconnected { return !lhs.isDisconnected }
            let lDate = lhs.lastSeenAt ?? .distantPast
            let rDate = rhs.lastSeenAt ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        if linkedDevices != next {
            let retained = Set(next.filter { !$0.isDisconnected }.map(\.publicKey))
            let removed = Set(linkedDevices.map(\.publicKey)).subtracting(retained)
            linkedDevices = next
            if !removed.isEmpty {
                AssistantStore.shared.prepareConnections()
                for key in removed { MCPConnections.shared.revoke(peer: key) }
            }
        }
    }

    private func registerActiveConnection(_ connectionID: UUID, deviceID: String) {
        activeConnectionsByDevice[deviceID, default: []].insert(connectionID)
        updateActiveDeviceIDs()
    }

    private func unregisterActiveConnection(_ connectionID: UUID, deviceID: String) {
        activeConnectionsByDevice[deviceID]?.remove(connectionID)
        if activeConnectionsByDevice[deviceID]?.isEmpty == true {
            activeConnectionsByDevice.removeValue(forKey: deviceID)
        }
        updateActiveDeviceIDs()
    }

    private func registerActiveCloudJob(_ jobID: String, deviceID: String) {
        activeCloudJobsByDevice[deviceID, default: []].insert(jobID)
        updateActiveDeviceIDs()
    }

    private func unregisterActiveCloudJob(_ jobID: String, deviceID: String) {
        activeCloudJobsByDevice[deviceID]?.remove(jobID)
        if activeCloudJobsByDevice[deviceID]?.isEmpty == true {
            activeCloudJobsByDevice.removeValue(forKey: deviceID)
        }
        updateActiveDeviceIDs()
    }

    private func updateActiveDeviceIDs() {
        let active = Set(activeConnectionsByDevice.keys).union(activeCloudJobsByDevice.keys)
        if activeDeviceIDs != active {
            activeDeviceIDs = active
        }
    }

    private var bootstrapSecret: Data {
        if let cachedBootstrapSecret { return cachedBootstrapSecret }
        if let loaded = Self.loadBootstrapSecret() {
            cachedBootstrapSecret = loaded
            return loaded
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let generated = Data(bytes)
        Self.storeBootstrapSecret(generated)
        cachedBootstrapSecret = Self.loadBootstrapSecret() ?? generated
        return cachedBootstrapSecret!
    }

    private static var bootstrapQueryBase: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Bundle.main.bundleIdentifier ?? "banana.beta",
            kSecAttrAccount as String: bootstrapSecretAccount,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    private static func loadBootstrapSecret() -> Data? {
        var query = bootstrapQueryBase
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, data.count == 32 else { return nil }
        return data
    }

    private static func storeBootstrapSecret(_ secret: Data) {
        let update = [kSecValueData as String: secret]
        let status = SecItemUpdate(bootstrapQueryBase as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            let insertion = bootstrapQueryBase.merging(update) { _, rhs in rhs }
                .merging([kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { _, rhs in rhs }
            _ = SecItemAdd(insertion as CFDictionary, nil)
        }
    }

    private func answer(
        _ request: DesktopPeerLink.Request, direct: Bool = false,
        emitChunk: (@MainActor @Sendable (DesktopPeerLink.Response) async throws -> Void)? = nil
    ) async throws -> String {
        guard request.version == 1 else { throw DesktopPeerLink.Failure.incompatible }
        if request.operation == Self.hello { return "ready" }
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if direct, request.operation == "whatsapp.identity.v1" || request.operation == "whatsapp.history.v1" {
            guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
            guard let account = MacWhatsAppAccount.shared.accountID else { throw DesktopPeerLink.Failure.unavailable }
            let archive = WhatsAppPeerArchive(directory: URL.applicationSupportDirectory.appending(path: "WhatsApp").appending(path: account))
            return try await Task.detached(priority: .utility) {
                let identity = try archive.identity()
                if request.operation == "whatsapp.identity.v1" {
                    guard request.payload == identity.owner else { throw WhatsAppPeerArchive.Failure.wrongAccount }
                    return String(decoding: try JSONEncoder().encode(identity), as: UTF8.self)
                }
                let packet = try JSONDecoder().decode(WhatsAppPeerArchive.Exchange.self, from: Data((request.payload ?? "").utf8))
                guard packet.receiver == identity, packet.upload.source.owner == identity.owner else { throw WhatsAppPeerArchive.Failure.wrongAccount }
                try archive.merge(packet.upload, into: identity)
                let reply = try archive.page(after: packet.after, expected: identity)
                return String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)
            }.value
        }
        switch request.operation {
        case WhatsAppPeerArchive.Request.operation:
            guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
            guard let account = MacWhatsAppAccount.shared.accountID else { throw DesktopPeerLink.Failure.unavailable }
            let archive = WhatsAppPeerArchive(directory: URL.applicationSupportDirectory.appending(path: "WhatsApp").appending(path: account))
            return try await Task.detached(priority: .utility) {
                let wanted = try JSONDecoder().decode(WhatsAppPeerArchive.Request.self, from: Data((request.payload ?? "").utf8))
                let slice = try archive.slice(wanted, source: archive.identity())
                return String(decoding: try JSONEncoder().encode(slice), as: UTF8.self)
            }.value
        case WhatsAppPeerArchive.RecentRequest.operation:
            guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
            guard let account = MacWhatsAppAccount.shared.accountID else { throw DesktopPeerLink.Failure.unavailable }
            let archive = WhatsAppPeerArchive(directory: URL.applicationSupportDirectory.appending(path: "WhatsApp").appending(path: account))
            return try await Task.detached(priority: .userInitiated) {
                let wanted = try JSONDecoder().decode(WhatsAppPeerArchive.RecentRequest.self, from: Data((request.payload ?? "").utf8))
                let slice = try archive.recent(wanted, source: archive.identity())
                return String(decoding: try JSONEncoder().encode(slice), as: UTF8.self)
            }.value
        case "whatsapp.hub.key.v1":
            guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
            return try MacWhatsAppRelayHost.shared.exportSyncKeyBase64()
        case "whatsapp.hub.state.v1":
            guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
            let state = await MacWhatsAppRelayHost.shared.liveState()
            guard let state else { throw DesktopPeerLink.Failure.unavailable }
            return String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        case "whatsapp.hub.history.v1":
            guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
            guard let payload = request.payload,
                  let query = try? JSONDecoder().decode(MessagingRelayHistoryRequest.self, from: Data(payload.utf8)) else {
                throw DesktopPeerLink.Failure.invalidMessage
            }
            let thread = try await MacWhatsAppRelayHost.shared.liveHistory(query)
            return String(decoding: try JSONEncoder().encode(thread), as: UTF8.self)
        case "whatsapp.hub.search.v1":
            guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
            guard let payload = request.payload,
                  let query = try? JSONDecoder().decode(MessagingRelaySearchRequest.self, from: Data(payload.utf8)) else {
                throw DesktopPeerLink.Failure.invalidMessage
            }
            let response = try await MacWhatsAppRelayHost.shared.liveSearch(query)
            return String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
        case "whatsapp.hub.media.v1":
            guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
            guard let payload = request.payload,
                  let query = try? JSONDecoder().decode(MessagingRelayMediaRequest.self, from: Data(payload.utf8)) else {
                throw DesktopPeerLink.Failure.invalidMessage
            }
            let media = try await MacWhatsAppRelayHost.shared.liveMedia(query)
            return String(decoding: try JSONEncoder().encode(media), as: UTF8.self)
        case WhatsAppPortrait.operation:
            guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
            guard let payload = request.payload,
                  let query = try? JSONDecoder().decode(WhatsAppPortrait.Request.self, from: Data(payload.utf8)) else {
                throw DesktopPeerLink.Failure.invalidMessage
            }
            let portrait = try await MacWhatsAppRelayHost.shared.livePortrait(query)
            return String(decoding: try JSONEncoder().encode(portrait), as: UTF8.self)
        case WhatsAppPortraitBatch.operation:
            guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
            guard let payload = request.payload,
                  let query = try? JSONDecoder().decode(WhatsAppPortraitBatch.Request.self, from: Data(payload.utf8)) else {
                throw DesktopPeerLink.Failure.invalidMessage
            }
            let portraits = try await MacWhatsAppRelayHost.shared.livePortraits(query)
            return try await Task.detached(priority: .utility) {
                String(decoding: try JSONEncoder().encode(portraits), as: UTF8.self)
            }.value
        case "whatsapp.hub.action.v1":
            guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
            guard let payload = request.payload,
                  let action = try? JSONDecoder().decode(MessagingRelayAction.self, from: Data(payload.utf8)) else {
                throw DesktopPeerLink.Failure.invalidMessage
            }
            let receipt = try await MacWhatsAppRelayHost.shared.executeLiveAction(action)
            return String(decoding: try JSONEncoder().encode(receipt), as: UTF8.self)
        default:
            break
        }
        #endif
        if request.operation == Self.sync {
            return try await AssistantStore.shared.exchangePeerSync(request.payload ?? "{}")
        }
        guard request.operation == Self.describe || request.operation == Self.infer || request.operation == Self.inferStream else {
            throw DesktopPeerLink.Failure.incompatible
        }
        guard let config = MacLocalInference.shared.resolvedConfiguration() else {
            throw DesktopPeerLink.Failure.rejected("The model on your Mac is still getting ready.")
        }
        if let message = MacLocalInference.shared.memoryUnavailableMessage(config, remote: true) {
            throw DesktopPeerLink.Failure.rejected(message)
        }
        if request.operation == Self.describe {
            MacLocalInference.shared.warmInBackground()
            let model = Model(
                modelId: config.modelId, name: config.name, contextWindow: config.contextWindow,
                maxTokens: config.maxTokens, thinkingLevel: config.thinkingLevel, directToolUse: config.directToolUse,
                loaded: MacLocalInference.shared.isProcessReady
            )
            return String(decoding: try JSONEncoder().encode(model), as: UTF8.self)
        }
        guard let raw = request.payload,
              let input = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              input["backend"] as? String == "mac-local", input["modelId"] as? String == config.modelId else {
            throw DesktopPeerLink.Failure.invalidMessage
        }
        try Task.checkCancellation()
        activePeerRequests += 1
        defer { activePeerRequests -= 1 }

        guard request.operation == Self.inferStream, let emitChunk else {
            return try await MacLocalInference.shared.generate(raw)
        }

        let (stream, continuation) = AsyncStream<DesktopPeerLink.Response>.makeStream()
        let senderTask = Task {
            for await chunk in stream {
                try Task.checkCancellation()
                try await emitChunk(chunk)
            }
        }
        var lastDeltaSent = ContinuousClock.now - .seconds(1)
        var lastSentText = ""
        let emitDelta: @MainActor (String) -> Void = { text in
            guard text != lastSentText else { return }
            let now = ContinuousClock.now
            if !text.isEmpty && lastDeltaSent.duration(to: now) < .milliseconds(80) { return }
            lastDeltaSent = now
            lastSentText = text
            continuation.yield(.init(payload: text, error: nil, kind: "delta"))
        }
        let emitStatus: @MainActor (String) -> Void = { status in
            continuation.yield(.init(payload: status, error: nil, kind: "status"))
        }
        do {
            let result = try await MacLocalInference.shared.generate(raw, onTextDelta: emitDelta, onStatus: emitStatus)
            continuation.finish()
            _ = try? await senderTask.value
            return result
        } catch {
            continuation.finish()
            senderTask.cancel()
            throw error
        }
    }
    #else
    struct ConnectionCheckResult: Equatable, Sendable {
        let route: DesktopPeerLink.Route
        let model: Model?
        let modelIssue: String?
    }

    private var tailscalePreference: Bool? {
        UserDefaults.standard.object(forKey: Self.tailscalePreferenceKey) as? Bool
    }

    private func restoreTailscaleSettings() {
        let address = UserDefaults.standard.string(forKey: Self.addressKey) ?? ""
        tailscaleAddress = DesktopPeerLink.tailscaleFallback(address: address, preference: nil) ?? ""
        allowTailscale = DesktopPeerLink.tailscaleFallback(address: tailscaleAddress, preference: tailscalePreference) != nil
    }

    private func restorePeerMailSettings() {
        if let stored = UserDefaults.standard.object(forKey: Self.peerMailKey) as? Bool {
            allowPeerMail = stored
        } else {
            allowPeerMail = true
        }
    }

    private var awayAddress: String? { targetHost.flatMap(awayAddress(for:)) }

    func setTailscaleAllowed(_ enabled: Bool) {
        guard !tailscaleAddress.isEmpty else { return }
        UserDefaults.standard.set(enabled, forKey: Self.tailscalePreferenceKey)
        restoreTailscaleSettings()
        postDidChange()
    }

    func setPeerMailAllowed(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.peerMailKey)
        restorePeerMailSettings()
        postDidChange()
    }

    private func validatedAddress(_ value: String) throws -> String {
        let address = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.isEmpty || DesktopPeerLink.tailnetEndpoint(address) != nil else {
            throw DesktopPeerLink.Failure.rejected("Enter the Mac’s Tailscale IPv4 address.")
        }
        return address
    }

    func setTailscaleAddress(_ value: String) throws {
        let address = try validatedAddress(value)
        clientState.autoTailscaleAddress = nil
        UserDefaults.standard.set(address, forKey: Self.addressKey)
        restoreTailscaleSettings()
        savePersistedState()
        postDidChange()
    }

    func connectToHost(id: String) {
        clientState.locallyDisconnectedHostIDs.remove(id)
        clientState.answeringHostIDs = nil
        clientState.selectedHostID = id
        savePersistedState()
        reconcileHosts()
        postDidChange()
    }

    func disconnectFromMac() {
        if let current = targetHost {
            clientState.locallyDisconnectedHostIDs.insert(current.id)
            clientState.enrolledHosts.removeValue(forKey: current.id)
            if clientState.selectedHostID == current.id {
                clientState.selectedHostID = nil
            }
        }
        lastModelError = nil
        lastConnectedRoute = nil
        lastConnectedModel = nil
        isProbingAvailability = false
        hasProbedAvailability = false
        lastProbeCompletedAt = nil
        probeGeneration &+= 1
        activeModelProbe?.cancel()
        activeModelProbe = nil
        savePersistedState()
        reconcileHosts()
        postDidChange()
    }

    func pair(with code: String, tailscaleAddress: String) async throws -> DesktopPeerLink.Route {
        guard let qr = DesktopPeerLink.PairingQR(manualCode: code) else {
            throw DesktopPeerLink.Failure.rejected("Enter the pairing code shown on your Mac.")
        }
        let validated = try validatedAddress(tailscaleAddress)
        let explicit = validated.isEmpty ? nil : validated
        let fallback = explicit.flatMap { DesktopPeerLink.tailscaleFallback(address: $0, preference: tailscalePreference) }
        return try await enroll(qr: qr, tailscaleOverride: fallback, allowCloud: true)
    }

    func pair(_ qr: DesktopPeerLink.PairingQR) async throws -> DesktopPeerLink.Route {
        try await enroll(qr: qr, tailscaleOverride: qr.tailscaleAddress, allowCloud: false)
    }

    private func enroll(
        qr: DesktopPeerLink.PairingQR,
        tailscaleOverride: String?,
        allowCloud: Bool
    ) async throws -> DesktopPeerLink.Route {
        let fingerprint = DesktopDeviceIdentity.keyFingerprint(qr.hostPublicKey)
        let tempTarget = DesktopPeerLink.HostTarget(
            hostDeviceId: "qr-" + fingerprint,
            hostName: "Mac",
            hostPublicKey: qr.hostPublicKey
        )
        let identity = DesktopDeviceIdentity.shared
        let token = DesktopPeerCrypto.enrollmentToken(
            bootstrapSecret: qr.bootstrapSecret,
            clientPublicKey: identity.publicKeyData,
            deviceId: identity.deviceId
        )
        let body = EnrollmentPayload(
            deviceId: identity.deviceId,
            name: Self.localDeviceName,
            platform: Self.localPlatform,
            token: token,
            accountEnvelope: nil
        )
        let bodyData = try JSONEncoder().encode(body)
        let (replyPayload, route) = try await sendRequest(
            .init(Self.enroll, payload: String(decoding: bodyData, as: UTF8.self)),
            to: tempTarget,
            tailscaleAddress: tailscaleOverride,
            timeout: .seconds(10),
            allowCloud: allowCloud,
            allowAutoEnroll: false
        )
        let info = try JSONDecoder().decode(DesktopPeerLink.EnrollmentResponse.self, from: Data(replyPayload.utf8))
        let resolvedTailscale = tailscaleOverride ?? info.tailscaleAddress
        let host = DiscoveredHost(
            id: info.hostDeviceId,
            name: info.hostName,
            publicKey: qr.hostPublicKey.base64EncodedString(),
            tailscaleAddress: resolvedTailscale,
            hostingEnabled: true,
            source: .qr,
            updatedAtMS: Int64((Date().timeIntervalSince1970 * 1_000).rounded())
        )
        clientState.locallyDisconnectedHostIDs.remove(host.id)
        clientState.revokedByHostNames.removeValue(forKey: host.id)
        clientState.enrolledHosts[host.id] = host
        clientState.selectedHostID = host.id
        applyAutoTailscale(resolvedTailscale)
        savePersistedState()
        reconcileHosts()
        postDidChange()
        return route
    }

    func checkConnection() async throws -> ConnectionCheckResult {
        guard let target = targetHost?.target else {
            lastModelError = DesktopPeerLink.Failure.unavailable.localizedDescription
            lastConnectedRoute = nil
            lastConnectedModel = nil
            throw DesktopPeerLink.Failure.unavailable
        }
        let route = try await authenticate(target, tailscaleAddress: awayAddress)
        do {
            let (model, describeRoute) = try await describeModel(using: target, tailscaleAddress: awayAddress)
            lastConnectedRoute = describeRoute
            lastConnectedModel = model
            lastModelError = nil
            hasProbedAvailability = true
            lastProbeCompletedAt = Date()
            postDidChange()
            return ConnectionCheckResult(route: describeRoute, model: model, modelIssue: nil)
        } catch {
            lastConnectedRoute = route
            lastConnectedModel = nil
            lastModelError = error.localizedDescription
            hasProbedAvailability = true
            lastProbeCompletedAt = Date()
            postDidChange()
            return ConnectionCheckResult(route: route, model: nil, modelIssue: error.localizedDescription)
        }
    }

    private func authenticate(_ target: DesktopPeerLink.HostTarget, tailscaleAddress: String?,
                              allowCloud: Bool = true) async throws -> DesktopPeerLink.Route {
        let reply = try await call(.init(Self.hello), target: target, tailscaleAddress: tailscaleAddress,
                                   timeout: .seconds(8), allowCloud: allowCloud)
        guard reply.payload == "ready" else { throw DesktopPeerLink.Failure.invalidMessage }
        return reply.route
    }

    nonisolated static let probeFreshness: TimeInterval = 30

    func probeAvailabilityIfNeeded(maxAge: TimeInterval = DesktopAssistantLink.probeFreshness) async {
        guard isPaired, !storeCaptureInjected, targetHost?.target != nil else { return }
        if let activeModelProbe {
            _ = await activeModelProbe.value
            return
        }
        if hasProbedAvailability,
           let lastProbeCompletedAt,
           Date().timeIntervalSince(lastProbeCompletedAt) < maxAge {
            return
        }
        _ = await model()
    }

    func model() async -> Model? {
        guard targetHost?.target != nil else {
            lastModelError = nil
            lastConnectedRoute = nil
            lastConnectedModel = nil
            hasProbedAvailability = false
            lastProbeCompletedAt = nil
            return nil
        }
        if let activeModelProbe {
            return await activeModelProbe.value
        }
        let targetID = targetHost?.id
        probeGeneration &+= 1
        let generation = probeGeneration
        isProbingAvailability = true
        let task = Task<Model?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            defer {
                if self.probeGeneration == generation {
                    self.isProbingAvailability = false
                    self.activeModelProbe = nil
                }
            }
            do {
                let (value, route) = try await self.firstAnswer(for: .assistant) { host, target in
                    try await self.describeModel(using: target, tailscaleAddress: self.awayAddress(for: host))
                }
                guard self.probeGeneration == generation, self.targetHost?.id == targetID else { return nil }
                self.lastConnectedRoute = route
                self.lastConnectedModel = value
                self.lastModelError = nil
                self.hasProbedAvailability = true
                self.lastProbeCompletedAt = Date()
                return value
            } catch is CancellationError {
                return self.lastConnectedModel
            } catch {
                guard self.probeGeneration == generation, self.targetHost?.id == targetID else { return nil }
                self.lastConnectedModel = nil
                self.lastConnectedRoute = nil
                self.lastModelError = error.localizedDescription
                self.hasProbedAvailability = true
                self.lastProbeCompletedAt = Date()
                return nil
            }
        }
        activeModelProbe = task
        return await task.value
    }

    private func describeModel(using target: DesktopPeerLink.HostTarget,
                               tailscaleAddress: String?) async throws -> (Model, DesktopPeerLink.Route) {
        let reply = try await call(.init(Self.describe), target: target, tailscaleAddress: tailscaleAddress, timeout: .seconds(8))
        let value = try JSONDecoder().decode(Model.self, from: Data(reply.payload.utf8))
        guard !value.modelId.isEmpty, (4096...1_048_576).contains(value.contextWindow),
              (1..<value.contextWindow).contains(value.maxTokens),
              ["off", "low", "medium", "high", "xhigh"].contains(value.thinkingLevel) else {
            throw DesktopPeerLink.Failure.invalidMessage
        }
        return (value, reply.route)
    }

    func generate(_ raw: String,
                  onStatus: (@MainActor (String) -> Void)? = nil,
                  onTextDelta: (@MainActor (String) -> Void)? = nil) async throws -> String {
        guard let host = host(for: .assistant), let target = host.target else { throw DesktopPeerLink.Failure.unavailable }
        let awayAddress = self.awayAddress(for: host)
        let payload = try LocalInferenceTransport.pairedPayload(raw, recipient: target.serviceName)
        do {
            let result = try await callStream(
                .init(Self.inferStream, payload: payload),
                target: target,
                tailscaleAddress: awayAddress,
                timeout: .seconds(300)
            ) { chunk in
                if chunk.kind == "status" {
                    onStatus?(chunk.payload ?? "")
                } else if chunk.kind == "delta" {
                    onTextDelta?(chunk.payload ?? "")
                }
            }
            return result.payload
        } catch {
            if error.localizedDescription == DesktopPeerLink.Failure.incompatible.localizedDescription {
                return try await call(
                    .init(Self.infer, payload: payload),
                    target: target,
                    tailscaleAddress: awayAddress,
                    timeout: .seconds(300)
                ).payload
            }
            throw error
        }
    }

    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    func backfillWhatsApp() async throws -> Bool {
        guard FeatureAccessStore.shared.whatsAppAvailable else { return false }
        guard let target = targetHost?.target else { return false }
        let work = PowerTrace.begin("whatsappHistory")
        defer { PowerTrace.end(work) }
        let archive = WhatsAppPeerArchive(directory: URL.applicationSupportDirectory.appending(path: "WhatsApp"))
        let local = try await Task.detached(priority: .utility) { try archive.identity() }.value
        let peerReply = try await call(.init("whatsapp.identity.v1", payload: local.owner), target: target, tailscaleAddress: awayAddress, timeout: .seconds(15), allowCloud: false)
        let peer = try JSONDecoder().decode(WhatsAppPeerArchive.Identity.self, from: Data(peerReply.payload.utf8))
        guard peer.owner == local.owner, peer.store != local.store else { throw WhatsAppPeerArchive.Failure.wrongAccount }
        let key = "whatsappHistory:" + local.store + ":" + peer.store
        let offsets = UserDefaults.standard.dictionary(forKey: key) as? [String: Int64] ?? [:]
        var sent = offsets["sent"] ?? 0
        var received = offsets["received"] ?? 0
        for _ in 0..<20 {
            try Task.checkCancellation()
            guard targetHost?.target == target else { throw CancellationError() }
            let after = sent
            let upload = try await Task.detached(priority: .utility) { try archive.page(after: after, expected: local) }.value
            let packet = WhatsAppPeerArchive.Exchange(receiver: peer, after: received, upload: upload)
            let payload = String(decoding: try JSONEncoder().encode(packet), as: UTF8.self)
            let response = try await call(.init("whatsapp.history.v1", payload: payload), target: target, tailscaleAddress: awayAddress, timeout: .seconds(20), allowCloud: false)
            let page = try JSONDecoder().decode(WhatsAppPeerArchive.Page.self, from: Data(response.payload.utf8))
            guard page.source == peer, page.end >= received, targetHost?.target == target else { throw WhatsAppPeerArchive.Failure.wrongAccount }
            try await Task.detached(priority: .utility) { try archive.merge(page, into: local) }.value
            sent = upload.end
            received = page.end
            UserDefaults.standard.set(["sent":sent,"received":received], forKey: key)
            if !upload.more && !page.more { return false }
        }
        return true
    }

    func walkWhatsAppArchive(owner: String, directory: URL, recent plan: [String]? = nil,
                             proceed: @MainActor () -> Bool) async throws -> (pass: WhatsAppArchivePass, pace: WhatsAppArchivePace) {
        guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
        let work = PowerTrace.begin("whatsappArchive")
        defer { PowerTrace.end(work) }
        let archive = WhatsAppPeerArchive(directory: directory, receiver: owner)
        let file = WhatsAppArchiveProgress.file(in: directory)
        let begun = try await Task.detached(priority: .utility) { () -> (WhatsAppPeerArchive.Identity, WhatsAppArchivePass) in
            let local = try archive.identity()
            let saved = WhatsAppArchiveProgress.load(file)
            guard saved.map({ $0.owner == owner }) ?? true else { throw WhatsAppPeerArchive.Failure.wrongAccount }
            return (local, WhatsAppArchivePass(resuming: saved ?? WhatsAppArchiveProgress(owner: owner), recent: plan))
        }.value
        let local = begun.0
        var pass = begun.1
        var pace = WhatsAppArchivePace.gentle
        while true {
            try Task.checkCancellation()
            if let request = pass.recent {
                let payload = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
                let reply: (payload: String, route: DesktopPeerLink.Route)
                do {
                    reply = try await firstAnswer(for: .whatsApp) { host, target in
                        try await self.call(.init(WhatsAppPeerArchive.RecentRequest.operation, payload: payload), target: target,
                                            tailscaleAddress: self.awayAddress(for: host), timeout: .seconds(20))
                    }
                } catch {
                    guard WhatsAppPortrait.declined(error, incompatible: DesktopPeerLink.Failure.incompatible.localizedDescription) else { throw error }
                    pass.declineRecent()
                    continue
                }
                guard proceed() else { throw CancellationError() }
                pace = WhatsAppArchivePace(local: reply.route == .local)
                let before = pass
                let body = reply.payload
                pass = try await Task.detached(priority: .userInitiated) {
                    let slice = try JSONDecoder().decode(WhatsAppPeerArchive.RecentSlice.self, from: Data(body.utf8))
                    var advanced = before
                    let change = try advanced.adopt(slice, answering: request)
                    try archive.receive(change.records, removing: change.removed, from: slice.source, into: local,
                                        limit: WhatsAppArchiveRecent.recordsPerReply)
                    try advanced.progress.save(file)
                    return advanced
                }.value
                if pass.recentFinished { break }
                continue
            }
            pass.rows = pace.rows
            guard pass.requests < pace.requests, let request = pass.next else { break }
            let payload = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
            let reply = try await firstAnswer(for: .whatsApp) { host, target in
                try await self.call(.init(WhatsAppPeerArchive.Request.operation, payload: payload), target: target,
                                    tailscaleAddress: self.awayAddress(for: host), timeout: .seconds(20))
            }
            guard proceed() else { throw CancellationError() }
            pace = WhatsAppArchivePace(local: reply.route == .local)
            let before = pass
            let body = reply.payload
            pass = try await Task.detached(priority: .utility) {
                let slice = try JSONDecoder().decode(WhatsAppPeerArchive.Slice.self, from: Data(body.utf8))
                var advanced = before
                let change = try advanced.adopt(slice, answering: request)
                try archive.receive(change.records, removing: change.removed, from: slice.source, into: local,
                                    limit: WhatsAppPeerArchive.rows(request.rows))
                try advanced.progress.save(file)
                return advanced
            }.value
            if pass.recentFinished { break }
        }
        return (pass, pace)
    }

    func fetchWhatsAppSyncKey() async throws -> String {
        guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
        guard let host = host(for: .whatsApp), let target = host.target else {
            noteLinkCall("whatsapp.hub.key.v1", host: "no Mac", step: "choice", error: DesktopPeerLink.Failure.unavailable)
            throw DesktopPeerLink.Failure.unavailable
        }
        return try await call(.init("whatsapp.hub.key.v1"), target: target, tailscaleAddress: awayAddress(for: host), timeout: .seconds(10)).payload
    }

    func fetchWhatsAppState() async throws -> MessagingRelayState {
        guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
        return try await firstAnswer(for: .whatsApp) { host, target in
            let reply = try await self.call(.init("whatsapp.hub.state.v1"), target: target,
                                            tailscaleAddress: self.awayAddress(for: host), timeout: .seconds(12))
            return try JSONDecoder().decode(MessagingRelayState.self, from: Data(reply.payload.utf8))
        }
    }

    func fetchWhatsAppHistory(_ query: MessagingRelayHistoryRequest) async throws -> MessagingRelayThread {
        guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
        return try await callJSON("whatsapp.hub.history.v1", body: query, as: MessagingRelayThread.self, timeout: .seconds(15))
    }

    func searchWhatsApp(_ query: MessagingRelaySearchRequest) async throws -> MessagingRelaySearchResponse {
        guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
        return try await callJSON("whatsapp.hub.search.v1", body: query, as: MessagingRelaySearchResponse.self, timeout: .seconds(15))
    }

    func fetchWhatsAppMedia(_ query: MessagingRelayMediaRequest) async throws -> MessagingRelayMediaPayload {
        guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
        return try await callJSON("whatsapp.hub.media.v1", body: query, as: MessagingRelayMediaPayload.self, timeout: .seconds(25))
    }

    func fetchWhatsAppPortrait(_ query: WhatsAppPortrait.Request) async throws -> WhatsAppPortrait.Reply {
        guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
        do {
            return try await callJSON(WhatsAppPortrait.operation, body: query, as: WhatsAppPortrait.Reply.self, timeout: .seconds(20))
        } catch {
            if WhatsAppPortrait.declined(error, incompatible: DesktopPeerLink.Failure.incompatible.localizedDescription) {
                throw WhatsAppPortrait.Failure.declined
            }
            throw error
        }
    }

    func fetchWhatsAppPortraits(_ query: WhatsAppPortraitBatch.Request) async throws -> WhatsAppPortraitBatch.Reply {
        guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
        do {
            return try await callJSON(WhatsAppPortraitBatch.operation, body: query, as: WhatsAppPortraitBatch.Reply.self, timeout: .seconds(20))
        } catch {
            if WhatsAppPortrait.declined(error, incompatible: DesktopPeerLink.Failure.incompatible.localizedDescription) {
                throw WhatsAppPortrait.Failure.declined
            }
            throw error
        }
    }

    func performWhatsAppAction(_ action: MessagingRelayAction) async throws -> MessagingRelayAction {
        guard FeatureAccessStore.shared.whatsAppAvailable else { throw DesktopPeerLink.Failure.unavailable }
        return try await callJSON("whatsapp.hub.action.v1", body: action, as: MessagingRelayAction.self, timeout: .seconds(20))
    }

    private func callJSON<Body: Encodable, Output: Decodable>(
        _ operation: String,
        body: Body?,
        as outputType: Output.Type,
        timeout: Duration
    ) async throws -> Output {
        guard let host = host(for: .whatsApp), let target = host.target else {
            noteLinkCall(operation, host: "no Mac", step: "choice", error: DesktopPeerLink.Failure.unavailable)
            throw DesktopPeerLink.Failure.unavailable
        }
        let payload = try body.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        let reply = try await call(.init(operation, payload: payload), target: target, tailscaleAddress: awayAddress(for: host), timeout: timeout)
        return try JSONDecoder().decode(Output.self, from: Data(reply.payload.utf8))
    }
    #endif

    private func hosts(for feature: DesktopHostFeature) -> [DiscoveredHost] {
        let eligible = availableHosts.filter { !clientState.locallyDisconnectedHostIDs.contains($0.id) && $0.target != nil }
        let stated = feature == .whatsApp ? eligible.filter { $0.whatsAppLinked != nil } : []
        let order = DesktopHostOrder.order(eligible.map(\.id),
                                           answered: clientState.answeringHostIDs?[feature.rawValue],
                                           chosen: targetHost?.id,
                                           offering: Set(stated.filter { $0.whatsAppLinked == true }.map(\.id)),
                                           lacking: Set(stated.filter { $0.whatsAppLinked == false }.map(\.id)))
        return order.compactMap { id in eligible.first { $0.id == id } }
    }

    private func host(for feature: DesktopHostFeature) -> DiscoveredHost? {
        hosts(for: feature).first
    }

    private func awayAddress(for host: DiscoveredHost) -> String? {
        guard allowTailscale else { return nil }
        let claimed = Set(availableHosts.filter { $0.id != host.id }.compactMap(\.tailscaleAddress))
        return DesktopHostAddress.away(own: host.tailscaleAddress,
                                       configured: host.id == targetHost?.id ? tailscaleAddress : nil,
                                       claimed: claimed)
    }

    private func firstAnswer<Output>(
        for feature: DesktopHostFeature,
        _ ask: (DiscoveredHost, DesktopPeerLink.HostTarget) async throws -> Output
    ) async throws -> Output {
        var firstFailure: Error?
        for host in hosts(for: feature) {
            guard let target = host.target else { continue }
            do {
                let output = try await ask(host, target)
                noteAnswer(from: host, for: feature)
                return output
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if firstFailure == nil { firstFailure = error }
            }
        }
        if firstFailure == nil {
            noteLinkCall(feature.rawValue, host: "no Mac", step: "choice", error: DesktopPeerLink.Failure.unavailable)
        }
        throw firstFailure ?? DesktopPeerLink.Failure.unavailable
    }

    private func noteAnswer(from host: DiscoveredHost, for feature: DesktopHostFeature) {
        guard clientState.answeringHostIDs?[feature.rawValue] != host.id else { return }
        var answering = clientState.answeringHostIDs ?? [:]
        answering[feature.rawValue] = host.id
        clientState.answeringHostIDs = answering
        savePersistedState()
        PlaybackDiagnostics.shared.log("🖥 link", "\(feature.rawValue) answered by \(host.name)")
    }

    private var mcpTargetGeneration: UInt64 = 0

    private var mcpHost: DiscoveredHost? {
        guard let host = targetHost, host.hostingEnabled, host.target != nil,
              !clientState.locallyDisconnectedHostIDs.contains(host.id),
              clientState.revokedByHostNames[host.id] == nil else { return nil }
        if let synced = syncedRecords[DesktopPeerSyncAdapter.recordID(for: host.id)],
           synced.hostingEnabled == false || synced.publicKey != host.publicKey { return nil }
        return host
    }

    var mcpPeers: [MCPPeer] {
        guard let host = mcpHost else { return [] }
        return [MCPPeer(id: host.publicKey, name: host.name, symbol: "desktopcomputer")]
    }

    func mcpRequest(_ payload: String, macKey: String) async throws -> String {
        try Task.checkCancellation()
        guard let host = mcpHost, let target = host.target,
              target.hostPublicKey.base64EncodedString() == macKey else { throw DesktopPeerLink.Failure.unavailable }
        let generation = mcpTargetGeneration
        let reply = try await sendRequest(.init(Self.mcp, payload: payload), to: target,
                                          tailscaleAddress: awayAddress(for: host), timeout: .seconds(90),
                                          allowCloud: false, allowAutoEnroll: false)
        try Task.checkCancellation()
        guard generation == mcpTargetGeneration, mcpHost?.target == target else {
            throw DesktopPeerLink.Failure.unavailable
        }
        return reply.payload
    }

    func syncConversations(_ payload: String) async throws -> String {
        guard let target = targetHost?.target else { throw DesktopPeerLink.Failure.unavailable }
        return try await call(.init(Self.sync, payload: payload), target: target, tailscaleAddress: awayAddress, timeout: .seconds(15)).payload
    }

    private func call(_ request: DesktopPeerLink.Request, target: DesktopPeerLink.HostTarget,
                      tailscaleAddress: String?, timeout: Duration, allowCloud: Bool = true) async throws -> (payload: String, route: DesktopPeerLink.Route) {
        do {
            return try await callStream(request, target: target, tailscaleAddress: tailscaleAddress, timeout: timeout, allowCloud: allowCloud) { _ in }
        } catch {
            throw ReachabilityJournal.settled(error, cancelled: Task.isCancelled)
        }
    }

    private func callStream(_ request: DesktopPeerLink.Request, target: DesktopPeerLink.HostTarget,
                            tailscaleAddress: String?, timeout: Duration, allowCloud: Bool = true,
                            onChunk: @escaping @MainActor @Sendable (DesktopPeerLink.Response) -> Void) async throws -> (payload: String, route: DesktopPeerLink.Route) {
        try await sendRequest(request, to: target, tailscaleAddress: tailscaleAddress, timeout: timeout, allowCloud: allowCloud, allowAutoEnroll: true, onChunk: onChunk)
    }

    private final class LinkStep { var name = "lookup" }
    private var linkCalls = LinkCallJournal()

    private func noteLinkCall(_ operation: String, host: String, step: String, error: Error?) {
        if let error, ReachabilityJournal.saysNothing(error) { return }
        if let line = linkCalls.note(operation, host: host, step: step, reason: error?.localizedDescription) {
            PlaybackDiagnostics.shared.log("🖥 link", line)
        }
    }

    private func sendRequest(
        _ request: DesktopPeerLink.Request,
        to target: DesktopPeerLink.HostTarget,
        tailscaleAddress: String?,
        timeout: Duration,
        allowCloud: Bool,
        allowAutoEnroll: Bool,
        onChunk: (@MainActor @Sendable (DesktopPeerLink.Response) -> Void)? = nil
    ) async throws -> (payload: String, route: DesktopPeerLink.Route) {
        let step = LinkStep()
        do {
            let answer = try await sendRequest(request, to: target, tailscaleAddress: tailscaleAddress, timeout: timeout,
                                               allowCloud: allowCloud, allowAutoEnroll: allowAutoEnroll, step: step, onChunk: onChunk)
            noteLinkCall(request.operation, host: target.hostName, step: step.name, error: nil)
            return answer
        } catch {
            noteLinkCall(request.operation, host: target.hostName, step: step.name, error: error)
            throw error
        }
    }

    private func sendRequest(
        _ request: DesktopPeerLink.Request,
        to target: DesktopPeerLink.HostTarget,
        tailscaleAddress: String?,
        timeout: Duration,
        allowCloud: Bool,
        allowAutoEnroll: Bool,
        step: LinkStep,
        onChunk: (@MainActor @Sendable (DesktopPeerLink.Response) -> Void)? = nil
    ) async throws -> (payload: String, route: DesktopPeerLink.Route) {
        guard let hostPublicKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: target.hostPublicKey) else {
            throw DesktopPeerLink.Failure.invalidMessage
        }
        let identity = DesktopDeviceIdentity.shared
        let relay = allowCloud ? BananaAccount.shared.desktopRelaySocket(link: target.serviceName) : nil
        let response: DesktopPeerLink.Response
        let path: DesktopPeerLink.Route

        if let direct = try await DesktopPeerLink.connect(to: target, tailscaleAddress: tailscaleAddress, cloudFallback: relay != nil) {
            let (connection, route) = direct
            path = route
            step.name = route.rawValue
            defer { connection.cancel() }
            let challengeData = try await DesktopPeerLink.within(.seconds(8), connection: connection) {
                try await DesktopPeerLink.readData(from: connection)
            }
            guard let challenge = String(data: challengeData, encoding: .utf8),
                  DesktopCloudRelay.valid(challenge) else {
                throw DesktopPeerLink.Failure.invalidMessage
            }
            let requestID = DesktopCloudRelay.nonce()
            let (sealedPayload, session) = try DesktopPeerCrypto.sealRequest(
                request,
                requestID: requestID,
                challenge: challenge,
                clientPrivateKey: identity.privateKey,
                hostPublicKey: hostPublicKey
            )
            let frame = Data(requestID.utf8) + sealedPayload
            try await DesktopPeerLink.within(.seconds(8), connection: connection) {
                try await DesktopPeerLink.sendData(frame, to: connection)
            }
            var finalResponse: DesktopPeerLink.Response?
            var expectedSequence: UInt32 = 0
            while finalResponse == nil {
                let incoming = try await DesktopPeerLink.within(timeout, connection: connection) {
                    try await DesktopPeerLink.readData(from: connection)
                }
                if incoming.first == DesktopPeerCrypto.chunkPrefixByte {
                    let chunk = try DesktopPeerCrypto.openChunk(
                        DesktopPeerLink.Response.self,
                        payload: Data(incoming.dropFirst(1)),
                        expectedSequence: expectedSequence,
                        session: session
                    )
                    expectedSequence &+= 1
                    await MainActor.run { onChunk?(chunk) }
                } else {
                    finalResponse = try DesktopPeerCrypto.openResponse(
                        DesktopPeerLink.Response.self,
                        payload: incoming,
                        session: session
                    )
                }
            }
            response = finalResponse!
        } else if let relay {
            path = .cloud
            step.name = DesktopPeerLink.Route.cloud.rawValue
            response = try await DesktopCloudRelay.exchangeStreamV2(
                request,
                over: relay,
                clientPrivateKey: identity.privateKey,
                hostPublicKey: hostPublicKey,
                timeout: timeout
            ) { chunk in
                await MainActor.run { onChunk?(chunk) }
            }
        } else {
            step.name = "no route"
            throw DesktopPeerLink.Failure.unavailable
        }

        if let error = response.error {
            step.name = "\(path.rawValue), the Mac's answer"
            if error == DesktopPeerLink.disconnectedByHostError {
                clientState.revokedByHostNames[target.hostDeviceId] = target.hostName
                clientState.enrolledHosts.removeValue(forKey: target.hostDeviceId)
                if clientState.selectedHostID == target.hostDeviceId {
                    clientState.selectedHostID = nil
                }
                disconnectedByHostName = target.hostName
                savePersistedState()
                reconcileHosts()
                postDidChange()
                throw DesktopPeerLink.Failure.rejected(error)
            }
            if error == DesktopPeerLink.unauthorizedError,
               allowAutoEnroll,
               let ownRecord = buildOwnPeerRecord(),
               let envelope = DesktopPeerSyncCrypto.shared.seal(
                   ownRecord,
                   recordID: DesktopPeerSyncAdapter.recordID(for: ownRecord.deviceId)
               ) {
                let enrollBody = EnrollmentPayload(
                    deviceId: ownRecord.deviceId,
                    name: ownRecord.name,
                    platform: ownRecord.platform,
                    token: nil,
                    accountEnvelope: envelope
                )
                let enrollData = try JSONEncoder().encode(enrollBody)
                _ = try await sendRequest(
                    .init(Self.enroll, payload: String(decoding: enrollData, as: UTF8.self)),
                    to: target,
                    tailscaleAddress: tailscaleAddress,
                    timeout: .seconds(10),
                    allowCloud: allowCloud,
                    allowAutoEnroll: false
                )
                return try await sendRequest(
                    request,
                    to: target,
                    tailscaleAddress: tailscaleAddress,
                    timeout: timeout,
                    allowCloud: allowCloud,
                    allowAutoEnroll: false,
                    onChunk: onChunk
                )
            }
            throw DesktopPeerLink.Failure.rejected(error)
        }
        guard let payload = response.payload else { throw DesktopPeerLink.Failure.invalidMessage }
        return (payload, path)
    }

    private func reconcileHosts() {
        if storeCaptureInjected { return }
        let identity = DesktopDeviceIdentity.shared
        let myID = identity.deviceId
        let myPub = identity.publicKeyBase64

        var byID: [String: DiscoveredHost] = clientState.enrolledHosts
        var revokedHostIDs: Set<String> = []

        for record in syncedRecords.values where record.role == .host {
            let revokedHere = (record.revokedDeviceIDs ?? []).contains(myID)
                || (record.revokedPublicKeys ?? []).contains(myPub)
            if revokedHere {
                revokedHostIDs.insert(record.deviceId)
                clientState.revokedByHostNames[record.deviceId] = record.name
                byID.removeValue(forKey: record.deviceId)
                continue
            }
            clientState.revokedByHostNames.removeValue(forKey: record.deviceId)
            guard record.hostingEnabled != false else { continue }
            byID[record.deviceId] = DiscoveredHost(
                id: record.deviceId,
                name: record.name,
                publicKey: record.publicKey,
                tailscaleAddress: record.tailscaleAddress,
                hostingEnabled: record.hostingEnabled ?? true,
                source: .account,
                updatedAtMS: record.updatedAtMS,
                whatsAppLinked: record.whatsAppLinked
            )
        }

        let sortedHosts = byID.values.sorted { lhs, rhs in
            if lhs.updatedAtMS != rhs.updatedAtMS { return lhs.updatedAtMS > rhs.updatedAtMS }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        if availableHosts != sortedHosts {
            availableHosts = sortedHosts
        }

        let eligible = sortedHosts.filter { !clientState.locallyDisconnectedHostIDs.contains($0.id) }
        let nextTarget: DiscoveredHost?
        if let selected = clientState.selectedHostID,
           let match = eligible.first(where: { $0.id == selected }) {
            nextTarget = match
        } else {
            nextTarget = eligible.first
            clientState.selectedHostID = nextTarget?.id
        }

        let previousTarget = targetHost
        if targetHost != nextTarget {
            targetHost = nextTarget
        }
        if let advertisedIP = nextTarget?.tailscaleAddress, !advertisedIP.isEmpty {
            applyAutoTailscale(advertisedIP)
        }

        if nextTarget != nil {
            if disconnectedByHostName != nil { disconnectedByHostName = nil }
        } else {
            let revokedName = revokedHostIDs.first.flatMap { clientState.revokedByHostNames[$0] }
                ?? clientState.revokedByHostNames.values.first
            if disconnectedByHostName != revokedName {
                disconnectedByHostName = revokedName
            }
        }

        if previousTarget?.id != nextTarget?.id {
            lastConnectedModel = nil
            lastConnectedRoute = nil
            lastModelError = nil
            isProbingAvailability = false
            hasProbedAvailability = false
            lastProbeCompletedAt = nil
            probeGeneration &+= 1
            activeModelProbe?.cancel()
            activeModelProbe = nil
        }

        if previousTarget != nextTarget {
            postDidChange()
        }
    }

    private func applyAutoTailscale(_ advertisedIP: String?) {
        guard let advertisedIP = advertisedIP?.trimmingCharacters(in: .whitespacesAndNewlines),
              !advertisedIP.isEmpty,
              DesktopPeerLink.tailnetEndpoint(advertisedIP) != nil else { return }
        let current = UserDefaults.standard.string(forKey: Self.addressKey) ?? ""
        if current.isEmpty || current == clientState.autoTailscaleAddress {
            clientState.autoTailscaleAddress = advertisedIP
            if current != advertisedIP {
                UserDefaults.standard.set(advertisedIP, forKey: Self.addressKey)
                restoreTailscaleSettings()
            }
        }
    }
    #endif

    private func loadPersistedState() {
        Self.ensureDesktopLinkDirectory()
        guard let data = try? Data(contentsOf: Self.peersStateURL) else { return }
        #if os(macOS)
        if let decoded = try? JSONDecoder().decode(PersistedMacState.self, from: data) {
            macState = decoded
            rebuildLinkedDevicesList()
        }
        #else
        if let decoded = try? JSONDecoder().decode(PersistedClientState.self, from: data) {
            clientState = decoded
            for (id, record) in decoded.hostMemory?.records ?? [:] where syncedRecords[id] == nil {
                syncedRecords[id] = record
            }
        }
        #endif
    }

    private func savePersistedState() {
        Self.ensureDesktopLinkDirectory()
        #if os(macOS)
        if let data = try? JSONEncoder().encode(macState) {
            try? data.write(to: Self.peersStateURL, options: .atomic)
        }
        #else
        if let data = try? JSONEncoder().encode(clientState) {
            try? data.write(to: Self.peersStateURL, options: .atomic)
        }
        #endif
    }
}
#endif

#if DEBUG && os(iOS) && BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
extension DesktopAssistantLink {
    func injectStoreCapturePairing() {
        storeCaptureInjected = true
        let dummyPub = Data(repeating: 0x11, count: 32).base64EncodedString()
        targetHost = DiscoveredHost(
            id: "store-capture-mac",
            name: "Noor’s Mac",
            publicKey: dummyPub,
            tailscaleAddress: "100.101.102.103",
            hostingEnabled: true,
            source: .account,
            updatedAtMS: 0
        )
        availableHosts = targetHost.map { [$0] } ?? []
        isPaired = true
        tailscaleAddress = "100.101.102.103"
        allowTailscale = true
        let previewMode = ProcessInfo.processInfo.arguments
            .first(where: { $0.hasPrefix("--desktop-link-preview=") })
            .map { String($0.dropFirst("--desktop-link-preview=".count)) }
        if previewMode == "unavailable" {
            lastConnectedModel = nil
            lastConnectedRoute = nil
            lastModelError = "Could not reach Noor’s Mac."
        } else {
            lastConnectedModel = Model(
                modelId: "gemma-4",
                name: "Gemma 4",
                contextWindow: 131_072,
                maxTokens: 4096,
                thinkingLevel: "low"
            )
            lastConnectedRoute = .local
            lastModelError = nil
        }
        hasProbedAvailability = true
    }
}
#endif

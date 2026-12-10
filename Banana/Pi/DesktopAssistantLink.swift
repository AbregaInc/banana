#if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
import Foundation
import Network
import Security

@MainActor
final class DesktopAssistantLink: ObservableObject {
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

    var recipient: String? { pairing?.serviceName }

    private static let hello = "desktop.hello.v1"
    private static let describe = "assistant.model.v1"
    private static let infer = "assistant.generate.v1"
    private static let inferStream = "assistant.generate.v2"
    private static let sync = "assistant.sync.v1"
    private static let addressKey = "desktopLink.tailscaleAddress"
    private static let tailscalePreferenceKey = "desktopLink.allowTailscale"
    private static let pairingKey = "desktopLink.hasPairing"
    private static let peerMailKey = "desktopLink.allowPeerMail"

    static var hasSavedPairing: Bool { UserDefaults.standard.bool(forKey: pairingKey) }

    @Published private(set) var isPaired = false
    private var pairing: DesktopPeerLink.Pairing? {
        didSet { isPaired = pairing != nil }
    }

    private init() {
        pairing = Self.loadPairing()
        isPaired = pairing != nil
        if pairing != nil {
            UserDefaults.standard.set(true, forKey: Self.pairingKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.pairingKey)
        }
        #if os(iOS)
        restoreTailscaleSettings()
        restorePeerMailSettings()
        #endif
    }

    private func postDidChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    private static var keychain: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: "desktop-peer-v1",
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "banana.beta",
         kSecUseDataProtectionKeychain as String: true]
    }

    private static func loadPairing() -> DesktopPeerLink.Pairing? {
        var query = keychain
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return DesktopPeerLink.Pairing(code: data.base64EncodedString())
    }

    private func save(_ pair: DesktopPeerLink.Pairing) throws {
        let values = [kSecValueData as String: pair.key]
        let result = SecItemUpdate(Self.keychain as CFDictionary, values as CFDictionary)
        if result == errSecItemNotFound {
            let insertion = Self.keychain.merging(values) { _, value in value }
                .merging([kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { _, value in value }
            guard SecItemAdd(insertion as CFDictionary, nil) == errSecSuccess else { throw keychainFailure }
        } else if result != errSecSuccess {
            throw keychainFailure
        }
        pairing = pair
        UserDefaults.standard.set(true, forKey: Self.pairingKey)
    }

    private var keychainFailure: DesktopPeerLink.Failure {
        .rejected("Banana couldn’t save the pairing on this device.")
    }

    func forget() throws {
        let result = SecItemDelete(Self.keychain as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw keychainFailure }
        #if os(macOS)
        setCloudRelayEnabled(false)
        stopHosting()
        status = ""
        #else
        UserDefaults.standard.removeObject(forKey: Self.addressKey)
        UserDefaults.standard.removeObject(forKey: Self.tailscalePreferenceKey)
        restoreTailscaleSettings()
        #endif
        pairing = nil
        UserDefaults.standard.removeObject(forKey: Self.pairingKey)
        postDidChange()
    }

    #if os(macOS)
    @Published private(set) var status = ""
    @Published private(set) var hosting = false
    @Published private(set) var cloudEnabled = UserDefaults.standard.bool(forKey: "desktopLink.cloudEnabled")
    @Published private(set) var cloudConnected = false
    @Published private(set) var activePeerRequests = 0
    private var cloudHost: Task<Void, Never>?
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private var hostActivity: NSObjectProtocol?

    var pairingCode: String? { pairing?.code }

    private func updateHostActivity() {
        let shouldHold = hosting || cloudEnabled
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

    func enableHosting() throws {
        if pairing == nil { try save(.init()) }
        startHosting()
    }

    func startHosting() {
        guard let pairing else { return }
        startCloudHost(pairing)
        updateHostActivity()
        guard listener == nil else { return }
        do {
            let next = try NWListener(using: pairing.parameters(), on: DesktopPeerLink.port)
            next.service = .init(name: pairing.serviceName, type: DesktopPeerLink.serviceType)
            next.stateUpdateHandler = { [weak self, weak next] state in
                MainActor.assumeIsolated {
                    guard let self, let next, self.listener === next else { return }
                    switch state {
                    case .ready:
                        self.hosting = true
                        self.status = "Ready to connect"
                        self.updateHostActivity()
                    case .failed:
                        self.stopHosting()
                        self.status = "Couldn’t start the link. Check Local Network access and try again."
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
        }
    }

    func setCloudRelayEnabled(_ enabled: Bool) {
        guard cloudEnabled != enabled else { return }
        cloudEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "desktopLink.cloudEnabled")
        if enabled, let pairing {
            startCloudHost(pairing)
        } else {
            cloudHost?.cancel()
            cloudHost = nil
            cloudConnected = false
        }
        updateHostActivity()
    }

    private func startCloudHost(_ pairing: DesktopPeerLink.Pairing) {
        guard cloudEnabled, cloudHost == nil else { return }
        cloudHost = Task { [weak self] in
            var delay = 1
            while let self, !Task.isCancelled {
                let challenge = DesktopCloudRelay.nonce()
                if let request = BananaAccount.shared.desktopRelaySocket(link: pairing.serviceName, hostChallenge: challenge) {
                    do { try await self.serveCloud(request, pairing: pairing, challenge: challenge) }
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

    private func serveCloud(_ request: URLRequest, pairing: DesktopPeerLink.Pairing, challenge: String) async throws {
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
                          let value = try? DesktopCloudRelay.open(DesktopPeerLink.Request.self, frame: frame,
                              id: id, challenge: challenge, pairing: pairing, response: false),
                          seen.insert(id).inserted else { continue }
                    guard seen.count < 1_024 else { return }
                    guard jobs.count < 4 else { continue }
                    jobs[id] = Task {
                        defer { jobs[id] = nil }
                        do {
                            let response: DesktopPeerLink.Response
                            do {
                                let payload = try await answer(value) { chunk in
                                    let chunkFrame = try DesktopCloudRelay.sealChunk(chunk, id: id, challenge: challenge, pairing: pairing)
                                    try await socket.task.send(.data(chunkFrame))
                                }
                                response = .init(payload: payload, error: nil, kind: value.operation == Self.inferStream ? "final" : nil)
                            } catch is CancellationError {
                                return
                            } catch let error as DesktopPeerLink.Failure {
                                response = .init(payload: nil, error: error.localizedDescription)
                            } catch {
                                response = .init(payload: nil, error: error.localizedDescription)
                            }
                            try Task.checkCancellation()
                            let reply = try DesktopCloudRelay.seal(response, id: id, challenge: challenge,
                                                                  pairing: pairing, response: true)
                            try await socket.task.send(.data(reply))
                        } catch {}
                    }
                @unknown default: throw DesktopPeerLink.Failure.invalidMessage
                }
            }
        } onCancel: { socket.close() }
    }

    private func stopHosting() {
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        hosting = false
        updateHostActivity()
    }

    private func accept(_ connection: NWConnection) {
        guard listener != nil, connections.count < 4 else { connection.cancel(); return }
        let id = UUID()
        connections[id] = connection
        connection.start(queue: .main)
        Task {
            defer { connection.cancel(); connections.removeValue(forKey: id) }
            do {
                let request = try await DesktopPeerLink.within(.seconds(8), connection: connection) {
                    try await DesktopPeerLink.read(DesktopPeerLink.Request.self, from: connection)
                }
                guard connections[id] != nil else { return }
                let task = Task {
                    try await answer(request, direct: true) { chunk in
                        try await DesktopPeerLink.within(.seconds(8), connection: connection) {
                            try await DesktopPeerLink.send(chunk, to: connection)
                        }
                    }
                }
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in task.cancel() }
                let response: DesktopPeerLink.Response
                do {
                    let payload = try await task.value
                    response = .init(payload: payload, error: nil, kind: request.operation == Self.inferStream ? "final" : nil)
                } catch is CancellationError {
                    return
                } catch let error as DesktopPeerLink.Failure {
                    response = .init(payload: nil, error: error.localizedDescription)
                } catch {
                    response = .init(payload: nil, error: error.localizedDescription)
                }
                try await DesktopPeerLink.within(.seconds(8), connection: connection) {
                    try await DesktopPeerLink.send(response, to: connection)
                }
            } catch {
            }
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
        case "whatsapp.hub.key.v1":
            return try MacWhatsAppRelayHost.shared.exportSyncKeyBase64()
        case "whatsapp.hub.state.v1":
            let state = await MacWhatsAppRelayHost.shared.liveState()
            guard let state else { throw DesktopPeerLink.Failure.unavailable }
            return String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        case "whatsapp.hub.history.v1":
            guard let payload = request.payload,
                  let query = try? JSONDecoder().decode(MessagingRelayHistoryRequest.self, from: Data(payload.utf8)) else {
                throw DesktopPeerLink.Failure.invalidMessage
            }
            let thread = try await MacWhatsAppRelayHost.shared.liveHistory(query)
            return String(decoding: try JSONEncoder().encode(thread), as: UTF8.self)
        case "whatsapp.hub.search.v1":
            guard let payload = request.payload,
                  let query = try? JSONDecoder().decode(MessagingRelaySearchRequest.self, from: Data(payload.utf8)) else {
                throw DesktopPeerLink.Failure.invalidMessage
            }
            let response = try await MacWhatsAppRelayHost.shared.liveSearch(query)
            return String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
        case "whatsapp.hub.media.v1":
            guard let payload = request.payload,
                  let query = try? JSONDecoder().decode(MessagingRelayMediaRequest.self, from: Data(payload.utf8)) else {
                throw DesktopPeerLink.Failure.invalidMessage
            }
            let media = try await MacWhatsAppRelayHost.shared.liveMedia(query)
            return String(decoding: try JSONEncoder().encode(media), as: UTF8.self)
        case "whatsapp.hub.action.v1":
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

    @Published private(set) var allowTailscale = false
    @Published private(set) var tailscaleAddress = ""
    @Published private(set) var allowPeerMail = true
    @Published private(set) var lastModelError: String?
    @Published private(set) var lastConnectedRoute: DesktopPeerLink.Route?
    @Published private(set) var lastConnectedModel: Model?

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

    private var awayAddress: String? { allowTailscale ? tailscaleAddress : nil }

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
        UserDefaults.standard.set(address, forKey: Self.addressKey)
        restoreTailscaleSettings()
        postDidChange()
    }

    private func savePairing(_ candidate: DesktopPeerLink.Pairing, address: String?) throws {
        let sameMac = pairing == candidate
        try save(candidate)
        if !sameMac { UserDefaults.standard.removeObject(forKey: Self.tailscalePreferenceKey) }
        if !sameMac || address != nil { try setTailscaleAddress(address ?? "") }
        postDidChange()
    }

    func pair(with code: String, tailscaleAddress: String) async throws -> DesktopPeerLink.Route {
        guard let candidate = DesktopPeerLink.Pairing(code: code) else {
            throw DesktopPeerLink.Failure.rejected("Enter the pairing code shown on your Mac.")
        }
        let address = try validatedAddress(tailscaleAddress)
        let fallback = DesktopPeerLink.tailscaleFallback(address: address, preference: pairing == candidate ? tailscalePreference : nil)
        let route = try await authenticate(candidate, tailscaleAddress: fallback)
        try savePairing(candidate, address: address)
        return route
    }

    func pair(_ qr: DesktopPeerLink.PairingQR) async throws -> DesktopPeerLink.Route {
        let route = try await authenticate(qr.pairing, tailscaleAddress: nil, allowCloud: false)
        try savePairing(qr.pairing, address: qr.tailscaleAddress)
        return route
    }

    func checkConnection() async throws -> ConnectionCheckResult {
        guard let pairing else {
            lastModelError = DesktopPeerLink.Failure.unavailable.localizedDescription
            lastConnectedRoute = nil
            lastConnectedModel = nil
            throw DesktopPeerLink.Failure.unavailable
        }
        let route = try await authenticate(pairing, tailscaleAddress: awayAddress)
        do {
            let (model, describeRoute) = try await describeModel(using: pairing)
            lastConnectedRoute = describeRoute
            lastConnectedModel = model
            lastModelError = nil
            postDidChange()
            return ConnectionCheckResult(route: describeRoute, model: model, modelIssue: nil)
        } catch {
            lastConnectedRoute = route
            lastConnectedModel = nil
            lastModelError = error.localizedDescription
            postDidChange()
            return ConnectionCheckResult(route: route, model: nil, modelIssue: error.localizedDescription)
        }
    }

    private func authenticate(_ pairing: DesktopPeerLink.Pairing, tailscaleAddress: String?,
                              allowCloud: Bool = true) async throws -> DesktopPeerLink.Route {
        let reply = try await call(.init(Self.hello), pairing: pairing, tailscaleAddress: tailscaleAddress,
                                   timeout: .seconds(8), allowCloud: allowCloud)
        guard reply.payload == "ready" else { throw DesktopPeerLink.Failure.invalidMessage }
        return reply.route
    }

    func model() async -> Model? {
        guard let pairing else {
            lastModelError = nil
            lastConnectedRoute = nil
            lastConnectedModel = nil
            return nil
        }
        do {
            let (value, route) = try await describeModel(using: pairing)
            lastConnectedRoute = route
            lastConnectedModel = value
            lastModelError = nil
            return value
        } catch {
            lastConnectedModel = nil
            lastConnectedRoute = nil
            lastModelError = error.localizedDescription
            return nil
        }
    }

    private func describeModel(using pairing: DesktopPeerLink.Pairing) async throws -> (Model, DesktopPeerLink.Route) {
        let reply = try await call(.init(Self.describe), pairing: pairing, tailscaleAddress: awayAddress, timeout: .seconds(8))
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
        guard let pairing else { throw DesktopPeerLink.Failure.unavailable }
        let payload = try LocalInferenceTransport.pairedPayload(raw, recipient: pairing.serviceName)
        do {
            let result = try await callStream(
                .init(Self.inferStream, payload: payload),
                pairing: pairing,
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
                    pairing: pairing,
                    tailscaleAddress: awayAddress,
                    timeout: .seconds(300)
                ).payload
            }
            throw error
        }
    }

    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    func backfillWhatsApp() async throws -> Bool {
        guard let pairing else { return false }
        let archive = WhatsAppPeerArchive(directory: URL.applicationSupportDirectory.appending(path: "WhatsApp"))
        let local = try await Task.detached(priority: .utility) { try archive.identity() }.value
        let peerReply = try await call(.init("whatsapp.identity.v1", payload: local.owner), pairing: pairing, tailscaleAddress: awayAddress, timeout: .seconds(15), allowCloud: false)
        let peer = try JSONDecoder().decode(WhatsAppPeerArchive.Identity.self, from: Data(peerReply.payload.utf8))
        guard peer.owner == local.owner, peer.store != local.store else { throw WhatsAppPeerArchive.Failure.wrongAccount }
        let key = "whatsappHistory:" + local.store + ":" + peer.store
        let offsets = UserDefaults.standard.dictionary(forKey: key) as? [String: Int64] ?? [:]
        var sent = offsets["sent"] ?? 0
        var received = offsets["received"] ?? 0
        for _ in 0..<20 {
            try Task.checkCancellation()
            guard self.pairing == pairing else { throw CancellationError() }
            let after = sent
            let upload = try await Task.detached(priority: .utility) { try archive.page(after: after, expected: local) }.value
            let packet = WhatsAppPeerArchive.Exchange(receiver: peer, after: received, upload: upload)
            let payload = String(decoding: try JSONEncoder().encode(packet), as: UTF8.self)
            let response = try await call(.init("whatsapp.history.v1", payload: payload), pairing: pairing, tailscaleAddress: awayAddress, timeout: .seconds(20), allowCloud: false)
            let page = try JSONDecoder().decode(WhatsAppPeerArchive.Page.self, from: Data(response.payload.utf8))
            guard page.source == peer, page.end >= received, self.pairing == pairing else { throw WhatsAppPeerArchive.Failure.wrongAccount }
            try await Task.detached(priority: .utility) { try archive.merge(page, into: local) }.value
            sent = upload.end
            received = page.end
            UserDefaults.standard.set(["sent":sent,"received":received], forKey: key)
            if !upload.more && !page.more { return false }
        }
        return true
    }

    func fetchWhatsAppSyncKey() async throws -> String {
        guard let pairing else { throw DesktopPeerLink.Failure.unavailable }
        return try await call(.init("whatsapp.hub.key.v1"), pairing: pairing, tailscaleAddress: awayAddress, timeout: .seconds(10)).payload
    }

    func fetchWhatsAppState() async throws -> MessagingRelayState {
        try await callJSON("whatsapp.hub.state.v1", body: Optional<String>.none, as: MessagingRelayState.self, timeout: .seconds(12))
    }

    func fetchWhatsAppHistory(_ query: MessagingRelayHistoryRequest) async throws -> MessagingRelayThread {
        try await callJSON("whatsapp.hub.history.v1", body: query, as: MessagingRelayThread.self, timeout: .seconds(15))
    }

    func searchWhatsApp(_ query: MessagingRelaySearchRequest) async throws -> MessagingRelaySearchResponse {
        try await callJSON("whatsapp.hub.search.v1", body: query, as: MessagingRelaySearchResponse.self, timeout: .seconds(15))
    }

    func fetchWhatsAppMedia(_ query: MessagingRelayMediaRequest) async throws -> MessagingRelayMediaPayload {
        try await callJSON("whatsapp.hub.media.v1", body: query, as: MessagingRelayMediaPayload.self, timeout: .seconds(25))
    }

    func performWhatsAppAction(_ action: MessagingRelayAction) async throws -> MessagingRelayAction {
        try await callJSON("whatsapp.hub.action.v1", body: action, as: MessagingRelayAction.self, timeout: .seconds(20))
    }

    private func callJSON<Body: Encodable, Output: Decodable>(
        _ operation: String,
        body: Body?,
        as outputType: Output.Type,
        timeout: Duration
    ) async throws -> Output {
        guard let pairing else { throw DesktopPeerLink.Failure.unavailable }
        let payload = try body.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        let reply = try await call(.init(operation, payload: payload), pairing: pairing, tailscaleAddress: awayAddress, timeout: timeout)
        return try JSONDecoder().decode(Output.self, from: Data(reply.payload.utf8))
    }
    #endif

    func syncConversations(_ payload: String) async throws -> String {
        guard let pairing else { throw DesktopPeerLink.Failure.unavailable }
        return try await call(.init(Self.sync, payload: payload), pairing: pairing, tailscaleAddress: awayAddress, timeout: .seconds(15)).payload
    }

    private func call(_ request: DesktopPeerLink.Request, pairing: DesktopPeerLink.Pairing,
                      tailscaleAddress: String?, timeout: Duration, allowCloud: Bool = true) async throws -> (payload: String, route: DesktopPeerLink.Route) {
        try await callStream(request, pairing: pairing, tailscaleAddress: tailscaleAddress, timeout: timeout, allowCloud: allowCloud) { _ in }
    }

    private func callStream(_ request: DesktopPeerLink.Request, pairing: DesktopPeerLink.Pairing,
                            tailscaleAddress: String?, timeout: Duration, allowCloud: Bool = true,
                            onChunk: @escaping @MainActor @Sendable (DesktopPeerLink.Response) -> Void) async throws -> (payload: String, route: DesktopPeerLink.Route) {
        let relay = allowCloud ? BananaAccount.shared.desktopRelaySocket(link: pairing.serviceName) : nil
        let response: DesktopPeerLink.Response
        let path: DesktopPeerLink.Route
        if let direct = try await DesktopPeerLink.connect(to: pairing, tailscaleAddress: tailscaleAddress, cloudFallback: relay != nil) {
            let (connection, route) = direct
            path = route
            defer { connection.cancel() }
            try await DesktopPeerLink.within(.seconds(8), connection: connection) {
                try await DesktopPeerLink.send(request, to: connection)
            }
            var finalResponse: DesktopPeerLink.Response?
            while finalResponse == nil {
                let frame = try await DesktopPeerLink.within(timeout, connection: connection) {
                    try await DesktopPeerLink.read(DesktopPeerLink.Response.self, from: connection)
                }
                if frame.isTerminal {
                    finalResponse = frame
                } else {
                    await MainActor.run { onChunk(frame) }
                }
            }
            response = finalResponse!
        } else if let relay {
            path = .cloud
            response = try await DesktopCloudRelay.exchangeStream(request, over: relay, pairing: pairing, timeout: timeout) { chunk in
                await MainActor.run { onChunk(chunk) }
            }
        } else {
            throw DesktopPeerLink.Failure.unavailable
        }
        if let error = response.error { throw DesktopPeerLink.Failure.rejected(error) }
        guard let payload = response.payload else { throw DesktopPeerLink.Failure.invalidMessage }
        return (payload, path)
    }
    #endif
}
#endif

#if DEBUG && os(iOS)
extension DesktopAssistantLink {
    func injectStoreCapturePairing() {
        isPaired = true
        tailscaleAddress = "100.101.102.103"
        allowTailscale = true
    }
}
#endif

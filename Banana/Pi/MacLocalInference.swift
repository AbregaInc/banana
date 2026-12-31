#if BANANA_AI
#if os(macOS)
import CryptoKit
import Foundation
import os

@MainActor
final class MacLocalInference: ObservableObject {
    struct InferenceMetrics: Equatable, Sendable {
        let ttftMs: Int?
        let decodeTokensPerSecond: Double?
        let totalMs: Int
        let completionTokens: Int?
        let cachedPromptTokens: Int?
        let modelName: String
        let engineLabel: String
    }

    @Published private(set) var lastMetrics: InferenceMetrics?

    struct Configuration: Codable {
        let python: String
        let modelDirectory: String
        let modelId: String
        let serverModel: String
        let name: String
        let revision: String
        let port: Int
        let contextWindow: Int
        let maxTokens: Int
        let thinkingLevel: String
        let promptCacheGiB: Double?
        var promptCacheArgument: String {
            guard let promptCacheGiB, promptCacheGiB.isFinite, promptCacheGiB > 0,
                  promptCacheGiB <= 2 else { return "2" }
            return String(promptCacheGiB)
        }
        let temperature: Double?
        let topP: Double?
        let topK: Int?
        var server: String? = nil
        var directToolUse: Bool? = nil
        var loraAdapterDirectory: String? = nil
        var loraAdapterDigest: String? = nil
        var subscriptionProvider: SubscriptionCLIProvider? = nil
        var engine: String { String(serverModel.split(separator: "/", maxSplits: 1).first ?? "") }
        var usesMlxServe: Bool { engine == "mlxserve" }
        var isSubscription: Bool { subscriptionProvider != nil || engine == "subscription" }
        var resolvedSubscriptionProvider: SubscriptionCLIProvider? {
            subscriptionProvider ?? SubscriptionCLIProvider.from(modelId: modelId)
        }
        var agent: [String: Any] {
            var dict: [String: Any] = [
                "modelId": modelId, "name": name, "contextWindow": contextWindow,
                "maxTokens": maxTokens, "thinkingLevel": thinkingLevel,
            ]
            if directToolUse == true { dict["directToolUse"] = true }
            if isSubscription { dict["frontier"] = true }
            return dict
        }
    }
    struct VoiceAdapterSelection: Equatable, Sendable {
        let directory: String
        let digest: String
    }

    static let shared = MacLocalInference()
    var resolveVoiceAdapter: ((_ modelID: String, _ revision: String) -> VoiceAdapterSelection?)?
    var onVoiceAdapterLoadFailure: ((_ digest: String, _ reason: String) -> Void)?
    var isGeneratingOrBusy: Bool {
        activeGenerations > 0 || generationBusy || startInFlight != nil || MacSubscriptionInference.shared.isGeneratingOrBusy
    }
    private let currentMemory: () -> MacInferenceMemory?
    private let now: () -> ContinuousClock.Instant
    private var retryAfter: ContinuousClock.Instant?
    static let memoryStopped = Notification.Name("BananaMacModelStoppedForMemory")
    init(currentMemory: @escaping () -> MacInferenceMemory? = MacInferenceMemory.current,
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.currentMemory = currentMemory
        self.now = now
    }
    static let directory = AppSupport.directory.appending(path: "LocalInference", directoryHint: .isDirectory)
    static var verificationConfigurationURL: URL? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if AppSupport.isPiVerification, let index = args.firstIndex(of: "--assistant-inference-configuration"), index + 1 < args.count {
            return URL(filePath: args[index + 1])
        }
        #endif
        return nil
    }
    static var mlxServeExecutable: URL? {
        guard let url = Bundle.main.resourceURL?.appending(path: "MlxServe/mlx-serve"),
              FileManager.default.isExecutableFile(atPath: url.path(percentEncoded: false)) else { return nil }
        return url
    }
    static var supportsMlxServe: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 0))
            && mlxServeExecutable != nil
    }

    static var loraSupportProbeOverride: ((URL) -> Bool)?
    private static var loraSupportCache: [String: Bool] = [:]

    static func mlxServeSupportsLoRA(at executable: URL) -> Bool {
        if let override = loraSupportProbeOverride {
            return override(executable)
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: executable.path(percentEncoded: false))
        let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let cacheKey = "\(executable.path(percentEncoded: false))|\(mtime)|\(size)"
        if let cached = loraSupportCache[cacheKey] {
            return cached
        }
        let supported = probeMlxServeLoRA(at: executable)
        loraSupportCache[cacheKey] = supported
        return supported
    }

    static var supportsMlxServeLoRA: Bool {
        guard supportsMlxServe, let executable = mlxServeExecutable else { return false }
        return mlxServeSupportsLoRA(at: executable)
    }

    private static func probeMlxServeLoRA(at executable: URL) -> Bool {
        let proc = Process()
        proc.executableURL = executable
        proc.arguments = ["--help"]
        proc.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": NSTemporaryDirectory(),
        ]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        let buffer = OSAllocatedUnfairLock(initialState: Data())
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                buffer.withLock { $0.append(chunk) }
            }
        }
        do {
            try proc.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return false
        }
        let deadline = Date().addingTimeInterval(3.0)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if proc.isRunning {
            proc.terminate()
            pipe.fileHandleForReading.readabilityHandler = nil
            return false
        }
        proc.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        let remaining = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        let output = buffer.withLock { data -> String in
            if !remaining.isEmpty { data.append(remaining) }
            return String(decoding: data, as: UTF8.self)
        }
        return output.contains("--lora ")
    }

    static func mlxServeArguments(for config: Configuration, tokenEnv: String = "BANANA_WORKER_TOKEN") -> [String] {
        let prefixCacheMem: String = {
            if let gib = config.promptCacheGiB, gib.isFinite, gib >= 1, gib <= 2 {
                return "\(Int(gib.rounded()))GB"
            }
            return "1GB"
        }()
        var args = [
            "--model", config.modelDirectory,
            "--host", "127.0.0.1",
            "--port", String(config.port),
            "--no-vision",
            "--ctx-size", String(config.contextWindow),
            "--max-tokens", String(config.maxTokens),
            "--prefix-cache-mem", prefixCacheMem,
            "--no-pld",
        ]
        let configURL = URL(filePath: config.modelDirectory).appending(path: "config.json")
        if let data = try? Data(contentsOf: configURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let modelType = json["model_type"] as? String {
            args += LocalInferenceTransport.mlxServeModelFlags(forModelType: modelType)
        }
        if let adapterDirectory = config.loraAdapterDirectory, !adapterDirectory.isEmpty {
            args += ["--lora", adapterDirectory]
        }
        args += ["--api-key-env", tokenEnv, "--api-key-strict"]
        return args
    }

    static var runtimePython: URL? { Bundle.main.resourceURL?.appending(path: "PiRuntime/bin/python3") }

    func resolvedConfiguration() -> Configuration? {
        if let configuration { return configuration }
        if let url = Self.verificationConfigurationURL {
            return try? JSONDecoder().decode(Configuration.self, from: Data(contentsOf: url))
        }
        let store = LocalModel.shared
        if let provider = store.selectedSubscriptionProvider {
            guard case .available(let executablePath) = MacSubscriptionInference.shared.availability(for: provider) else {
                return nil
            }
            let resolved = MacSubscriptionInference.shared.resolvedModel(for: provider)
            let displayName = "\(provider.title) · \(resolved.displayName)"
            let effortLevel = MacSubscriptionInference.shared.effort(for: provider).rawValue
            var config = Configuration(
                python: executablePath,
                modelDirectory: "",
                modelId: provider.modelId,
                serverModel: "subscription/\(provider.rawValue)",
                name: displayName,
                revision: provider.rawValue,
                port: 0,
                contextWindow: provider.defaultContextWindow,
                maxTokens: provider.defaultMaxTokens,
                thinkingLevel: effortLevel,
                promptCacheGiB: nil,
                temperature: nil,
                topP: nil,
                topK: nil
            )
            config.server = executablePath
            config.directToolUse = true
            config.subscriptionProvider = provider
            return config
        }
        guard store.state == .ready, let manifest = store.manifest else { return nil }
        let profile = manifest.profile
        var server: String?
        let python: URL
        var serverModel = profile.serverModel
        if Self.supportsMlxServe, let executable = Self.mlxServeExecutable {
            server = executable.path(percentEncoded: false)
            python = executable
            if let suffix = serverModel.split(separator: "/", maxSplits: 1).dropFirst().first {
                serverModel = "mlxserve/\(suffix)"
            }
        } else {
            guard store.tier == .compact,
                  let runtime = Self.runtimePython,
                  FileManager.default.isExecutableFile(atPath: runtime.path(percentEncoded: false)) else { return nil }
            python = runtime
        }
        var configuration = Configuration(python: python.path(percentEncoded: false), modelDirectory: PinnedModelFiles.folder(for: manifest).path(percentEncoded: false),
                             modelId: profile.modelId, serverModel: serverModel, name: profile.name,
                             revision: manifest.revision, port: profile.macWorkerPort, contextWindow: profile.contextWindow,
                             maxTokens: profile.maxTokens, thinkingLevel: profile.thinkingLevel,
                             promptCacheGiB: profile.promptCacheGiB, temperature: nil, topP: nil, topK: nil)
        configuration.server = server
        configuration.directToolUse = profile.directToolUse
        if Self.supportsMlxServe,
           let executable = Self.mlxServeExecutable,
           store.tier == .large,
           Self.mlxServeSupportsLoRA(at: executable),
           let selection = resolveVoiceAdapter?(profile.modelId, manifest.revision) {
            configuration.loraAdapterDirectory = selection.directory
            configuration.loraAdapterDigest = selection.digest
        }
        return configuration
    }
    struct MemoryUnavailable: LocalizedError, CustomStringConvertible {
        let detail: String?
        let remote: Bool
        init(detail: String? = nil, remote: Bool = false) {
            self.detail = detail
            self.remote = remote
        }
        var description: String {
            let base = remote
                ? "Your Mac’s local model is paused because it needs more available memory"
                : "The local model is paused because this Mac needs more available memory"
            guard let detail, !detail.isEmpty else { return "\(base)." }
            return "\(base) (\(detail))."
        }
        var errorDescription: String? { description }
    }
    private var measuredWeights: (directory: String, revision: String, bytes: UInt64)?
    private func weightBytes(_ config: Configuration) -> UInt64 {
        if let cached = measuredWeights, cached.directory == config.modelDirectory,
           cached.revision == config.revision { return cached.bytes }
        let bytes: UInt64
        if Self.verificationConfigurationURL == nil, let manifest = LocalModel.shared.manifest,
           config.revision == manifest.revision {
            bytes = manifest.files.filter { $0.key.hasSuffix(".safetensors") }
                .reduce(0) { $0 + UInt64($1.value.bytes) }
        } else {
            let dir = URL(filePath: config.modelDirectory)
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
            var total: UInt64 = 0
            for file in files where file.pathExtension == "safetensors" {
                guard let size = PinnedModelFiles.size(of: file), size > 0 else { return 0 }
                total += UInt64(size)
            }
            bytes = total
        }
        if bytes > 0 { measuredWeights = (config.modelDirectory, config.revision, bytes) }
        return bytes
    }
    private var pressureEvents: DispatchSourceMemoryPressure?
    private var memoryCheck: Task<Void, Never>?
    private var swapWindow = MacInferenceMemory.SwapWindow()
    private var activeGenerations = 0
    private var stopping = false
    private var stopGeneration: UInt64 = 0
    private var stoppedForMemory = false { didSet { publishStatusSnapshot() } }
    private var lastMemoryStopDetail: String? { didSet { publishStatusSnapshot() } }
    private var lastLoggedDenial: (detail: String, at: ContinuousClock.Instant)?
    private var lastLoggedWarningAt: ContinuousClock.Instant?
    private static let memoryLogger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.boris.banana",
        category: "MacLocalInference"
    )

    private func logMemoryEvent(
        _ event: String,
        detail: String? = nil,
        sample: MacInferenceMemory? = nil,
        weightBytes: UInt64? = nil,
        modelId: String? = nil
    ) {
        var parts = [Date.now.ISO8601Format(), event]
        if let model = modelId ?? configuration?.modelId, !model.isEmpty {
            parts.append("model=\(model)")
        }
        if let detail, !detail.isEmpty {
            parts.append("detail=\"\(detail)\"")
        }
        if let weightBytes, weightBytes > 0 {
            parts.append("weights=\(MacInferenceMemory.formatGiB(weightBytes))")
            if let sample, let required = sample.requiredColdHeadroom(weightBytes: weightBytes) {
                parts.append("required=\(MacInferenceMemory.formatGiB(required))")
            }
        }
        if let sample {
            parts.append(sample.diagnosticSummary)
        }
        let line = parts.joined(separator: " ")
        Self.memoryLogger.notice("\(line, privacy: .public)")

        let logURL = Self.directory.appending(path: "memory.log")
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path(percentEncoded: false)),
               let size = (attrs[.size] as? NSNumber)?.uint64Value,
               size > 256 * 1024 {
                if let existing = try? Data(contentsOf: logURL), existing.count > 128 * 1024 {
                    let tail = existing.suffix(128 * 1024)
                    let trimmed = tail.firstIndex(of: 10).map { tail.suffix(from: tail.index(after: $0)) } ?? tail
                    try? Data(trimmed).write(to: logURL, options: .atomic)
                } else {
                    try? FileManager.default.removeItem(at: logURL)
                }
            }
            if !FileManager.default.fileExists(atPath: logURL.path(percentEncoded: false)) {
                FileManager.default.createFile(atPath: logURL.path(percentEncoded: false), contents: nil)
            }
            let handle = try FileHandle(forWritingTo: logURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((line + "\n").utf8))
        } catch {
        }
    }

    private func logThrottledDenial(
        _ detail: String,
        sample: () -> MacInferenceMemory?,
        weightBytes: UInt64?,
        modelId: String?
    ) {
        let currentTime = now()
        if let last = lastLoggedDenial,
           last.detail == detail,
           last.at.duration(to: currentTime) < .seconds(30) {
            return
        }
        lastLoggedDenial = (detail, currentTime)
        logMemoryEvent("denied", detail: detail, sample: sample(), weightBytes: weightBytes, modelId: modelId)
    }

    func memoryDenialDetail(_ config: Configuration) -> String? {
        if config.isSubscription { return nil }
        if let retryAfter, now() < retryAfter {
            let detail = lastMemoryStopDetail ?? "cooling down after a recent memory pause"
            logThrottledDenial(detail, sample: { currentMemory() }, weightBytes: nil, modelId: config.modelId)
            return detail
        }
        let alive = process?.isRunning == true
        if alive && stopping {
            guard stoppedForMemory else { return "the previous model worker is still stopping" }
            let detail = lastMemoryStopDetail ?? "stopping after a memory pause"
            logThrottledDenial(detail, sample: { currentMemory() }, weightBytes: nil, modelId: config.modelId)
            return detail
        }
        guard let state = currentMemory() else {
            let detail = "unable to read macOS memory status"
            logThrottledDenial(detail, sample: { nil }, weightBytes: nil, modelId: config.modelId)
            return detail
        }
        let weights = alive ? 0 : weightBytes(config)
        if let detail = state.denialReason(weightBytes: weights, resident: alive) {
            logThrottledDenial(detail, sample: { state }, weightBytes: alive ? nil : weights, modelId: config.modelId)
            return detail
        }
        lastLoggedDenial = nil
        return nil
    }

    func memoryAllows(_ config: Configuration) -> Bool {
        memoryDenialDetail(config) == nil
    }

    private func retiringWorker(for modelID: String) -> Process? {
        guard stopping, !stoppedForMemory, configuration?.modelId == modelID,
              let process, process.isRunning else { return nil }
        return process
    }

    func canEnqueueGeneration(_ config: Configuration) -> Bool {
        retiringWorker(for: config.modelId) != nil || memoryAllows(config)
    }

    private func waitForRetiringWorker(for modelID: String) async throws {
        guard let child = retiringWorker(for: modelID) else { return }
        let generation = stopGeneration
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while child.isRunning {
            guard ContinuousClock.now < deadline else {
                throw AssistantFailure(message: "The previous model worker is still stopping. Try again.")
            }
            try await Task.sleep(for: .milliseconds(25))
            guard generation == stopGeneration, configuration?.modelId == modelID else {
                if stoppedForMemory { throw MemoryUnavailable(detail: lastMemoryStopDetail) }
                throw CancellationError()
            }
        }
        try Task.checkCancellation()
    }

    func memoryUnavailableMessage(_ config: Configuration, remote: Bool = false) -> String? {
        guard let detail = memoryDenialDetail(config) else { return nil }
        return MemoryUnavailable(detail: detail, remote: remote).localizedDescription
    }

    private func residentMemoryDenial(_ state: MacInferenceMemory?) -> String? {
        guard let state else { return "unable to read macOS memory status" }
        if let reason = state.denialReason(weightBytes: 0, resident: true) { return reason }
        guard !ready || activeGenerations > 0 else { swapWindow.clear(); return nil }
        return swapWindow.denialReason(for: state, at: now())
    }

    private func checkMemory(_ config: Configuration) throws {
        if stopping, process?.isRunning == true {
            if stoppedForMemory { throw MemoryUnavailable(detail: lastMemoryStopDetail) }
            throw AssistantFailure(message: "The local inference worker is stopping. Try again.")
        }
        if process?.isRunning == true {
            let sample = currentMemory()
            if let detail = residentMemoryDenial(sample) {
                stopForMemory(detail: detail, sample: sample)
                throw MemoryUnavailable(detail: detail)
            }
        } else if let detail = memoryDenialDetail(config) {
            stopForMemory(detail: detail)
            throw MemoryUnavailable(detail: detail)
        }
    }

    private func monitorMemory(of child: Process) {
        pressureEvents?.cancel()
        memoryCheck?.cancel()
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak child, weak source] in
            MainActor.assumeIsolated {
                guard let self, let child, self.process === child else { return }
                if source?.data.contains(.critical) == true {
                    self.stopForMemory(detail: "macOS memory pressure critical")
                    return
                }
                let state = self.currentMemory()
                if let detail = self.residentMemoryDenial(state) {
                    self.stopForMemory(detail: detail, sample: state)
                    return
                }
                let currentTime = self.now()
                if self.lastLoggedWarningAt.map({ $0.duration(to: currentTime) >= .seconds(30) }) ?? true {
                    self.lastLoggedWarningAt = currentTime
                    self.logMemoryEvent("pressure-warning-tolerated", sample: state, modelId: self.configuration?.modelId)
                }
            }
        }
        pressureEvents = source
        source.activate()
        memoryCheck = Task { [weak self, weak child] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let child, self.process === child, child.isRunning else { return }
                let state = self.currentMemory()
                if let detail = self.residentMemoryDenial(state) {
                    self.stopForMemory(detail: detail, sample: state)
                    return
                }
            }
        }
    }

    private func stopForMemory(detail: String? = nil, sample: MacInferenceMemory? = nil) {
        let shouldNotify = !stoppedForMemory
        if !stopping, process?.isRunning == true {
            retryAfter = now().advanced(by: .seconds(30))
        }
        if let detail { lastMemoryStopDetail = detail }
        stoppedForMemory = true
        logMemoryEvent(
            "stop-for-memory",
            detail: lastMemoryStopDetail ?? detail,
            sample: sample ?? currentMemory(),
            weightBytes: nil,
            modelId: configuration?.modelId
        )
        stop(immediate: true)
        if shouldNotify { NotificationCenter.default.post(name: Self.memoryStopped, object: self) }
    }
    private static let idleTimeout: Duration = .seconds(15 * 60)
    private var idleUnloadTask: Task<Void, Never>?
    private var startInFlight: Task<Void, Error>?
    private var startWaiters: [CancellableWaiter] = []
    private final class CancellableWaiter: @unchecked Sendable {
        let id = UUID()
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Error>?
        private var finished = false
        private var cancelled = false

        @discardableResult
        func attach(_ cont: CheckedContinuation<Void, Error>) -> Bool {
            let abort = lock.withLock { () -> Bool in
                if cancelled || finished { return true }
                continuation = cont
                return false
            }
            if abort {
                cont.resume(throwing: CancellationError())
                return false
            }
            return true
        }

        @discardableResult
        func resume(with result: Result<Void, Error>) -> Bool {
            let cont = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                guard !finished else { return nil }
                finished = true
                let c = continuation
                continuation = nil
                return c
            }
            guard let cont else { return false }
            cont.resume(with: result)
            return true
        }

        func cancel() {
            let cont = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                cancelled = true
                guard !finished else { return nil }
                finished = true
                let c = continuation
                continuation = nil
                return c
            }
            cont?.resume(throwing: CancellationError())
        }
    }
    private var generationQueue: [CancellableWaiter] = []
    private var generationBusy = false
    private var pendingAdapterReload = false

    func reloadForVoiceAdapterChange() {
        if activeGenerations == 0 && !generationBusy && startInFlight == nil {
            pendingAdapterReload = false
            clearConfiguration()
        } else {
            pendingAdapterReload = true
        }
    }

    private struct StatusSnapshot: Sendable {
        var available = false
        var reason = "Local model unavailable. Try again."
        var contextWindow = 32768
        var modelName = "Local Mac model"

        var dictionary: [String: Any] {
            ["available": available, "reason": reason, "contextWindow": contextWindow, "modelName": modelName]
        }
    }

    private let statusLock = OSAllocatedUnfairLock(initialState: StatusSnapshot())
    private(set) var configuration: Configuration? { didSet { publishStatusSnapshot() } }
    private var process: Process?
    private var ready = false { didSet { publishStatusSnapshot() } }
    var isProcessReady: Bool {
        if let config = configuration ?? resolvedConfiguration(), config.isSubscription {
            return true
        }
        return ready && process?.isRunning == true
    }
    private let workerToken: String = {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }()
    private var workerProof: String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("banana-worker".utf8), using: SymmetricKey(data: Data(workerToken.utf8)))
        return mac.map { String(format: "%02x", $0) }.joined()
    }
    private func workerRequest(_ config: Configuration, _ path: String) -> URLRequest {
        var request = URLRequest(url: endpoint(config, path))
        if config.usesMlxServe {
            request.setValue("Bearer \(workerToken)", forHTTPHeaderField: "Authorization")
        } else {
            request.setValue(workerToken, forHTTPHeaderField: "X-Banana-Token")
        }
        return request
    }
    private func fromOwnWorker(_ response: URLResponse) -> Bool {
        if configuration?.usesMlxServe == true { return response is HTTPURLResponse }
        guard let value = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Banana-Worker") else { return false }
        return value.utf8.count == workerProof.utf8.count && zip(value.utf8, workerProof.utf8).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 600
        config.timeoutIntervalForResource = 600
        return URLSession(configuration: config)
    }()
    nonisolated var statusSnapshot: [String: Any] {
        statusLock.withLock { $0.dictionary }
    }

    private func publishStatusSnapshot() {
        if let config = configuration ?? resolvedConfiguration(),
           let provider = config.resolvedSubscriptionProvider {
            let snapshot = StatusSnapshot(
                available: true,
                reason: "\(config.name) · \(provider.engineLabel)",
                contextWindow: config.contextWindow,
                modelName: config.name
            )
            statusLock.withLock { $0 = snapshot }
            return
        }
        let snapshot = StatusSnapshot(
            available: ready,
            reason: ready ? "\(configuration?.name ?? "Local model") · On this Mac" : (stoppedForMemory ? MemoryUnavailable(detail: lastMemoryStopDetail).localizedDescription : "Local model unavailable. Try again."),
            contextWindow: configuration?.contextWindow ?? 32768,
            modelName: configuration?.name ?? "Local Mac model"
        )
        statusLock.withLock { $0 = snapshot }
    }

    var status: [String: Any] {
        publishStatusSnapshot()
        return statusSnapshot
    }

    func warmInBackground() {
        if let config = resolvedConfiguration(), config.isSubscription {
            publishStatusSnapshot()
            return
        }
        guard process?.isRunning != true || !ready else {
            scheduleIdleUnload()
            return
        }
        guard startInFlight == nil, let config = resolvedConfiguration(), memoryAllows(config) else { return }
        Task { [weak self] in
            try? await self?.startIfConfigured()
        }
    }

    private func scheduleIdleUnload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = Task { [weak self] in
            do { try await Task.sleep(for: Self.idleTimeout) } catch { return }
            guard let self, self.activeGenerations == 0, !self.generationBusy, self.process?.isRunning == true else { return }
            self.stop()
        }
    }

    private func acquireGenerationSlot(onQueued: (@MainActor () -> Void)? = nil) async throws {
        try Task.checkCancellation()
        if !generationBusy {
            generationBusy = true
            idleUnloadTask?.cancel()
            idleUnloadTask = nil
            return
        }
        guard generationQueue.count < 3 else {
            throw AssistantFailure(message: "The local model is busy. Try again in a moment.")
        }
        onQueued?()
        let waiter = CancellableWaiter()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if waiter.attach(continuation) {
                    generationQueue.append(waiter)
                }
            }
        } onCancel: {
            waiter.cancel()
            Task { @MainActor [weak self] in
                self?.generationQueue.removeAll { $0.id == waiter.id }
            }
        }
    }

    private func releaseGenerationSlot() {
        while !generationQueue.isEmpty {
            let next = generationQueue.removeFirst()
            if next.resume(with: .success(())) { return }
        }
        generationBusy = false
        if activeGenerations == 0 && pendingAdapterReload {
            pendingAdapterReload = false
            clearConfiguration()
            return
        }
        if activeGenerations == 0 && !stopping && process?.isRunning == true {
            scheduleIdleUnload()
        }
    }

    func startIfConfigured() async throws {
        if let config = configuration ?? resolvedConfiguration(),
           let provider = config.resolvedSubscriptionProvider {
            switch MacSubscriptionInference.shared.availability(for: provider) {
            case .available:
                configuration = config
                publishStatusSnapshot()
                return
            case .missingCLI:
                throw AssistantFailure(message: "\(provider.title) CLI (\(provider.executableName)) is not installed.")
            case .sandboxed:
                throw AssistantFailure(message: "\(provider.title) requires direct Mac Banana.")
            }
        }
        if ready && process?.isRunning == true {
            scheduleIdleUnload()
            return
        }
        if let startInFlight {
            try Task.checkCancellation()
            let waiter = CancellableWaiter()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if waiter.attach(continuation) {
                        startWaiters.append(waiter)
                    }
                }
            } onCancel: {
                waiter.cancel()
                Task { @MainActor [weak self] in
                    self?.startWaiters.removeAll { $0.id == waiter.id }
                }
            }
            _ = startInFlight
            return
        }
        let generation = stopGeneration
        let task = Task { try await self.performStartIfConfigured() }
        startInFlight = task
        let result: Result<Void, Error>
        do {
            try await task.value
            result = .success(())
        } catch {
            if error is CancellationError, stopGeneration != generation, stoppedForMemory {
                result = .failure(MemoryUnavailable(detail: lastMemoryStopDetail))
            } else {
                result = .failure(error)
            }
        }
        if startInFlight == task {
            startInFlight = nil
            let waiters = startWaiters
            startWaiters.removeAll()
            for waiter in waiters { waiter.resume(with: result) }
        }
        try result.get()
    }

    private func performStartIfConfigured() async throws {
        if configuration == nil {
            guard let candidate = resolvedConfiguration() else { return }
            guard (1024...65535).contains(candidate.port), candidate.contextWindow >= 4096,
                  candidate.maxTokens > 0, candidate.maxTokens < candidate.contextWindow,
                  ["off", "low", "medium", "high", "xhigh"].contains(candidate.thinkingLevel),
                  ["locals", "mlx", "mlxserve"].contains(candidate.engine), candidate.serverModel.split(separator: "/").count == 2,
                  !candidate.modelId.isEmpty,
                  (candidate.temperature ?? 0.6).isFinite, (candidate.temperature ?? 0.6) >= 0,
                  (candidate.topP ?? 0.95).isFinite, (0...1).contains(candidate.topP ?? 0.95), (candidate.topP ?? 0.95) > 0,
                  (candidate.topK ?? 20) >= 0,
                  candidate.modelDirectory.hasPrefix("/"),
                  FileManager.default.isExecutableFile(atPath: candidate.usesMlxServe ? (candidate.server ?? "") : candidate.python),
                  (FileManager.default.fileExists(atPath: candidate.modelDirectory + "/model.safetensors.index.json") ||
                   FileManager.default.fileExists(atPath: candidate.modelDirectory + "/model.safetensors")) else {
                throw AssistantFailure(message: "This Mac's model isn't complete. Banana will fetch it again.")
            }
            configuration = candidate
        }
        var attemptedLoRAFallback = false
        while true {
            guard let config = configuration else { return }
            do {
                try await launchAndAwaitReadiness(config: config)
                return
            } catch {
                if error is CancellationError || error is MemoryUnavailable || stoppedForMemory || attemptedLoRAFallback {
                    throw error
                }
                guard config.usesMlxServe,
                      let failedAdapterDir = config.loraAdapterDirectory,
                      !failedAdapterDir.isEmpty else {
                    throw error
                }
                attemptedLoRAFallback = true
                let failedDigest = config.loraAdapterDigest ?? failedAdapterDir
                let reason = recentEngineLogExcerpt()
                onVoiceAdapterLoadFailure?(failedDigest, reason)
                logMemoryEvent("lora-fallback", detail: reason, modelId: config.modelId)
                cleanupFailedChildForFallback()
                configuration?.loraAdapterDirectory = nil
                configuration?.loraAdapterDigest = nil
            }
        }
    }

    private func cleanupFailedChildForFallback() {
        pressureEvents?.cancel()
        pressureEvents = nil
        memoryCheck?.cancel()
        memoryCheck = nil
        ready = false
        stopping = false
        stoppedForMemory = false
        lastMemoryStopDetail = nil
        if let old = process {
            if old.isRunning {
                kill(old.processIdentifier, SIGKILL)
                old.waitUntilExit()
            }
            process = nil
        }
    }

    private func recentEngineLogExcerpt() -> String {
        let logURL = Self.directory.appending(path: "engine.log")
        guard let data = try? Data(contentsOf: logURL), !data.isEmpty else {
            return "mlx-serve failed to start with voice adapter"
        }
        let text = String(decoding: data.suffix(512), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "mlx-serve failed to start with voice adapter" }
        return text.count <= 200 ? text : String(text.suffix(200))
    }

    private func launchAndAwaitReadiness(config: Configuration) async throws {
        try checkMemory(config)
        if ready && process?.isRunning == true { return }
        if process?.isRunning != true {
            if config.usesMlxServe { await Self.stopOrphanedServer(config) }
            let generation = stopGeneration
            let occupied = await portAnswers(config)
            if stopGeneration != generation {
                if stoppedForMemory { throw MemoryUnavailable(detail: lastMemoryStopDetail) }
                throw CancellationError()
            }
            try Task.checkCancellation()
            if occupied && process?.isRunning != true {
                throw AssistantFailure(message: "Another program is using Banana's inference port. Quit it, or restart the Mac, and try again.")
            }
        }
        try checkMemory(config)
        if process?.isRunning != true {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            let log = Self.directory.appending(path: "engine.log")
            FileManager.default.createFile(atPath: log.path(percentEncoded: false), contents: nil)
            let output = try FileHandle(forWritingTo: log)
            defer { try? output.close() }
            let child = Process()
            if config.usesMlxServe, let server = config.server {
                let home = Self.directory.appending(path: "mlx-serve-home", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
                child.executableURL = URL(filePath: server)
                child.arguments = Self.mlxServeArguments(for: config)
                child.environment = ["BANANA_WORKER_TOKEN": workerToken, "HOME": home.path(percentEncoded: false), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": NSTemporaryDirectory()]
            } else {
                guard let worker = Bundle.main.url(forResource: "pi-inference-worker", withExtension: "py") else {
                    throw AssistantFailure(message: "The local inference worker is missing from this build.")
                }
                child.executableURL = URL(filePath: config.python)
                child.arguments = ["-I", "-B", worker.path(percentEncoded: false), String(ProcessInfo.processInfo.processIdentifier), "--model", config.modelDirectory,
                    "--engines", config.engine, "--preload", config.engine, "--host", "127.0.0.1", "--port", String(config.port),
                    "--slots", "1", "--cache-gb", config.promptCacheArgument, "--max-context", String(config.contextWindow), "--max-tokens", String(config.maxTokens),
                    "--temp", String(config.temperature ?? 0.6), "--top-p", String(config.topP ?? 0.95), "--top-k", String(config.topK ?? 20)]
                child.environment = ["BANANA_WORKER_TOKEN": workerToken,
                    "HOME": FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                    "TMPDIR": NSTemporaryDirectory(), "PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "HF_HUB_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1", "DO_NOT_TRACK": "1"]
            }
            child.standardOutput = output; child.standardError = output
            swapWindow.clear()
            guard let sample = currentMemory() else {
                let detail = "unable to read macOS memory status"
                stopForMemory(detail: detail); throw MemoryUnavailable(detail: detail)
            }
            let weights = weightBytes(config)
            if let detail = sample.denialReason(weightBytes: weights, resident: false) {
                stopForMemory(detail: detail, sample: sample); throw MemoryUnavailable(detail: detail)
            }
            _ = swapWindow.denialReason(for: sample, at: now())
            logMemoryEvent("start", sample: sample, weightBytes: weights, modelId: config.modelId)
            try child.run()
            if config.usesMlxServe {
                try? Data("\(child.processIdentifier)".utf8).write(to: Self.serverPIDFile, options: .atomic)
            }
            process = child
            ready = false
            stopping = false
            stoppedForMemory = false
            lastMemoryStopDetail = nil
            monitorMemory(of: child)
        }
        guard let child = process else { throw MemoryUnavailable(detail: lastMemoryStopDetail) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(240))
        while ContinuousClock.now < deadline {
            try requireCurrent(child)
            try Task.checkCancellation()
            if let ids = try? await models(config) {
                try requireCurrent(child)
                try checkMemory(config)
                guard config.usesMlxServe ? !ids.isEmpty : ids.contains(config.serverModel) else {
                    stop()
                    throw AssistantFailure(message: "The local worker loaded a different model than this build expects. Update Banana and try again.")
                }
                if !ready {
                    logMemoryEvent("ready", sample: currentMemory(), modelId: config.modelId)
                }
                ready = true
                if activeGenerations == 0 { scheduleIdleUnload() }
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        try requireCurrent(child)
        stop()
        throw AssistantFailure(message: "The local model did not become ready within four minutes.")
    }

    func generate(_ raw: String,
                  onTextDelta: (@MainActor (String) -> Void)? = nil,
                  onStatus: (@MainActor (String) -> Void)? = nil,
                  mcpToolExecutor: BananaLocalMCPServer.ToolExecutor? = nil) async throws -> String {
        guard let input = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
            throw AssistantFailure(message: "Invalid local inference request.")
        }
        if input["backend"] == nil {
            return try await AppleFoundationModel.generate(raw)
        }
        guard input["backend"] as? String == "mac-local" else {
            throw AssistantFailure(message: "Unsupported inference backend. No fallback was used.")
        }
        if let config = resolvedConfiguration(), let provider = config.resolvedSubscriptionProvider {
            guard input["modelId"] as? String == config.modelId else {
                throw AssistantFailure(message: "The requested model is not configured on this Mac.")
            }
            publishStatusSnapshot()
            let started = ContinuousClock.now
            do {
                let outcome = try await MacSubscriptionInference.shared.generate(
                    input: input,
                    provider: provider,
                    onTextDelta: onTextDelta,
                    onStatus: onStatus,
                    mcpToolExecutor: mcpToolExecutor
                )
                lastMetrics = InferenceMetrics(
                    ttftMs: outcome.ttftMs,
                    decodeTokensPerSecond: nil,
                    totalMs: outcome.durationMs,
                    completionTokens: outcome.outputTokens,
                    cachedPromptTokens: outcome.cachedTokens,
                    modelName: config.name,
                    engineLabel: provider.engineLabel
                )
                var summary = inferenceSummary(config, started: started, outcome: "success")
                summary["promptTokens"] = PerformanceSummary.size(outcome.inputTokens)
                summary["outputTokens"] = PerformanceSummary.size(outcome.outputTokens)
                summary["cachedTokens"] = PerformanceSummary.size(outcome.cachedTokens)
                summary["ttft"] = PerformanceSummary.firstToken(outcome.ttftMs, streaming: false)
                summary["recovery"] = "no"
                PerformanceTelemetry.shared.record(summary)
                return outcome.output
            } catch {
                let failure = inferenceSummary(config, started: started, outcome: Task.isCancelled ? "cancelled" : "failure")
                PerformanceTelemetry.shared.record(failure)
                onTextDelta?("")
                throw error
            }
        }
        let requestedModel = PerformanceSummary.model(input["modelId"] as? String)
        let queueInterval = PerformanceTelemetry.shared.begin("queue")
        do {
            try await acquireGenerationSlot(onQueued: { onStatus?("Waiting for Mac…") })
            PerformanceTelemetry.shared.finish(queueInterval, name: requestedModel, outcome: "success")
        } catch {
            PerformanceTelemetry.shared.finish(queueInterval, name: requestedModel, outcome: Task.isCancelled ? "cancelled" : "failure")
            throw error
        }
        defer { releaseGenerationSlot() }
        if let modelID = input["modelId"] as? String {
            try await waitForRetiringWorker(for: modelID)
        }
        if process?.isRunning != true || !ready {
            let name = (configuration ?? resolvedConfiguration())?.name ?? "local model"
            onStatus?("Loading \(name) on your Mac…")
        }
        let needsLoad = process?.isRunning != true || !ready
        let loadInterval = needsLoad ? PerformanceTelemetry.shared.begin("load") : nil
        do {
            try await startIfConfigured()
            PerformanceTelemetry.shared.finish(loadInterval, name: requestedModel, outcome: "success")
        } catch {
            PerformanceTelemetry.shared.finish(loadInterval, name: requestedModel, outcome: Task.isCancelled ? "cancelled" : "failure",
                                               memoryDenied: error is MemoryUnavailable)
            throw error
        }
        onStatus?("")
        guard ready, let child = process, let config = configuration, input["modelId"] as? String == config.modelId else {
            throw AssistantFailure(message: "The requested local model is not configured on this Mac.")
        }
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        activeGenerations += 1
        defer {
            activeGenerations -= 1
            if activeGenerations == 0 {
                swapWindow.clear()
                scheduleIdleUnload()
            }
        }
        let temperature = config.temperature ?? 0.6
        let topP = config.topP ?? 0.95
        let topK = config.topK ?? 20
        let backend: LocalInferenceTransport.Backend = config.usesMlxServe ? .mlxServe : .worker
        let hasTools = !((input["tools"] as? [[String: Any]] ?? []).isEmpty)
        let requiresToolCall = (input["toolChoice"] as? String) == "required"
        let shouldStream = onTextDelta != nil
            && config.usesMlxServe
            && !requiresToolCall
            && input["responseSchema"] == nil
        let primaryPayload = try LocalInferenceTransport.payload(input, serverModel: config.serverModel,
            maxTokens: config.maxTokens, temperature: temperature, topP: topP, topK: topK,
            backend: backend, stream: shouldStream)
        let started = ContinuousClock.now
        var recovered = false
        do {
            var json: [String: Any]
            var requestBytes: Int
            var ttftMs: Int?
            if shouldStream, let onTextDelta {
                let preview = LocalInferenceTransport.permitsLivePreview(input)
                let streamed = try await sendStreamingCompletion(
                    payload: primaryPayload, config: config, child: child, started: started,
                    onTextDelta: { text in if preview { onTextDelta(text) } })
                json = streamed.json
                requestBytes = streamed.requestBytes
                ttftMs = streamed.ttftMs
            } else {
                let single = try await sendCompletion(payload: primaryPayload, config: config, child: child)
                json = single.json
                requestBytes = single.requestBytes
            }
            let allowedTools = Set((input["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
            let output: String
            do {
                output = try LocalInferenceTransport.content(
                    json, hasTools: hasTools, requiresToolCall: requiresToolCall, allowedTools: allowedTools)
            } catch let emptyError as LocalInferenceTransport.EmptyResponseError {
                recovered = true
                (output, json, requestBytes) = try await runToolRecovery(
                    input: input, config: config, child: child, topP: topP, topK: topK,
                    backend: backend, preferredToolName: nil, requestBytes: requestBytes,
                    onTextDelta: onTextDelta, fallbackError: emptyError)
            } catch let recoveryError as LocalInferenceTransport.ToolRecoveryError {
                let preferred: String? = switch recoveryError {
                case .leakedToolMarkup(let name), .malformedToolArguments(let name): name
                case .missingRequiredToolCall, .disallowedToolCall: nil
                }
                recovered = true
                (output, json, requestBytes) = try await runToolRecovery(
                    input: input, config: config, child: child, topP: topP, topK: topK,
                    backend: backend, preferredToolName: preferred, requestBytes: requestBytes,
                    onTextDelta: onTextDelta, fallbackError: recoveryError)
            }
            if recovered { ttftMs = nil }
            recordMetrics(from: json, config: config, started: started, measuredTtftMs: ttftMs)
            var summary = inferenceSummary(config, started: started, outcome: "success")
            summary["promptTokens"] = PerformanceSummary.size((json["usage"] as? [String: Any])?["prompt_tokens"] as? Int)
            summary["outputTokens"] = PerformanceSummary.size(lastMetrics?.completionTokens)
            summary["cachedTokens"] = PerformanceSummary.size(lastMetrics?.cachedPromptTokens)
            summary["ttft"] = PerformanceSummary.firstToken(ttftMs, streaming: shouldStream && !recovered)
            summary["prefill"] = PerformanceSummary.milliseconds((json["timings"] as? [String: Any])?["prompt_ms"] as? Double)
            summary["decode"] = PerformanceSummary.milliseconds((json["timings"] as? [String: Any])?["predicted_ms"] as? Double)
            summary["recovery"] = recovered ? "yes" : "no"
            PerformanceTelemetry.shared.record(summary)
            #if DEBUG
            if AppSupport.isPiVerification {
                let trace = AppSupport.directory.appending(path: "model-turns.jsonl")
                let elapsed = started.duration(to: .now).components
                let record: [String: Any] = ["request": input, "response": json,
                    "verificationRun": AssistantVerification.runIdentifier,
                    "transportMilliseconds": Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15,
                    "requestBytes": requestBytes]
                var line = try JSONSerialization.data(withJSONObject: record, options: .sortedKeys)
                line.append(10)
                if !FileManager.default.fileExists(atPath: trace.path(percentEncoded: false)) { FileManager.default.createFile(atPath: trace.path(percentEncoded: false), contents: nil) }
                let file = try FileHandle(forWritingTo: trace)
                try file.seekToEnd(); try file.write(contentsOf: line); try file.close()
            }
            #endif
            return output
        } catch {
            var failure = inferenceSummary(config, started: started, outcome: Task.isCancelled ? "cancelled" : "failure")
            if error is MemoryUnavailable || stoppedForMemory { failure["recovery"] = "memoryStop" }
            else if recovered { failure["recovery"] = "failed" }
            PerformanceTelemetry.shared.record(failure)
            onTextDelta?("")
            try Task.checkCancellation()
            try requireCurrent(child)
            if let failure = error as? URLError, failure.code != .cancelled { ready = false }
            throw error
        }
    }

    private static let telemetryRuntime: String = {
        guard let root = Bundle.main.resourceURL,
              let stamp = try? String(contentsOf: root.appending(path: "MlxServe/.mlx-serve"), encoding: .utf8),
              stamp.split(separator: " ").first == "26.11.4" else { return "unknown" }
        return "26.11.4"
    }()

    private func inferenceSummary(_ config: Configuration, started: ContinuousClock.Instant, outcome: String) -> [String: String] {
        ["operation": "inference", "name": PerformanceSummary.model(config.modelId), "outcome": outcome,
         "duration": PerformanceSummary.milliseconds(PerformanceSummary.elapsed(started)),
         "engine": config.resolvedSubscriptionProvider?.engineLabel ?? (config.usesMlxServe ? "mlx-serve" : config.engine == "locals" ? "locals" : "mlx"),
         "thinking": ["off", "minimal", "low", "medium", "high"].contains(config.thinkingLevel) ? config.thinkingLevel : "other",
         "contextLimit": PerformanceSummary.size(config.contextWindow), "outputLimit": PerformanceSummary.size(config.maxTokens),
         "runtime": config.isSubscription ? "subscription-cli" : (config.usesMlxServe ? Self.telemetryRuntime : "unknown"),
         "quantization": config.isSubscription ? "cloud" : (PerformanceSummary.model(config.modelId) == "other" ? "unknown" : "4bit"),
         "adapter": config.loraAdapterDirectory == nil ? "no" : "yes"]
    }

    private func sendStreamingCompletion(
        payload: [String: Any],
        config: Configuration,
        child: Process,
        started: ContinuousClock.Instant,
        onTextDelta: @MainActor (String) -> Void
    ) async throws -> (json: [String: Any], requestBytes: Int, ttftMs: Int?) {
        try checkMemory(config)
        var request = workerRequest(config, "/v1/chat/completions")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let body = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
        request.httpBody = body
        let (bytes, response) = try await session.bytes(for: request)
        try Task.checkCancellation()
        try requireCurrent(child)
        try checkMemory(config)
        guard fromOwnWorker(response), let http = response as? HTTPURLResponse else {
            ready = false
            throw AssistantFailure(message: "Something other than Banana's own worker answered on its inference port.")
        }
        guard http.statusCode == 200 else {
            var rawError = Data()
            for try await byte in bytes {
                rawError.append(byte)
                if rawError.count >= 16_384 { break }
            }
            let errorJSON = (try? JSONSerialization.jsonObject(with: rawError) as? [String: Any])?["error"] as? [String: Any]
            throw AssistantFailure(message: "Local inference (\(http.statusCode)): \(errorJSON?["message"] as? String ?? "Request failed")")
        }
        var accumulator = LocalInferenceTransport.StreamAccumulator()
        var firstTokenAt: ContinuousClock.Instant?
        var lastPreviewAt: ContinuousClock.Instant?
        var didEmitPreview = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            try requireCurrent(child)
            let delta = try accumulator.ingest(sseLine: line)
            if firstTokenAt == nil && accumulator.hasContentOrTools {
                firstTokenAt = .now
            }
            if accumulator.hasToolCalls || LocalInferenceTransport.containsRawToolCallMarkup(accumulator.text) {
                if didEmitPreview {
                    didEmitPreview = false
                    onTextDelta("")
                }
                continue
            }
            if let delta, !delta.isEmpty {
                let now = ContinuousClock.now
                if lastPreviewAt == nil || lastPreviewAt!.duration(to: now) >= .milliseconds(33) {
                    lastPreviewAt = now
                    didEmitPreview = true
                    onTextDelta(accumulator.text)
                }
            }
        }
        try Task.checkCancellation()
        try requireCurrent(child)
        try checkMemory(config)
        let suppressPreview = accumulator.hasToolCalls || LocalInferenceTransport.containsRawToolCallMarkup(accumulator.text)
        if !suppressPreview && !accumulator.text.isEmpty {
            onTextDelta(accumulator.text)
        } else if didEmitPreview && suppressPreview {
            onTextDelta("")
        }
        let elapsedComponents = firstTokenAt.map { started.duration(to: $0).components }
        let ttftMs = elapsedComponents.map { Int($0.seconds * 1000) + Int($0.attoseconds / 1_000_000_000_000_000) }
        return (accumulator.buildResponse(), body.count, ttftMs)
    }

    private func runToolRecovery(
        input: [String: Any],
        config: Configuration,
        child: Process,
        topP: Double,
        topK: Int,
        backend: LocalInferenceTransport.Backend,
        preferredToolName: String?,
        requestBytes: Int,
        onTextDelta: (@MainActor (String) -> Void)?,
        fallbackError: Error
    ) async throws -> (output: String, json: [String: Any], requestBytes: Int) {
        onTextDelta?("")
        guard let recoveryPayload = try LocalInferenceTransport.toolRecoveryPayload(
            input,
            serverModel: config.serverModel,
            maxTokens: config.maxTokens,
            temperature: 0,
            topP: topP,
            topK: topK,
            backend: backend,
            preferredToolName: preferredToolName
        ) else {
            throw fallbackError
        }
        let recovery = try await sendCompletion(payload: recoveryPayload, config: config, child: child)
        let output = try LocalInferenceTransport.recoveredContent(recovery.json, request: input)
        return (output, recovery.json, requestBytes + recovery.requestBytes)
    }

    private func recordMetrics(from json: [String: Any], config: Configuration, started: ContinuousClock.Instant, measuredTtftMs: Int?) {
        let elapsed = started.duration(to: .now).components
        let totalMs = max(1, Int(elapsed.seconds * 1000) + Int(elapsed.attoseconds / 1_000_000_000_000_000))
        let timings = json["timings"] as? [String: Any]
        let usage = json["usage"] as? [String: Any]
        let completionTokens = (usage?["completion_tokens"] as? NSNumber)?.intValue
        let cachedTokens = ((usage?["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? NSNumber)?.intValue
            ?? (timings?["cached_n"] as? NSNumber)?.intValue
        let decodeTPS = PerformanceSummary.decodeRate(reported: (timings?["predicted_per_second"] as? NSNumber)?.doubleValue,
                                                      completionTokens: completionTokens, totalMs: totalMs, firstTokenMs: measuredTtftMs)
        lastMetrics = InferenceMetrics(
            ttftMs: measuredTtftMs,
            decodeTokensPerSecond: decodeTPS,
            totalMs: totalMs,
            completionTokens: completionTokens,
            cachedPromptTokens: cachedTokens,
            modelName: config.name,
            engineLabel: config.usesMlxServe ? "mlx-serve" : "Python MLX"
        )
    }

    private func sendCompletion(payload: [String: Any], config: Configuration, child: Process) async throws -> (json: [String: Any], requestBytes: Int) {
        try checkMemory(config)
        var request = workerRequest(config, "/v1/chat/completions")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
        request.httpBody = body
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        try requireCurrent(child)
        try checkMemory(config)
        guard fromOwnWorker(response) else {
            ready = false
            throw AssistantFailure(message: "Something other than Banana's own worker answered on its inference port.")
        }
        guard let http = response as? HTTPURLResponse,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AssistantFailure(message: "Invalid response from the local inference worker.")
        }
        guard http.statusCode == 200 else {
            let error = json["error"] as? [String: Any]
            throw AssistantFailure(message: "Local inference (\(http.statusCode)): \(error?["message"] as? String ?? "Request failed")")
        }
        return (json, body.count)
    }

    private func requireCurrent(_ child: Process) throws {
        if stoppedForMemory { throw MemoryUnavailable(detail: lastMemoryStopDetail) }
        guard process === child, child.isRunning, !stopping else {
            throw AssistantFailure(message: "The local inference worker stopped. Try again.")
        }
    }

    func stop() { stop(immediate: false) }

    func clearConfiguration() {
        pendingAdapterReload = false
        stop(immediate: true)
        configuration = nil
        measuredWeights = nil
        stoppedForMemory = false
        lastMemoryStopDetail = nil
        retryAfter = nil
        lastLoggedDenial = nil
        lastLoggedWarningAt = nil
        publishStatusSnapshot()
    }

    private func stop(immediate: Bool) {
        stopGeneration &+= 1
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        startInFlight?.cancel()
        startInFlight = nil
        let waiters = startWaiters
        startWaiters.removeAll()
        let stopError: Error = stoppedForMemory ? MemoryUnavailable(detail: lastMemoryStopDetail) : CancellationError()
        for waiter in waiters { waiter.resume(with: .failure(stopError)) }
        pressureEvents?.cancel()
        pressureEvents = nil
        memoryCheck?.cancel()
        memoryCheck = nil
        ready = false
        if immediate {
            MacSubscriptionInference.shared.stopAll()
        }
        guard let child = process, child.isRunning else { return }
        stopping = true
        if immediate {
            kill(child.processIdentifier, SIGKILL)
        } else {
            child.terminate()
            Task { [weak self, weak child] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, let child, self.process === child, self.stopping, child.isRunning else { return }
                kill(child.processIdentifier, SIGKILL)
            }
        }
    }
    #if DEBUG
    func setConfigurationForVerification(_ config: Configuration?) {
        clearConfiguration()
        configuration = config
    }

    func activeRequestCount() async throws -> Int {
        if let config = configuration ?? resolvedConfiguration(), config.isSubscription {
            return MacSubscriptionInference.shared.activeRequestCount
        }
        guard let config = configuration else { return 0 }
        let (data, response) = try await session.data(for: workerRequest(config, "/stats"))
        guard fromOwnWorker(response) else { throw AssistantFailure(message: "Cannot inspect the local inference worker.") }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any], let active = json["active"] as? [Any] else {
            throw AssistantFailure(message: "Cannot inspect the local inference worker.")
        }
        return active.count
    }
    #endif
    static let serverPIDFile = directory.appending(path: "mlx-serve.pid")
    private static func stopOrphanedServer(_ config: Configuration) async {
        guard let server = config.server,
              let text = try? String(contentsOf: serverPIDFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { return }
        try? FileManager.default.removeItem(at: serverPIDFile)
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard URL(filePath: path).resolvingSymlinksInPath().path(percentEncoded: false) == URL(filePath: server).resolvingSymlinksInPath().path(percentEncoded: false) else { return }
        kill(pid, SIGKILL)
        for _ in 0..<40 where kill(pid, 0) == 0 { try? await Task.sleep(for: .milliseconds(50)) }
    }
    private func endpoint(_ config: Configuration, _ path: String) -> URL { URL(string: "http://127.0.0.1:\(config.port)\(path)")! }
    private func portAnswers(_ config: Configuration) async -> Bool {
        var request = URLRequest(url: endpoint(config, "/v1/models")); request.timeoutInterval = 2
        return (try? await session.data(for: request)) != nil
    }
    private func models(_ config: Configuration) async throws -> [String] {
        var request = workerRequest(config, "/v1/models"); request.timeoutInterval = 2
        let (data, response) = try await session.data(for: request)
        guard fromOwnWorker(response), (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any], let models = json["data"] as? [[String: Any]] else {
            throw AssistantFailure(message: "The local inference worker is not ready.")
        }
        return models.compactMap { $0["id"] as? String }
    }
}
#endif

#endif

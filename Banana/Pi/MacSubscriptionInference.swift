#if BANANA_AI && os(macOS)
import Foundation
import os

@MainActor
final class MacSubscriptionInference: ObservableObject {
    enum Availability: Equatable, Sendable {
        case available(executablePath: String)
        case missingCLI
        case sandboxed

        var isAvailable: Bool {
            if case .available = self { return true }
            return false
        }

        var executablePath: String? {
            if case .available(let path) = self { return path }
            return nil
        }
    }

    struct ConnectionCheckResult: Equatable, Sendable {
        let provider: SubscriptionCLIProvider
        let succeeded: Bool
        let message: String
        let durationMs: Int?
    }

    struct GenerationOutcome: Sendable {
        let output: String
        let durationMs: Int
        let ttftMs: Int?
        let inputTokens: Int?
        let outputTokens: Int?
        let cachedTokens: Int?
    }

    static let shared = MacSubscriptionInference()
    static let didChangeConfiguration = Notification.Name("BananaSubscriptionCLIConfigurationDidChange")

    @Published private(set) var availabilityByProvider: [SubscriptionCLIProvider: Availability] = [:]
    @Published private(set) var resolvedDefaultByProvider: [SubscriptionCLIProvider: SubscriptionResolvedModel] = [:]

    private let defaults: UserDefaults
    private var activeProcesses: [UUID: Process] = [:]
    private var agyRefreshTask: Task<Void, Never>?
    private var lastAgyCatalogRefresh: ContinuousClock.Instant?
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.boris.banana",
        category: "MacSubscriptionInference"
    )
    nonisolated private static let requestTimeout: Duration = .seconds(180)
    nonisolated private static let testTimeout: Duration = .seconds(45)
    nonisolated private static let agyCatalogTimeout: Duration = .seconds(12)
    private static let agyCatalogTTL: Duration = .seconds(600)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var initialAvailability: [SubscriptionCLIProvider: Availability] = [:]
        for provider in SubscriptionCLIProvider.allCases {
            initialAvailability[provider] = Self.probeAvailability(for: provider)
        }
        self.availabilityByProvider = initialAvailability
        self.resolvedDefaultByProvider = [
            .claude: SubscriptionModelCatalog.claudeDefault(),
            .codex: SubscriptionModelCatalog.codexFallbackDefault(),
            .agy: SubscriptionModelCatalog.agyFallbackDefault(),
        ]
        refreshCatalog(force: false)
    }

    var activeRequestCount: Int { activeProcesses.count }
    var isGeneratingOrBusy: Bool { !activeProcesses.isEmpty }

    nonisolated static var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    func refreshAvailability() {
        Task { [weak self] in
            let updated = await Task.detached(priority: .utility) {
                var probed: [SubscriptionCLIProvider: Availability] = [:]
                for provider in SubscriptionCLIProvider.allCases {
                    probed[provider] = Self.probeAvailability(for: provider)
                }
                return probed
            }.value
            guard let self else { return }
            if updated != self.availabilityByProvider {
                self.availabilityByProvider = updated
            }
            self.refreshCatalog(force: false)
        }
    }

    func refreshCatalog(force: Bool = false) {
        let claudeDefault = SubscriptionModelCatalog.claudeDefault()
        if resolvedDefaultByProvider[.claude] != claudeDefault {
            resolvedDefaultByProvider[.claude] = claudeDefault
        }
        if resolvedDefaultByProvider[.codex] == nil {
            resolvedDefaultByProvider[.codex] = SubscriptionModelCatalog.codexFallbackDefault()
        }
        if resolvedDefaultByProvider[.agy] == nil {
            resolvedDefaultByProvider[.agy] = SubscriptionModelCatalog.agyFallbackDefault()
        }
        Task { [weak self] in
            let codexDefault = await Task.detached(priority: .utility) {
                Self.loadCodexCachedDefault() ?? SubscriptionModelCatalog.codexFallbackDefault()
            }.value
            guard let self else { return }
            if self.resolvedDefaultByProvider[.codex] != codexDefault {
                self.resolvedDefaultByProvider[.codex] = codexDefault
            }
        }
        if case .available(let agyPath) = availability(for: .agy) {
            let needsRefresh = force
                || lastAgyCatalogRefresh == nil
                || lastAgyCatalogRefresh.map({ $0.duration(to: .now) >= Self.agyCatalogTTL }) == true
            if needsRefresh, agyRefreshTask == nil {
                agyRefreshTask = Task { [weak self] in
                    let discovered = await Self.probeAgyCatalog(executablePath: agyPath)
                    guard let self else { return }
                    self.agyRefreshTask = nil
                    self.lastAgyCatalogRefresh = .now
                    if let discovered, self.resolvedDefaultByProvider[.agy] != discovered {
                        self.resolvedDefaultByProvider[.agy] = discovered
                    }
                }
            }
        }
    }

    func availability(for provider: SubscriptionCLIProvider) -> Availability {
        availabilityByProvider[provider] ?? .missingCLI
    }

    func effort(for provider: SubscriptionCLIProvider) -> SubscriptionEffortLevel {
        SubscriptionCLIProvider.effort(for: provider, defaults: defaults)
    }

    func setEffort(_ level: SubscriptionEffortLevel, for provider: SubscriptionCLIProvider) {
        guard level != effort(for: provider) else { return }
        SubscriptionCLIProvider.setEffort(level, for: provider, defaults: defaults)
        objectWillChange.send()
        NotificationCenter.default.post(name: Self.didChangeConfiguration, object: self)
    }

    func modelOverride(for provider: SubscriptionCLIProvider) -> String {
        SubscriptionCLIProvider.modelOverride(for: provider, defaults: defaults) ?? ""
    }

    func setModelOverride(_ value: String, for provider: SubscriptionCLIProvider) {
        let current = modelOverride(for: provider)
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized != current else { return }
        SubscriptionCLIProvider.setModelOverride(normalized, for: provider, defaults: defaults)
        objectWillChange.send()
        NotificationCenter.default.post(name: Self.didChangeConfiguration, object: self)
    }

    func resolvedModel(for provider: SubscriptionCLIProvider) -> SubscriptionResolvedModel {
        let override = modelOverride(for: provider)
        let automatic = resolvedDefault(for: provider)
        if !override.isEmpty {
            return SubscriptionResolvedModel(
                modelId: override,
                displayName: override,
                supportedEfforts: []
            )
        }
        return automatic
    }

    private func resolvedDefault(for provider: SubscriptionCLIProvider) -> SubscriptionResolvedModel {
        switch provider {
        case .claude:
            return resolvedDefaultByProvider[.claude] ?? SubscriptionModelCatalog.claudeDefault()
        case .codex:
            return resolvedDefaultByProvider[.codex] ?? SubscriptionModelCatalog.codexFallbackDefault()
        case .agy:
            return resolvedDefaultByProvider[.agy] ?? SubscriptionModelCatalog.agyFallbackDefault()
        }
    }

    func statusLine(for provider: SubscriptionCLIProvider) -> String {
        switch availability(for: provider) {
        case .available:
            let model = resolvedModel(for: provider)
            return "\(provider.title) · \(model.displayName)"
        case .missingCLI:
            return "\(provider.executableName) CLI not found"
        case .sandboxed:
            return "Requires direct Mac build"
        }
    }

    func stopAll() {
        let running = Array(activeProcesses.values)
        activeProcesses.removeAll()
        for proc in running {
            Self.terminateProcess(proc)
        }
    }

    func testConnection(for provider: SubscriptionCLIProvider) async -> ConnectionCheckResult {
        refreshAvailability()
        if provider == .agy, case .available(let agyPath) = availability(for: .agy) {
            if let discovered = await Self.probeAgyCatalog(executablePath: agyPath) {
                if resolvedDefaultByProvider[.agy] != discovered {
                    resolvedDefaultByProvider[.agy] = discovered
                }
                lastAgyCatalogRefresh = .now
            }
        }
        let started = ContinuousClock.now
        let request: [String: Any] = [
            "instructions": "You are verifying connectivity. Respond concisely.",
            "tools": [[String: Any]](),
            "messages": [["role": "user", "text": "Reply with OK."]],
            "reasoning": effort(for: provider).rawValue,
            "maxTokens": 64,
        ]
        do {
            let outcome = try await generate(
                input: request,
                provider: provider,
                timeout: Self.testTimeout,
                allowRetry: false
            )
            let elapsed = Self.elapsedMilliseconds(since: started)
            let modelLabel = resolvedModel(for: provider).displayName
            return ConnectionCheckResult(
                provider: provider,
                succeeded: true,
                message: "Connected to \(provider.title) · \(modelLabel) (\(outcome.durationMs > 0 ? outcome.durationMs : elapsed) ms)",
                durationMs: outcome.durationMs > 0 ? outcome.durationMs : elapsed
            )
        } catch {
            return ConnectionCheckResult(
                provider: provider,
                succeeded: false,
                message: AssistantFailure.message(for: error),
                durationMs: nil
            )
        }
    }

    func generate(
        input: [String: Any],
        provider: SubscriptionCLIProvider,
        onTextDelta: (@MainActor (String) -> Void)? = nil,
        onStatus: (@MainActor (String) -> Void)? = nil,
        mcpToolExecutor: BananaLocalMCPServer.ToolExecutor? = nil,
        timeout: Duration = MacSubscriptionInference.requestTimeout,
        allowRetry: Bool = true
    ) async throws -> GenerationOutcome {
        let availability = await Task.detached(priority: .userInitiated) {
            Self.probeAvailability(for: provider)
        }.value
        if availabilityByProvider[provider] != availability {
            availabilityByProvider[provider] = availability
        }
        guard case .available(let executablePath) = availability else {
            switch availability {
            case .sandboxed:
                throw SubscriptionCLIProvider.ProtocolFailure(
                    kind: .sandboxed,
                    message: "\(provider.title) requires the direct Mac build of Banana."
                )
            case .missingCLI:
                throw SubscriptionCLIProvider.ProtocolFailure(
                    kind: .cliNotInstalled,
                    message: "Install the \(provider.executableName) CLI and sign in (`\(provider.loginCommand)`) to use \(provider.title) in Banana."
                )
            case .available:
                fatalError("Unreachable")
            }
        }

        if provider == .codex {
            if let live = await Task.detached(priority: .utility) { Self.loadCodexCachedDefault() }.value,
               resolvedDefaultByProvider[.codex] != live {
                resolvedDefaultByProvider[.codex] = live
            }
        } else if provider == .agy, lastAgyCatalogRefresh == nil {
            if let discovered = await Self.probeAgyCatalog(executablePath: executablePath),
               resolvedDefaultByProvider[.agy] != discovered {
                resolvedDefaultByProvider[.agy] = discovered
                lastAgyCatalogRefresh = .now
            }
        }

        var mcpServer: BananaLocalMCPServer?
        var mcpEndpoint: BananaLocalMCPServer.Endpoint?
        var mcpToolNames: Set<String> = []
        let mcpObserver = MCPObservationCollector()
        if let mcpToolExecutor,
           (provider == .claude || provider == .codex),
           input["responseSchema"] == nil,
           (input["toolChoice"] as? String) != "required",
           let rawTools = input["tools"] as? [[String: Any]] {
            let mcpDefinitions = Self.buildMCPToolDefinitions(from: rawTools)
            if !mcpDefinitions.isEmpty {
                let rawMessages = input["messages"] as? [[String: Any]] ?? []
                let latestUserRaw = rawMessages.last(where: { ($0["role"] as? String) == "user" })?["text"] as? String ?? ""
                let latestUserTyped = AssistantDailyQuery.WebFetch.stripInjectedUserContext(latestUserRaw)
                let initialContextTexts: [String] = rawMessages.compactMap { msg in
                    guard let role = msg["role"] as? String else { return nil }
                    if role == "user", let text = msg["text"] as? String { return text }
                    if role == "toolResult", (msg["isError"] as? Bool) != true, let text = msg["text"] as? String { return text }
                    return nil
                }
                let mcpFetchState = OSAllocatedUnfairLock(initialState: (count: 0, contextTexts: initialContextTexts))
                do {
                    let server = try BananaLocalMCPServer(tools: mcpDefinitions) { name, arguments in
                        if name == "fetch_url" {
                            guard let rawURL = arguments["url"] as? String else {
                                throw AssistantFailure(message: "Provide an https:// web address to read.")
                            }
                            let snapshot = mcpFetchState.withLock { state -> (allowed: Bool, texts: [String]) in
                                guard state.count < AssistantDailyQuery.WebFetch.maxFetchesPerTurn else {
                                    return (false, [])
                                }
                                return (true, state.contextTexts)
                            }
                            guard snapshot.allowed else {
                                throw AssistantFailure(message: "Reached the per-turn webpage fetch limit. Answer using the pages already read.")
                            }
                            _ = try AssistantDailyQuery.WebFetch.validateContextURL(
                                rawURL,
                                userInstruction: latestUserTyped,
                                contextTexts: snapshot.texts
                            )
                            mcpFetchState.withLock { $0.count += 1 }
                        }
                        await MainActor.run {
                            onStatus?(Self.mcpStatusLabel(for: name))
                        }
                        let result = try await mcpToolExecutor(name, arguments)
                        mcpFetchState.withLock { $0.contextTexts.append(result) }
                        mcpObserver.record(toolName: name, resultJSON: result)
                        await MainActor.run {
                            onStatus?("Thinking with \(provider.title)…")
                        }
                        return result
                    }
                    mcpEndpoint = try await server.start()
                    mcpServer = server
                    mcpToolNames = Set(mcpDefinitions.map(\.name))
                } catch {
                    mcpServer = nil
                    mcpEndpoint = nil
                    mcpToolNames = []
                }
            }
        }
        defer { mcpServer?.stop() }

        let invocation = try SubscriptionCLIProvider.prepareInvocation(from: input, mcpToolNames: mcpToolNames)
        let resolved = resolvedModel(for: provider)
        let configuredEffort = effort(for: provider)
        let started = ContinuousClock.now
        onStatus?("Thinking with \(provider.title)…")
        defer { onStatus?("") }

        do {
            return try await runOnce(
                provider: provider,
                executablePath: executablePath,
                invocation: invocation,
                prompt: invocation.prompt,
                resolvedModel: resolved,
                effort: configuredEffort,
                mcpEndpoint: mcpEndpoint,
                mcpObserver: mcpObserver,
                timeout: timeout,
                started: started,
                onTextDelta: onTextDelta,
                permitsPreview: LocalInferenceTransport.permitsLivePreview(input)
            )
        } catch let failure as SubscriptionCLIProvider.ProtocolFailure where allowRetry && failure.isRetryableOutputFailure {
            let correctivePrompt = invocation.prompt + "\n\nYour previous response did not satisfy the required schema (\(failure.message)). Return ONLY a single valid JSON object matching the schema."
            return try await runOnce(
                provider: provider,
                executablePath: executablePath,
                invocation: invocation,
                prompt: correctivePrompt,
                resolvedModel: resolved,
                effort: configuredEffort,
                mcpEndpoint: mcpEndpoint,
                mcpObserver: mcpObserver,
                timeout: timeout,
                started: started,
                onTextDelta: onTextDelta,
                permitsPreview: LocalInferenceTransport.permitsLivePreview(input)
            )
        }
    }

    private func runOnce(
        provider: SubscriptionCLIProvider,
        executablePath: String,
        invocation: SubscriptionCLIProvider.PreparedInvocation,
        prompt: String,
        resolvedModel: SubscriptionResolvedModel,
        effort: SubscriptionEffortLevel,
        mcpEndpoint: BananaLocalMCPServer.Endpoint?,
        mcpObserver: MCPObservationCollector,
        timeout: Duration,
        started: ContinuousClock.Instant,
        onTextDelta: (@MainActor (String) -> Void)?,
        permitsPreview: Bool
    ) async throws -> GenerationOutcome {
        let workspaceDir = try Self.ensureScratchDirectory(named: "Workspace")
        let schemasDir = try Self.ensureScratchDirectory(named: "Schemas")
        let schemaURL = schemasDir.appending(path: "\(UUID().uuidString).json")
        try Data(invocation.schemaJSON.utf8).write(to: schemaURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: schemaURL.path(percentEncoded: false))
        defer { try? FileManager.default.removeItem(at: schemaURL) }

        var mcpConfigURL: URL?
        if provider == .claude, let mcpEndpoint {
            let configObj: [String: Any] = [
                "mcpServers": [
                    "banana": [
                        "type": "http",
                        "url": mcpEndpoint.url.absoluteString,
                        "headers": [
                            "Authorization": "Bearer \(mcpEndpoint.bearerToken)",
                        ],
                    ],
                ],
            ]
            let configData = try JSONSerialization.data(withJSONObject: configObj)
            let url = schemasDir.appending(path: "mcp-\(UUID().uuidString).json")
            try configData.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
            mcpConfigURL = url
        }
        defer {
            if let mcpConfigURL {
                try? FileManager.default.removeItem(at: mcpConfigURL)
            }
        }

        let arguments = provider.cliArguments(
            schemaJSON: invocation.schemaJSON,
            schemaFilePath: schemaURL.path(percentEncoded: false),
            workingDirectory: workspaceDir.path(percentEncoded: false),
            model: resolvedModel.modelId,
            effort: effort,
            supportedEfforts: resolvedModel.supportedEfforts,
            mcpConfigFilePath: mcpConfigURL?.path(percentEncoded: false),
            mcpEndpointURL: provider == .codex ? mcpEndpoint?.url.absoluteString : nil,
            mcpBearerToken: provider == .codex ? mcpEndpoint?.bearerToken : nil
        )
        let stdinData = try provider.stdinPayload(prompt: prompt)
        var env = Self.subprocessEnvironment(forExecutablePath: executablePath)
        for (key, value) in provider.extraEnvironment(
            for: effort,
            mcpBearerToken: provider == .codex ? mcpEndpoint?.bearerToken : nil
        ) {
            env[key] = value
        }
        let execution = try await executeProcess(
            provider: provider,
            executablePath: executablePath,
            arguments: arguments,
            workingDirectory: workspaceDir,
            environment: env,
            stdinData: stdinData,
            timeout: timeout
        )
        let parsed = try provider.parseOutput(
            stdout: execution.stdout,
            stderr: execution.stderr,
            exitCode: execution.exitCode
        )
        let rawOutput = try provider.decodeBananaResponse(from: parsed, invocation: invocation)
        let output = MCPObservationCollector.attachingMCPObservations(rawOutput, snapshot: mcpObserver.snapshot())
        if permitsPreview, let onTextDelta,
           let decoded = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
           let blocks = decoded["content"] as? [[String: Any]],
           !blocks.contains(where: { ($0["type"] as? String) == "toolCall" }),
           let text = blocks.compactMap({ $0["type"] as? String == "text" ? $0["text"] as? String : nil }).first,
           !text.isEmpty {
            onTextDelta(text)
        }
        let wallMs = Self.elapsedMilliseconds(since: started)
        return GenerationOutcome(
            output: output,
            durationMs: parsed.durationMs ?? wallMs,
            ttftMs: parsed.ttftMs,
            inputTokens: parsed.inputTokens,
            outputTokens: parsed.outputTokens,
            cachedTokens: parsed.cachedTokens
        )
    }

    private struct ProcessOutput: Sendable {
        let stdout: String
        let stderr: String
        let exitCode: Int32
    }

    private struct StdoutScanState: Sendable {
        var data = Data()
        var scannedOffset = 0
        var sawTerminalEvent = false
    }

    private func executeProcess(
        provider: SubscriptionCLIProvider,
        executablePath: String,
        arguments: [String],
        workingDirectory: URL,
        environment: [String: String],
        stdinData: Data,
        timeout: Duration
    ) async throws -> ProcessOutput {
        try Task.checkCancellation()
        let processID = UUID()
        let proc = Process()
        proc.executableURL = URL(filePath: executablePath)
        proc.arguments = arguments
        proc.currentDirectoryURL = workingDirectory
        proc.environment = environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let stdoutState = OSAllocatedUnfairLock(initialState: StdoutScanState())
        let stderrBuffer = OSAllocatedUnfairLock(initialState: Data())

        let timedOut = OSAllocatedUnfairLock(initialState: false)
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let resumed = OSAllocatedUnfairLock(initialState: false)
        let earlyGraceTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let finish: @Sendable (Result<ProcessOutput, Error>) -> Void = { [weak self] result in
                    let shouldResume = resumed.withLock { flag -> Bool in
                        guard !flag else { return false }
                        flag = true
                        return true
                    }
                    guard shouldResume else { return }
                    earlyGraceTask.withLock { task in
                        task?.cancel()
                        task = nil
                    }
                    Task { @MainActor in
                        self?.activeProcesses.removeValue(forKey: processID)
                    }
                    continuation.resume(with: result)
                }

                let timeoutTask = Task.detached {
                    do { try await Task.sleep(for: timeout) } catch { return }
                    timedOut.withLock { $0 = true }
                    Self.terminateProcess(proc)
                }

                let triggerEarlyCompletion: @Sendable () -> Void = {
                    let task = Task.detached {
                        do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                        if cancelled.withLock({ $0 }) || timedOut.withLock({ $0 }) { return }
                        timeoutTask.cancel()
                        stdoutPipe.fileHandleForReading.readabilityHandler = nil
                        stderrPipe.fileHandleForReading.readabilityHandler = nil
                        let stdoutText = stdoutState.withLock { String(decoding: $0.data, as: UTF8.self) }
                        let stderrText = stderrBuffer.withLock { String(decoding: $0, as: UTF8.self) }
                        finish(.success(ProcessOutput(stdout: stdoutText, stderr: stderrText, exitCode: 0)))
                        if proc.isRunning {
                            Self.terminateProcess(proc)
                        }
                    }
                    earlyGraceTask.withLock { existing in
                        if existing == nil { existing = task } else { task.cancel() }
                    }
                }

                stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                        return
                    }
                    let newlyTerminal = stdoutState.withLock { state -> Bool in
                        state.data.append(chunk)
                        guard !state.sawTerminalEvent else { return false }
                        while let newlineIndex = state.data[state.scannedOffset...].firstIndex(of: 0x0A) {
                            let lineData = state.data[state.scannedOffset..<newlineIndex]
                            state.scannedOffset = newlineIndex + 1
                            let line = String(decoding: lineData, as: UTF8.self)
                            if provider.isTerminalEventLine(line) {
                                state.sawTerminalEvent = true
                                return true
                            }
                        }
                        return false
                    }
                    if newlyTerminal {
                        triggerEarlyCompletion()
                    }
                }
                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                    } else {
                        stderrBuffer.withLock { $0.append(chunk) }
                    }
                }

                proc.terminationHandler = { finishedProcess in
                    timeoutTask.cancel()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    let tailOut = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
                    let tailErr = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
                    let stdoutText = stdoutState.withLock { state -> String in
                        if !tailOut.isEmpty { state.data.append(tailOut) }
                        return String(decoding: state.data, as: UTF8.self)
                    }
                    let stderrText = stderrBuffer.withLock { data -> String in
                        if !tailErr.isEmpty { data.append(tailErr) }
                        return String(decoding: data, as: UTF8.self)
                    }
                    if cancelled.withLock({ $0 }) {
                        finish(.failure(CancellationError()))
                        return
                    }
                    if timedOut.withLock({ $0 }) {
                        finish(.failure(SubscriptionCLIProvider.ProtocolFailure(
                            kind: .executionFailed,
                            message: "The subscription CLI timed out before finishing its reply."
                        )))
                        return
                    }
                    finish(.success(ProcessOutput(
                        stdout: stdoutText,
                        stderr: stderrText,
                        exitCode: finishedProcess.terminationStatus
                    )))
                }

                do {
                    try proc.run()
                    activeProcesses[processID] = proc
                } catch {
                    timeoutTask.cancel()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    try? stdinPipe.fileHandleForWriting.close()
                    finish(.failure(SubscriptionCLIProvider.ProtocolFailure(
                        kind: .executionFailed,
                        message: "Couldn’t launch \(URL(filePath: executablePath).lastPathComponent): \(error.localizedDescription)"
                    )))
                    return
                }

                DispatchQueue.global(qos: .userInitiated).async {
                    try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
                    try? stdinPipe.fileHandleForWriting.close()
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            Self.terminateProcess(proc)
        }
    }

    nonisolated static func loadCodexCachedDefault() -> SubscriptionResolvedModel? {
        let fm = FileManager.default
        let codexHome: URL
        if let configured = ProcessInfo.processInfo.environment["CODEX_HOME"], !configured.isEmpty {
            codexHome = URL(filePath: configured, directoryHint: .isDirectory)
        } else {
            codexHome = fm.homeDirectoryForCurrentUser.appending(path: ".codex", directoryHint: .isDirectory)
        }
        let primary = codexHome.appending(path: "models_cache.json")
        if let data = try? Data(contentsOf: primary),
           let resolved = SubscriptionModelCatalog.resolveCodexDefault(from: data) {
            return resolved
        }
        guard let entries = try? fm.contentsOfDirectory(at: codexHome, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return nil
        }
        let caches = entries
            .filter { $0.lastPathComponent.hasPrefix("models_cache") && $0.pathExtension == "json" }
            .sorted { lhs, rhs in
                let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lDate > rDate
            }
        for url in caches {
            if let data = try? Data(contentsOf: url),
               let resolved = SubscriptionModelCatalog.resolveCodexDefault(from: data) {
                return resolved
            }
        }
        return nil
    }

    nonisolated private static func probeAgyCatalog(executablePath: String) async -> SubscriptionResolvedModel? {
        await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(filePath: executablePath)
            proc.arguments = ["models"]
            proc.environment = subprocessEnvironment(forExecutablePath: executablePath)
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            proc.standardOutput = stdoutPipe
            proc.standardError = stderrPipe
            let stdoutBuffer = OSAllocatedUnfairLock(initialState: Data())
            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    stdoutBuffer.withLock { $0.append(chunk) }
                }
            }
            do {
                try proc.run()
            } catch {
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                return nil
            }
            let deadline = ContinuousClock.now.advanced(by: agyCatalogTimeout)
            while proc.isRunning && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if proc.isRunning {
                terminateProcess(proc)
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                return nil
            }
            proc.waitUntilExit()
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            let tail = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
            let text = stdoutBuffer.withLock { data -> String in
                if !tail.isEmpty { data.append(tail) }
                return String(decoding: data, as: UTF8.self)
            }
            guard proc.terminationStatus == 0 else { return nil }
            return SubscriptionModelCatalog.resolveAgyDefault(from: text)
        }.value
    }

    private static func buildMCPToolDefinitions(from rawTools: [[String: Any]]) -> [BananaLocalMCPServer.ToolDefinition] {
        var defs: [BananaLocalMCPServer.ToolDefinition] = []
        for tool in rawTools {
            guard let name = tool["name"] as? String,
                  BananaLocalMCPServer.allowedMCPToolNames.contains(name),
                  let description = tool["description"] as? String,
                  let params = tool["parameters"] as? [String: Any],
                  let schemaData = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]) else {
                continue
            }
            defs.append(BananaLocalMCPServer.ToolDefinition(
                name: name,
                description: description,
                inputSchemaJSON: schemaData
            ))
        }
        return defs
    }

    nonisolated private static func mcpStatusLabel(for toolName: String) -> String {
        switch toolName {
        case "read_mail_thread": return "Reading email…"
        case "read_mail_inbox": return "Checking inbox…"
        case "read_mail_attachments": return "Reading email attachments…"
        case "read_whatsapp_chats": return "Checking WhatsApp…"
        case "read_whatsapp_messages": return "Reading WhatsApp chat…"
        case "read_taken": return "Checking Taken…"
        case "read_alarms": return "Checking alarms…"
        case "read_travel": return "Checking flights & travel…"
        case "read_morning_briefing": return "Preparing briefing…"
        case "control_podcast": return "Updating podcast playback…"
        case "save_personal_preference": return "Saving your preference…"
        case "fetch_url": return "Reading webpage…"
        case "run_sandbox": return "Analyzing file…"
        case "list_calendar_events", "day_plan": return "Checking your calendar…"
        case "find_free_time", "check_calendar_interval": return "Checking availability…"
        case "search_contacts": return "Looking up contacts…"
        case "read_booking_link": return "Checking booking link…"
        case "read_personal_context": return "Checking your preferences…"
        case "list_tasks": return "Checking reminders…"
        case "list_notes", "read_note": return "Reading notes…"
        case "read_workouts": return "Checking workouts…"
        case "read_sleep_health": return "Checking sleep & health…"
        case "read_routines": return "Checking routines…"
        case "read_weather": return "Checking weather…"
        case "read_podcasts", "read_podcast_transcript": return "Checking podcasts…"
        case "read_nutrients": return "Checking nutrition…"
        default: return "Working…"
        }
    }

    nonisolated static func probeAvailability(for provider: SubscriptionCLIProvider) -> Availability {
        if isSandboxed { return .sandboxed }
        if let path = locateExecutable(for: provider) {
            return .available(executablePath: path)
        }
        return .missingCLI
    }

    nonisolated static func locateExecutable(for provider: SubscriptionCLIProvider) -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let name = provider.executableName
        var candidates: [String] = [
            "\(home)/.local/bin/\(name)",
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "\(home)/.bun/bin/\(name)",
            "\(home)/.npm-global/bin/\(name)",
            "\(home)/.volta/bin/\(name)",
            "\(home)/.asdf/shims/\(name)",
            "\(home)/.mise/shims/\(name)",
        ]
        switch provider {
        case .claude:
            candidates.insert("\(home)/.claude/local/\(name)", at: 1)
        case .codex:
            candidates.append("/Applications/Codex.app/Contents/Resources/\(name)")
        case .agy:
            candidates.append("/Applications/Antigravity.app/Contents/Resources/app/bin/\(name)")
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for entry in pathEnv.split(separator: ":") {
                let dir = String(entry)
                if !dir.isEmpty {
                    candidates.append("\(dir)/\(name)")
                }
            }
        }
        var seen = Set<String>()
        for candidate in candidates {
            guard seen.insert(candidate).inserted else { continue }
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    nonisolated private static func subprocessEnvironment(forExecutablePath executablePath: String) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let strippedKeys = [
            "CLAUDECODE",
            "CLAUDE_CODE_ENTRYPOINT",
            "CLAUDE_CODE_SSE_PORT",
            "CLAUDE_CODE_SESSION_ID",
        ]
        for key in strippedKeys {
            env.removeValue(forKey: key)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let parentDir = URL(filePath: executablePath).deletingLastPathComponent().path(percentEncoded: false)
        let existingPath = env["PATH"] ?? ""
        let requiredDirs = [
            parentDir,
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]
        var pathParts: [String] = []
        var seen = Set<String>()
        for dir in requiredDirs + existingPath.split(separator: ":").map(String.init) {
            guard !dir.isEmpty, seen.insert(dir).inserted else { continue }
            pathParts.append(dir)
        }
        env["PATH"] = pathParts.joined(separator: ":")
        env["HOME"] = env["HOME"] ?? home
        env["TMPDIR"] = env["TMPDIR"] ?? NSTemporaryDirectory()
        return env
    }

    nonisolated private static func ensureScratchDirectory(named component: String) throws -> URL {
        let dir = AppSupport.directory.appending(path: "SubscriptionCLI/\(component)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path(percentEncoded: false))
        return dir
    }

    nonisolated private static func terminateProcess(_ proc: Process) {
        guard proc.isRunning else { return }
        let pid = proc.processIdentifier
        proc.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(500)) {
            if proc.isRunning && pid > 0 {
                kill(pid, SIGKILL)
            }
        }
    }

    nonisolated private static func elapsedMilliseconds(since started: ContinuousClock.Instant) -> Int {
        let components = started.duration(to: .now).components
        let ms = Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1e15
        return max(0, Int(ms.rounded()))
    }
}
#endif

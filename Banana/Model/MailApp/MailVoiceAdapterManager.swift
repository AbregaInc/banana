#if os(macOS) && BANANA_AI && !BANANA_PUBLIC
import Foundation
import os

@MainActor
final class MailVoiceAdapterManager: ObservableObject {
    static let shared = MailVoiceAdapterManager()

    @Published private(set) var state: MailVoiceAdapterState
    @Published private(set) var isTraining = false

    private let store: MailVoiceAdapterStore
    private let retention: MailVoiceDataRetention
    private let isSFTEnabled: @Sendable () -> Bool
    private let isOnACPower: @Sendable () -> Bool
    private let currentMemory: @MainActor () -> MacInferenceMemory?
    private let mlxServeSupportsLoRA: @MainActor () -> Bool
    private var trainerProcess: Process?
    private var activeTrainingAccount: String?
    private var watchdogTask: Task<Void, Never>?
    private var purgeTimerTask: Task<Void, Never>?

    init(
        store: MailVoiceAdapterStore? = nil,
        feedbackStore: MailVoiceFeedbackStore? = nil,
        isSFTEnabled: @escaping @Sendable () -> Bool = { MailVoiceAdapterStore.sftTrainingEnabled },
        isOnACPower: @escaping @Sendable () -> Bool = MailPaceGauge.onExternalPower,
        currentMemory: (@MainActor () -> MacInferenceMemory?)? = nil,
        mlxServeSupportsLoRA: (@MainActor () -> Bool)? = nil
    ) {
        let resolvedStore = store ?? MailVoiceAdapterStore(
            baseDirectory: MailVoiceAdapterStore.defaultDirectory
        )
        let resolvedFeedbackStore = feedbackStore ?? MailVoiceFeedbackStore(
            baseDirectory: MailVoiceFeedbackStore.defaultDirectory
        )
        self.store = resolvedStore
        self.retention = MailVoiceDataRetention(
            adapterStore: resolvedStore,
            feedbackStore: resolvedFeedbackStore
        )
        self.isSFTEnabled = isSFTEnabled
        self.isOnACPower = isOnACPower
        self.currentMemory = currentMemory ?? { MacInferenceMemory.current() }
        self.mlxServeSupportsLoRA = mlxServeSupportsLoRA ?? { MacLocalInference.supportsMlxServeLoRA }
        _ = try? self.retention.purgeExpired()
        self.state = resolvedStore.loadState()
        scheduleNextPurgeTimerIfNeeded()
    }

    var hasStoredAdapters: Bool {
        state.hasAdapters
    }

    func activeSelection(forModelID modelID: String, revision: String, account: String) -> MacLocalInference.VoiceAdapterSelection? {
        guard isSFTEnabled() else { return nil }
        guard let selection = store.activeSelection(forModelID: modelID, revision: revision, account: account) else {
            return nil
        }
        return MacLocalInference.VoiceAdapterSelection(
            directory: selection.directory.path(percentEncoded: false),
            digest: selection.digest
        )
    }

    func activeSelection(forModelID modelID: String, revision: String) -> MacLocalInference.VoiceAdapterSelection? {
        guard isSFTEnabled() else { return nil }
        let selections = store.activeSelections(forModelID: modelID, revision: revision)
        guard selections.count == 1, let sole = selections.values.first else {
            return nil
        }
        return MacLocalInference.VoiceAdapterSelection(
            directory: sole.directory.path(percentEncoded: false),
            digest: sole.digest
        )
    }

    func setEnabled(_ enabled: Bool) {
        guard isSFTEnabled() || !enabled else { return }
        try? store.setEnabled(enabled)
        state = store.loadState()
        MacLocalInference.shared.reloadForVoiceAdapterChange()
    }

    func recordLoadFailure(account: String? = nil, digest: String, reason: String) {
        let safeReason = MailVoiceAdapterStore.sanitizeErrorCode(reason)
        if let account {
            let normalized = MailVoiceAdapterStore.normalizeAccount(account)
            if !normalized.isEmpty {
                try? store.recordLoadFailure(account: normalized, digest: digest, reason: safeReason)
            }
        } else {
            let matchingAccounts = state.adaptersByAccount
                .filter { $0.value.adapterDigest == digest }
                .map(\.key)
            for matching in matchingAccounts {
                try? store.recordLoadFailure(account: matching, digest: digest, reason: safeReason)
            }
        }
        state = store.loadState()
    }

    func resetAdapter() {
        watchdogTask?.cancel()
        watchdogTask = nil
        purgeTimerTask?.cancel()
        purgeTimerTask = nil
        terminateTrainerProcess()
        isTraining = false
        activeTrainingAccount = nil
        try? store.resetAll()
        state = store.loadState()
        MacLocalInference.shared.reloadForVoiceAdapterChange()
    }

    func scheduleAccountPurge(_ account: String, now: Date = .now) {
        let nowMillis = Int64(now.timeIntervalSince1970 * 1_000)
        try? retention.schedulePurge(account: account, nowMillis: nowMillis)
        let normalized = MailVoiceAdapterStore.normalizeAccount(account)
        if activeTrainingAccount == normalized {
            watchdogTask?.cancel()
            watchdogTask = nil
            terminateTrainerProcess()
            activeTrainingAccount = nil
        }
        state = store.loadState()
        MacLocalInference.shared.reloadForVoiceAdapterChange()
        scheduleNextPurgeTimerIfNeeded(now: now)
    }

    func scheduleAllAccountsPurge(accounts: [String] = [], now: Date = .now) {
        let nowMillis = Int64(now.timeIntervalSince1970 * 1_000)
        try? retention.schedulePurgeAll(accounts: accounts, nowMillis: nowMillis)
        watchdogTask?.cancel()
        watchdogTask = nil
        terminateTrainerProcess()
        activeTrainingAccount = nil
        state = store.loadState()
        MacLocalInference.shared.reloadForVoiceAdapterChange()
        scheduleNextPurgeTimerIfNeeded(now: now)
    }

    func cancelPendingPurge(accounts: [String], now: Date = .now) {
        let nowMillis = Int64(now.timeIntervalSince1970 * 1_000)
        try? retention.cancelPendingPurge(accounts: accounts)
        let purged = (try? retention.purgeExpired(nowMillis: nowMillis)) ?? []
        state = store.loadState()
        if !purged.isEmpty {
            MacLocalInference.shared.reloadForVoiceAdapterChange()
        }
        scheduleNextPurgeTimerIfNeeded(now: now)
    }

    func purgeAllImmediately() {
        watchdogTask?.cancel()
        watchdogTask = nil
        purgeTimerTask?.cancel()
        purgeTimerTask = nil
        terminateTrainerProcess()
        isTraining = false
        activeTrainingAccount = nil
        try? retention.purgeAllImmediately()
        state = store.loadState()
        MacLocalInference.shared.reloadForVoiceAdapterChange()
    }

    func sweepExpiredPurges(now: Date = .now) {
        let nowMillis = Int64(now.timeIntervalSince1970 * 1_000)
        let purged = (try? retention.purgeExpired(nowMillis: nowMillis)) ?? []
        state = store.loadState()
        if !purged.isEmpty {
            MacLocalInference.shared.reloadForVoiceAdapterChange()
        }
        scheduleNextPurgeTimerIfNeeded(now: now)
    }

    var statusLabel: String {
        if !isSFTEnabled() {
            return "Off"
        }
        if isTraining {
            return "Updating…"
        }
        if !state.enabled {
            return "Off"
        }
        if !mlxServeSupportsLoRA() {
            return "Waiting for mlx-serve update"
        }
        let activeRecords = state.adaptersByAccount.values.filter {
            $0.validated
                && state.failedDigestByAccount[$0.account] != $0.adapterDigest
                && state.pendingPurgeAtMillisByAccount[$0.account] == nil
        }
        if activeRecords.count == 1, let active = activeRecords.first {
            return "Active · \(active.sampleCount) replies"
        }
        if activeRecords.count > 1 {
            return "Active · \(activeRecords.count) accounts"
        }
        if !state.failedDigestByAccount.isEmpty || !state.lastErrorByAccount.isEmpty {
            return "Fallback to base model"
        }
        return "Not trained"
    }

    func runOvernightMaintenanceIfNeeded(source: MailLiveSource, accounts: [String], now: Date = .now) async {
        let connected = source.accounts.filter { $0.state == .connected }
        if !connected.isEmpty {
            cancelPendingPurge(accounts: connected.map(\.id), now: now)
        } else {
            sweepExpiredPurges(now: now)
        }

        state = store.loadState()
        guard isSFTEnabled(), state.enabled, !isTraining else { return }
        guard LocalModel.shared.tier == .large,
              LocalModel.shared.state == .ready,
              let manifest = LocalModel.shared.manifest else { return }
        guard mlxServeSupportsLoRA() else { return }
        guard let runtimePython = MacLocalInference.runtimePython,
              FileManager.default.isExecutableFile(atPath: runtimePython.path(percentEncoded: false)),
              let trainerScript = Bundle.main.url(forResource: "pi-voice-trainer", withExtension: "py") else { return }
        guard isOnACPower() else { return }
        guard !MacLocalInference.shared.isGeneratingOrBusy else { return }

        let weightBytes = manifest.files
            .filter { $0.key.hasSuffix(".safetensors") }
            .reduce(UInt64(0)) { $0 + UInt64(max(0, $1.value.bytes)) }
        let trainingBudget = weightBytes.addingReportingOverflow(4 * MacInferenceMemory.gib)
        guard !trainingBudget.overflow,
              let sample = currentMemory(),
              sample.isNormalPressure,
              sample.admits(weightBytes: trainingBudget.partialValue, resident: false) else { return }

        let enabledSet = Set(accounts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        let targetAccounts = connected.filter { enabledSet.isEmpty || enabledSet.contains($0.id.lowercased()) }
        guard !targetAccounts.isEmpty else { return }

        let nowMillis = Int64(now.timeIntervalSince1970 * 1_000)
        let activeBaseKey = "\(manifest.profile.modelId)@\(manifest.revision)"
        let reader = MailVoiceReader(stores: source.stores)
        var didPromoteAny = false

        for account in targetAccounts {
            try? Task.checkCancellation()
            guard !Task.isCancelled else { break }
            let accountKey = MailVoiceAdapterStore.normalizeAccount(account.id)
            guard !accountKey.isEmpty else { continue }
            state = store.loadState()
            guard state.pendingPurgeAllAtMillis == nil,
                  state.pendingPurgeAtMillisByAccount[accountKey] == nil else {
                continue
            }

            let accountOwnerDomains = Set(
                ([account.id] + account.identities.map(\.address)).compactMap { address -> String? in
                    guard let at = address.lastIndex(of: "@") else { return nil }
                    let host = address[address.index(after: at)...]
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    return host.isEmpty ? nil : host
                }
            )
            let defaultIdentity = account.identities.first(where: \.isDefault) ?? account.identities.first
            let ownerFirst = Self.firstName(from: defaultIdentity?.name) ?? "Me"

            let extracted: (cleanSentCount: Int, examples: [MailVoiceTrainingExample])
            do {
                extracted = try await reader.trainingDataset(
                    account: account.id,
                    ownerFirstName: ownerFirst,
                    ownerDomains: accountOwnerDomains,
                    maxExamples: MailVoiceAdapterStore.maxTrainingPairs,
                    nowMillis: nowMillis
                )
            } catch is CancellationError {
                break
            } catch {
                continue
            }

            let sortedExamples = extracted.examples.sorted {
                if $0.createdAtMillis != $1.createdAtMillis { return $0.createdAtMillis < $1.createdAtMillis }
                return $0.prompt < $1.prompt
            }
            let cappedExamples = Array(sortedExamples.suffix(MailVoiceAdapterStore.maxTrainingPairs))
            guard cappedExamples.count >= MailVoiceAdapterStore.minimumTrainingPairs else { continue }

            let existingRecord = state.adaptersByAccount[accountKey]
            let trainedBaseKey = existingRecord.map { "\($0.baseModelID)@\($0.baseRevision)" }
            let newCleanSent = existingRecord.map { max(0, extracted.cleanSentCount - $0.sampleCount) } ?? extracted.cleanSentCount
            let decision = MailVoiceRetrainPolicy.evaluate(
                MailVoiceRetrainInput(
                    cleanSentCount: extracted.cleanSentCount,
                    newCleanSentSinceLastTrain: newCleanSent,
                    newKTOOutcomesSinceLastTrain: 0,
                    lastTrainedAtMillis: existingRecord?.trainedAtMillis,
                    nowMillis: nowMillis,
                    trainedBaseModelID: trainedBaseKey,
                    activeBaseModelID: activeBaseKey
                )
            )
            guard case .train = decision else { continue }
            guard isOnACPower(), !MacLocalInference.shared.isGeneratingOrBusy else { break }

            MacLocalInference.shared.stop()
            let promoted = await trainSingleAccount(
                accountKey: accountKey,
                cleanSentCount: extracted.cleanSentCount,
                examples: cappedExamples,
                manifest: manifest,
                runtimePython: runtimePython,
                trainerScript: trainerScript
            )
            if promoted {
                didPromoteAny = true
            }
        }

        if didPromoteAny {
            MacLocalInference.shared.reloadForVoiceAdapterChange()
        }
    }

    private func trainSingleAccount(
        accountKey: String,
        cleanSentCount: Int,
        examples: [MailVoiceTrainingExample],
        manifest: LocalModel.Manifest,
        runtimePython: URL,
        trainerScript: URL
    ) async -> Bool {
        isTraining = true
        activeTrainingAccount = accountKey
        defer {
            watchdogTask?.cancel()
            watchdogTask = nil
            trainerProcess = nil
            activeTrainingAccount = nil
            isTraining = false
        }

        let stagingRoot = store.stagingDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let outputDir = stagingRoot.appending(path: "output", directoryHint: .isDirectory)
        let sftDataURL = stagingRoot.appending(path: "sft_train.jsonl", directoryHint: .notDirectory)
        let logURL = stagingRoot.appending(path: "trainer.log", directoryHint: .notDirectory)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        do {
            try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stagingRoot.path(percentEncoded: false))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var payload = Data()
            for item in examples {
                payload.append(try encoder.encode(item))
                payload.append(0x0A)
            }
            try payload.write(to: sftDataURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sftDataURL.path(percentEncoded: false))

            let modelFolder = PinnedModelFiles.folder(for: manifest)
            FileManager.default.createFile(atPath: logURL.path(percentEncoded: false), contents: nil, attributes: [.posixPermissions: 0o600])
            let logHandle = try FileHandle(forWritingTo: logURL)
            defer { try? logHandle.close() }

            let proc = Process()
            proc.executableURL = runtimePython
            proc.arguments = [
                "-I", "-B", trainerScript.path(percentEncoded: false),
                "--parent-pid", String(ProcessInfo.processInfo.processIdentifier),
                "--model", modelFolder.path(percentEncoded: false),
                "--sft-data", sftDataURL.path(percentEncoded: false),
                "--output-dir", outputDir.path(percentEncoded: false),
                "--num-layers", "8",
                "--rank", "8",
                "--scale", "2.0",
                "--grad-checkpoint",
            ]
            proc.environment = [
                "HOME": FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false),
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "TMPDIR": NSTemporaryDirectory(),
                "PYTHONUNBUFFERED": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
                "HF_HUB_OFFLINE": "1",
                "HF_HUB_DISABLE_TELEMETRY": "1",
                "DO_NOT_TRACK": "1",
            ]
            proc.standardOutput = logHandle
            proc.standardError = logHandle

            let completionLock = OSAllocatedUnfairLock<CheckedContinuation<Int32, Never>?>(initialState: nil)
            let completedFlag = OSAllocatedUnfairLock(initialState: false)
            proc.terminationHandler = { process in
                let status = process.terminationStatus
                let cont = completionLock.withLock { state -> CheckedContinuation<Int32, Never>? in
                    completedFlag.withLock { $0 = true }
                    let current = state
                    state = nil
                    return current
                }
                cont?.resume(returning: status)
            }

            try proc.run()
            trainerProcess = proc
            startWatchdog(for: proc)

            let exitStatus = await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Int32, Never>) in
                    let immediateStatus: Int32? = completionLock.withLock { state in
                        if completedFlag.withLock({ $0 }) {
                            return proc.terminationStatus
                        }
                        state = continuation
                        return nil
                    }
                    if let immediateStatus {
                        continuation.resume(returning: immediateStatus)
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.terminateTrainerProcess()
                }
            }

            guard !Task.isCancelled else { return false }
            let validationURL = outputDir.appending(path: "validation.json", directoryHint: .notDirectory)
            guard exitStatus == 0 else {
                let code = Self.safeErrorCode(logURL: logURL, validationURL: validationURL, exitStatus: exitStatus)
                try? store.recordAttemptFailure(account: accountKey, nowMillis: Int64(Date().timeIntervalSince1970 * 1_000), reason: code)
                state = store.loadState()
                return false
            }

            guard let valData = try? Data(contentsOf: validationURL),
                  let valJSON = try? JSONSerialization.jsonObject(with: valData) as? [String: Any],
                  valJSON["passed"] as? Bool == true else {
                let code = Self.safeErrorCode(logURL: logURL, validationURL: validationURL, exitStatus: nil)
                try? store.recordAttemptFailure(account: accountKey, nowMillis: Int64(Date().timeIntervalSince1970 * 1_000), reason: code)
                state = store.loadState()
                return false
            }

            let adapterID = "gemma4-\(Int64(Date().timeIntervalSince1970))"
            let record = MailVoiceAdapterRecord(
                id: adapterID,
                relativePath: "",
                baseModelID: manifest.profile.modelId,
                baseRevision: manifest.revision,
                trainedAtMillis: Int64(Date().timeIntervalSince1970 * 1_000),
                sampleCount: cleanSentCount,
                sftExamples: examples.count,
                adapterDigest: "",
                validated: true,
                validationSummary: (valJSON["tool_name"] as? String).map { "tool=\($0)" },
                account: accountKey
            )
            _ = try store.promoteVerifiedAdapter(from: outputDir, record: record)
            state = store.loadState()
            return true
        } catch {
            try? store.recordAttemptFailure(
                account: accountKey,
                nowMillis: Int64(Date().timeIntervalSince1970 * 1_000),
                reason: "trainer_launch_failed"
            )
            state = store.loadState()
            return false
        }
    }

    private func scheduleNextPurgeTimerIfNeeded(now: Date = .now) {
        purgeTimerTask?.cancel()
        purgeTimerTask = nil
        guard let nextDeadline = retention.nextPurgeDeadlineMillis() else { return }
        let nowMillis = Int64(now.timeIntervalSince1970 * 1_000)
        let remainingSeconds = max(1.0, Double(nextDeadline - nowMillis) / 1_000.0)
        let boundedSeconds = min(remainingSeconds, 7 * 86_400.0)
        purgeTimerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(boundedSeconds))
            guard !Task.isCancelled, let self else { return }
            self.sweepExpiredPurges()
        }
    }

    private func startWatchdog(for proc: Process) {
        watchdogTask?.cancel()
        watchdogTask = Task { [weak self] in
            while !Task.isCancelled && proc.isRunning {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, proc.isRunning else { return }
                let criticalMemory = self.currentMemory()?.isCriticalOrUnknownPressure ?? false
                if !self.isOnACPower() || criticalMemory {
                    self.terminateTrainerProcess()
                    return
                }
            }
        }
    }

    private func terminateTrainerProcess() {
        guard let proc = trainerProcess, proc.isRunning else { return }
        proc.terminate()
        let pid = proc.processIdentifier
        Task.detached {
            try? await Task.sleep(for: .seconds(2))
            if proc.isRunning {
                kill(pid, SIGKILL)
            }
        }
    }

    private static func firstName(from raw: String?) -> String? {
        guard let normalized = MailPiReply.normalizedSenderName(raw),
              let first = normalized.split(whereSeparator: \.isWhitespace).first else {
            return nil
        }
        let token = String(first)
        return token.isEmpty ? nil : token
    }

    private static func safeErrorCode(logURL: URL, validationURL: URL?, exitStatus: Int32?) -> String {
        if let validationURL,
           let valData = try? Data(contentsOf: validationURL),
           let valJSON = try? JSONSerialization.jsonObject(with: valData) as? [String: Any],
           let reasons = valJSON["reasons"] as? [String],
           let firstReason = reasons.first {
            let reasonCode = MailVoiceAdapterStore.sanitizeErrorCode(firstReason)
            return MailVoiceAdapterStore.sanitizeErrorCode("validation_failed:\(reasonCode)")
        }
        if let handle = try? FileHandle(forReadingFrom: logURL) {
            defer { try? handle.close() }
            if let size = try? handle.seekToEnd() {
                let tailBytes: UInt64 = 65_536
                if size > tailBytes {
                    try? handle.seek(toOffset: size - tailBytes)
                } else {
                    try? handle.seek(toOffset: 0)
                }
                if let data = try? handle.read(upToCount: Int(tailBytes)), !data.isEmpty {
                    let text = String(decoding: data, as: UTF8.self)
                    if let structured = MailVoiceAdapterStore.extractStructuredErrorCode(from: text) {
                        return structured
                    }
                }
            }
        }
        if let exitStatus {
            return MailVoiceAdapterStore.sanitizeErrorCode("trainer_exit_\(exitStatus)")
        }
        return "trainer_failed"
    }
}
#endif

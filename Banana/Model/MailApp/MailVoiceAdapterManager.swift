#if os(macOS) && BANANA_AI && !BANANA_PUBLIC
import Foundation
import os

@MainActor
final class MailVoiceAdapterManager: ObservableObject {
    static let shared = MailVoiceAdapterManager()

    @Published private(set) var state: MailVoiceAdapterState
    @Published private(set) var isTraining = false

    private let store: MailVoiceAdapterStore
    private let isOnACPower: @Sendable () -> Bool
    private let currentMemory: @MainActor () -> MacInferenceMemory?
    private let mlxServeSupportsLoRA: @MainActor () -> Bool
    private var trainerProcess: Process?
    private var watchdogTask: Task<Void, Never>?

    init(
        store: MailVoiceAdapterStore? = nil,
        isOnACPower: @escaping @Sendable () -> Bool = MailPaceGauge.onExternalPower,
        currentMemory: (@MainActor () -> MacInferenceMemory?)? = nil,
        mlxServeSupportsLoRA: (@MainActor () -> Bool)? = nil
    ) {
        let resolvedStore = store ?? MailVoiceAdapterStore(
            baseDirectory: AppSupport.directory.appendingPathComponent("VoiceAdapters", isDirectory: true)
        )
        self.store = resolvedStore
        self.isOnACPower = isOnACPower
        self.currentMemory = currentMemory ?? { MacInferenceMemory.current() }
        self.mlxServeSupportsLoRA = mlxServeSupportsLoRA ?? { MacLocalInference.supportsMlxServeLoRA }
        self.state = resolvedStore.loadState()
    }

    func activeSelection(forModelID modelID: String, revision: String) -> MacLocalInference.VoiceAdapterSelection? {
        guard let selection = store.activeSelection(forModelID: modelID, revision: revision) else {
            return nil
        }
        return MacLocalInference.VoiceAdapterSelection(
            directory: selection.directory.path,
            digest: selection.digest
        )
    }

    func setEnabled(_ enabled: Bool) {
        try? store.setEnabled(enabled)
        state = store.loadState()
        MacLocalInference.shared.reloadForVoiceAdapterChange()
    }

    func recordLoadFailure(digest: String, reason: String) {
        try? store.recordLoadFailure(digest: digest, reason: reason)
        state = store.loadState()
    }

    func resetAdapter() {
        watchdogTask?.cancel()
        watchdogTask = nil
        terminateTrainerProcess()
        isTraining = false
        try? store.resetAll()
        state = store.loadState()
        MacLocalInference.shared.reloadForVoiceAdapterChange()
    }

    var statusLabel: String {
        if isTraining {
            return "Updating…"
        }
        if !state.enabled {
            return "Off"
        }
        if !mlxServeSupportsLoRA() {
            return "Waiting for mlx-serve update"
        }
        if let active = state.active, state.failedAdapterDigest == active.adapterDigest {
            return "Fallback to base model"
        }
        if let active = state.active, active.validated {
            return "Active · \(active.sampleCount) replies"
        }
        if state.failedAdapterDigest != nil {
            return "Fallback to base model"
        }
        return "Not trained"
    }

    func runOvernightMaintenanceIfNeeded(source: MailLiveSource, accounts: [String], now: Date = .now) async {
        state = store.loadState()
        guard state.enabled, !isTraining else { return }
        guard LocalModel.shared.tier == .large,
              LocalModel.shared.state == .ready,
              let manifest = LocalModel.shared.manifest else { return }
        guard mlxServeSupportsLoRA() else { return }
        guard let runtimePython = MacLocalInference.runtimePython,
              FileManager.default.isExecutableFile(atPath: runtimePython.path),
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

        let connected = source.accounts.filter { $0.state == .connected }
        let enabledSet = Set(accounts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        let targetAccounts = connected.filter { enabledSet.isEmpty || enabledSet.contains($0.id.lowercased()) }
        guard !targetAccounts.isEmpty else { return }

        let ownerDomains = Set(connected.flatMap { account in
            ([account.id] + account.identities.map(\.address)).compactMap { address -> String? in
                guard let at = address.lastIndex(of: "@") else { return nil }
                let host = address[address.index(after: at)...].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return host.isEmpty ? nil : host
            }
        })

        let nowMillis = Int64(now.timeIntervalSince1970 * 1000)
        var totalCleanSent = 0
        var combinedExamples: [MailVoiceTrainingExample] = []
        var trainedAccounts: [String] = []
        let reader = MailVoiceReader(stores: source.stores)

        for account in targetAccounts {
            try? Task.checkCancellation()
            guard !Task.isCancelled else { return }
            let defaultIdentity = account.identities.first(where: \.isDefault) ?? account.identities.first
            let ownerFirst = Self.firstName(from: defaultIdentity?.name) ?? "Me"
            do {
                let extracted = try await reader.trainingDataset(
                    account: account.id,
                    ownerFirstName: ownerFirst,
                    ownerDomains: ownerDomains,
                    maxExamples: MailVoiceAdapterStore.maxTrainingPairs,
                    nowMillis: nowMillis
                )
                totalCleanSent += extracted.cleanSentCount
                combinedExamples.append(contentsOf: extracted.examples)
                if !extracted.examples.isEmpty {
                    trainedAccounts.append(account.id.lowercased())
                }
            } catch is CancellationError {
                return
            } catch {
                continue
            }
        }

        let sortedExamples = combinedExamples.sorted {
            if $0.createdAtMillis != $1.createdAtMillis { return $0.createdAtMillis < $1.createdAtMillis }
            return $0.prompt < $1.prompt
        }
        let cappedExamples = Array(sortedExamples.suffix(MailVoiceAdapterStore.maxTrainingPairs))
        guard cappedExamples.count >= MailVoiceAdapterStore.minimumTrainingPairs else { return }

        let activeBaseKey = "\(manifest.profile.modelId)@\(manifest.revision)"
        let trainedBaseKey = state.active.map { "\($0.baseModelID)@\($0.baseRevision)" }
        let newCleanSent = state.active.map { max(0, totalCleanSent - $0.sampleCount) } ?? totalCleanSent
        let decision = MailVoiceRetrainPolicy.evaluate(
            MailVoiceRetrainInput(
                cleanSentCount: totalCleanSent,
                newCleanSentSinceLastTrain: newCleanSent,
                newKTOOutcomesSinceLastTrain: 0,
                lastTrainedAtMillis: state.active?.trainedAtMillis,
                nowMillis: nowMillis,
                trainedBaseModelID: trainedBaseKey,
                activeBaseModelID: activeBaseKey
            )
        )
        guard case .train = decision else { return }

        guard !MacLocalInference.shared.isGeneratingOrBusy else { return }
        MacLocalInference.shared.stop()

        isTraining = true
        defer {
            watchdogTask?.cancel()
            watchdogTask = nil
            trainerProcess = nil
            isTraining = false
        }

        let stagingRoot = store.stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let outputDir = stagingRoot.appendingPathComponent("output", isDirectory: true)
        let sftDataURL = stagingRoot.appendingPathComponent("sft_train.jsonl", isDirectory: false)
        let logURL = stagingRoot.appendingPathComponent("trainer.log", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        do {
            try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var payload = Data()
            for item in cappedExamples {
                payload.append(try encoder.encode(item))
                payload.append(0x0A)
            }
            try payload.write(to: sftDataURL, options: .atomic)

            let modelFolder = PinnedModelFiles.folder(for: manifest)
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            let logHandle = try FileHandle(forWritingTo: logURL)
            defer { try? logHandle.close() }

            let proc = Process()
            proc.executableURL = runtimePython
            proc.arguments = [
                "-I", "-B", trainerScript.path,
                "--parent-pid", String(ProcessInfo.processInfo.processIdentifier),
                "--model", modelFolder.path,
                "--sft-data", sftDataURL.path,
                "--output-dir", outputDir.path,
                "--num-layers", "8",
                "--rank", "8",
                "--scale", "2.0",
                "--grad-checkpoint",
            ]
            proc.environment = [
                "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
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

            guard !Task.isCancelled else { return }
            guard exitStatus == 0 else {
                let reason = Self.tailOfLog(at: logURL) ?? "trainer exited with status \(exitStatus)"
                try? store.recordAttemptFailure(nowMillis: Int64(Date().timeIntervalSince1970 * 1000), reason: reason)
                state = store.loadState()
                return
            }

            let validationURL = outputDir.appendingPathComponent("validation.json", isDirectory: false)
            guard let valData = try? Data(contentsOf: validationURL),
                  let valJSON = try? JSONSerialization.jsonObject(with: valData) as? [String: Any],
                  valJSON["passed"] as? Bool == true else {
                let reason = Self.tailOfLog(at: logURL) ?? "post-training validation failed"
                try? store.recordAttemptFailure(nowMillis: Int64(Date().timeIntervalSince1970 * 1000), reason: reason)
                state = store.loadState()
                return
            }

            let adapterID = "gemma4-\(Int64(Date().timeIntervalSince1970))"
            let record = MailVoiceAdapterRecord(
                id: adapterID,
                relativePath: "",
                baseModelID: manifest.profile.modelId,
                baseRevision: manifest.revision,
                trainedAtMillis: Int64(Date().timeIntervalSince1970 * 1000),
                sampleCount: totalCleanSent,
                sftExamples: cappedExamples.count,
                adapterDigest: "",
                validated: true,
                validationSummary: (valJSON["tool_name"] as? String).map { "tool=\($0)" },
                accounts: Array(Set(trainedAccounts)).sorted()
            )
            _ = try store.promoteVerifiedAdapter(from: outputDir, record: record)
            state = store.loadState()
            MacLocalInference.shared.reloadForVoiceAdapterChange()
        } catch {
            let reason = Self.tailOfLog(at: logURL) ?? error.localizedDescription
            try? store.recordAttemptFailure(nowMillis: Int64(Date().timeIntervalSince1970 * 1000), reason: reason)
            state = store.loadState()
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

    private static func tailOfLog(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        let text = String(decoding: data.suffix(512), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return text.count <= 200 ? text : String(text.suffix(200))
    }
}
#endif

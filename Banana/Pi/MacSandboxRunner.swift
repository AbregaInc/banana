#if BANANA_AI && os(macOS)
import CryptoKit
import Foundation
import os

@MainActor
final class MacSandboxRunner {
    static let shared = MacSandboxRunner()

    static let smolvmVersion = "1.46.5"
    static let smolvmDownloadURL = URL(
        string: "https://github.com/smol-machines/smolvm/releases/download/v1.46.5/smolvm-1.46.5-darwin-arm64.tar.gz"
    )!
    static let smolvmArchiveSHA256 = "59d8b5514c14c6e8c946f320631152aa0c117348904aee4479292e20ca0a1cd7"

    nonisolated private static let maxOutputBytes = 32_768
    nonisolated private static let maxOutputFilePreviewBytes = 16_384
    nonisolated private static let maxTotalPreviewBytes = 65_536
    nonisolated private static let maxOutputFiles = 16
    private static let idleStopDelay: Duration = .seconds(300)
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.boris.banana",
        category: "MacSandboxRunner"
    )

    private var rootDirectory: URL {
        AppSupport.directory.appending(path: "Sandbox", directoryHint: .isDirectory)
    }
    private var runtimeDirectory: URL {
        rootDirectory.appending(path: "runtime", directoryHint: .isDirectory)
    }
    private var stateDirectory: URL {
        rootDirectory.appending(path: "state", directoryHint: .isDirectory)
    }
    private var provisionStateDirectory: URL {
        rootDirectory.appending(path: "provision-state", directoryHint: .isDirectory)
    }
    private var inputDirectory: URL {
        rootDirectory.appending(path: "input", directoryHint: .isDirectory)
    }
    private var outputDirectory: URL {
        rootDirectory.appending(path: "output", directoryHint: .isDirectory)
    }
    private var packagesDirectory: URL {
        rootDirectory.appending(path: "site-packages", directoryHint: .isDirectory)
    }
    private var packStubURL: URL {
        rootDirectory.appending(path: "banana-offline")
    }
    private var sidecarURL: URL {
        rootDirectory.appending(path: "banana-offline.smolmachine")
    }
    private var machineMarkerURL: URL {
        rootDirectory.appending(path: "machine-config-v1.json")
    }
    private var packagesMarkerURL: URL {
        packagesDirectory.appending(path: ".banana-packages-v1")
    }

    private var vmRunning = false
    private var idleStopTask: Task<Void, Never>?
    private var isExecuting = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var activeProcess: Process?

    nonisolated static var isSupportedOnThisMac: Bool {
        #if arch(arm64)
        return !MacSubscriptionInference.isSandboxed
        #else
        return false
        #endif
    }

    func execute(
        _ request: AssistantSandboxRequest,
        stageMailAttachments: (([[String: Any]], URL) async throws -> [MailLiveSource.StagedMailAttachment])? = nil
    ) async throws -> AssistantSandboxResult {
        guard Self.isSupportedOnThisMac else {
            throw AssistantFailure(message: "The isolated sandbox requires an Apple Silicon direct Mac build of Banana.")
        }
        await acquireExecutionSlot()
        defer { releaseExecutionSlot() }

        idleStopTask?.cancel()
        idleStopTask = nil

        let started = ContinuousClock.now
        try ensureDirectories()
        let smolvmPath = try await ensureSmolvmExecutable()
        try await ensureOfflineArtifact(smolvmPath: smolvmPath)
        await ensurePythonPackagesIfNeeded(smolvmPath: smolvmPath)
        try await ensureMachineReady(smolvmPath: smolvmPath)

        try clearDirectory(inputDirectory)
        try clearDirectory(outputDirectory)
        defer {
            try? clearDirectory(inputDirectory)
            try? clearDirectory(outputDirectory)
            scheduleIdleStop()
        }

        var stagedFiles: [AssistantSandboxResult.StagedFile] = []
        if !request.mailAttachments.isEmpty {
            guard let stageMailAttachments else {
                throw AssistantFailure(message: "Email attachment staging is unavailable.")
            }
            let mailFiles = try await stageMailAttachments(request.mailAttachments.map(\.dictionary), inputDirectory)
            for file in mailFiles {
                stagedFiles.append(AssistantSandboxResult.StagedFile(
                    path: "/input/\(file.stagedName)",
                    filename: file.originalFilename,
                    mimeType: file.mimeType,
                    bytes: file.bytes,
                    source: "mail:\(file.subject)"
                ))
            }
        }

        for inlineFile in request.inlineFiles {
            let destination = inputDirectory.appending(path: inlineFile.name)
            let data = Data(inlineFile.content.utf8)
            try data.write(to: destination, options: .atomic)
            stagedFiles.append(AssistantSandboxResult.StagedFile(
                path: "/input/\(inlineFile.name)",
                filename: inlineFile.name,
                mimeType: "text/plain",
                bytes: data.count,
                source: "inline"
            ))
        }

        let scriptURL = inputDirectory.appending(path: request.language.scriptFilename)
        try Data(request.code.utf8).write(to: scriptURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: scriptURL.path(percentEncoded: false)
        )

        let execArgs = SmolVMCommandBuilder.machineExecArguments(
            stateDir: stateDirectory,
            language: request.language
        )
        var outcome = try await runProcess(
            executablePath: smolvmPath,
            arguments: execArgs,
            timeout: .seconds(request.timeoutSeconds)
        )
        if outcome.exitCode != 0 && Self.looksLikeStoppedVM(outcome.stderr) {
            vmRunning = false
            try await startMachine(smolvmPath: smolvmPath)
            outcome = try await runProcess(
                executablePath: smolvmPath,
                arguments: execArgs,
                timeout: .seconds(request.timeoutSeconds)
            )
        }

        let outputFiles = collectOutputFiles()
        let elapsed = Self.elapsedMilliseconds(since: started)
        return AssistantSandboxResult(
            exitCode: Int(outcome.exitCode),
            stdout: outcome.stdout,
            stderr: outcome.stderr,
            truncatedStdout: outcome.truncatedStdout,
            truncatedStderr: outcome.truncatedStderr,
            stagedFiles: stagedFiles,
            outputFiles: outputFiles,
            durationMs: elapsed,
            backend: "smolvm-\(Self.smolvmVersion)"
        )
    }

    func stopIfRunning() {
        idleStopTask?.cancel()
        idleStopTask = nil
        if let proc = activeProcess, proc.isRunning {
            Self.terminateProcess(proc)
        }
        guard vmRunning, let smolvmPath = locateInstalledSmolvm() else {
            vmRunning = false
            return
        }
        vmRunning = false
        let args = SmolVMCommandBuilder.machineStopArguments(stateDir: stateDirectory)
        let proc = Process()
        proc.executableURL = URL(filePath: smolvmPath)
        proc.arguments = args
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
    }

    private func scheduleIdleStop() {
        idleStopTask?.cancel()
        idleStopTask = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.idleStopDelay)
            } catch {
                return
            }
            guard let self, !self.isExecuting else { return }
            self.stopIfRunning()
        }
    }

    private func acquireExecutionSlot() async {
        if !isExecuting {
            isExecuting = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseExecutionSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            isExecuting = false
        }
    }

    private func ensureDirectories() throws {
        let fm = FileManager.default
        for dir in [rootDirectory, runtimeDirectory, stateDirectory, provisionStateDirectory, inputDirectory, outputDirectory, packagesDirectory] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    private func locateInstalledSmolvm() -> String? {
        let fm = FileManager.default
        let managed = runtimeDirectory
            .appending(path: "smolvm-\(Self.smolvmVersion)-darwin-arm64/smolvm")
            .path(percentEncoded: false)
        if fm.isExecutableFile(atPath: managed) {
            return managed
        }
        let home = NSHomeDirectory()
        let candidates = [
            "/opt/homebrew/bin/smolvm",
            "/usr/local/bin/smolvm",
            "\(home)/.local/bin/smolvm",
        ]
        for candidate in candidates where fm.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return nil
    }

    private func ensureSmolvmExecutable() async throws -> String {
        if let existing = locateInstalledSmolvm() {
            return existing
        }
        Self.logger.info("Downloading smolvm \(Self.smolvmVersion) into \(self.runtimeDirectory.path(percentEncoded: false), privacy: .public)")
        let (tempURL, response) = try await URLSession.shared.download(from: Self.smolvmDownloadURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw AssistantFailure(message: "Couldn’t download the smolvm sandbox runtime (HTTP \(http.statusCode)).")
        }
        let digest = try await Task.detached(priority: .utility) {
            let data = try Data(contentsOf: tempURL, options: .mappedIfSafe)
            let hash = SHA256.hash(data: data)
            return hash.map { String(format: "%02x", $0) }.joined()
        }.value
        guard digest == Self.smolvmArchiveSHA256 else {
            throw AssistantFailure(message: "Downloaded smolvm archive failed SHA-256 verification.")
        }

        let staging = runtimeDirectory.appending(path: "extract-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let tarResult = try await runProcess(
            executablePath: "/usr/bin/tar",
            arguments: ["-xzf", tempURL.path(percentEncoded: false), "-C", staging.path(percentEncoded: false)],
            timeout: .seconds(60)
        )
        guard tarResult.exitCode == 0 else {
            throw AssistantFailure(message: "Failed to unpack the smolvm runtime: \(tarResult.stderr)")
        }
        let extractedDir = staging.appending(path: "smolvm-\(Self.smolvmVersion)-darwin-arm64", directoryHint: .isDirectory)
        let targetDir = runtimeDirectory.appending(path: "smolvm-\(Self.smolvmVersion)-darwin-arm64", directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: targetDir.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: targetDir)
        }
        try FileManager.default.moveItem(at: extractedDir, to: targetDir)

        guard let executable = locateInstalledSmolvm() else {
            throw AssistantFailure(message: "smolvm executable was not found after extraction.")
        }
        return executable
    }

    private func ensureOfflineArtifact(smolvmPath: String) async throws {
        if FileManager.default.fileExists(atPath: sidecarURL.path(percentEncoded: false)) {
            return
        }
        let smolfileURL = rootDirectory.appending(path: "Smolfile.offline")
        try Data(SmolVMCommandBuilder.offlineSmolfileContent().utf8).write(to: smolfileURL, options: .atomic)
        let args = SmolVMCommandBuilder.packCreateArguments(
            stateDir: provisionStateDirectory,
            smolfile: smolfileURL,
            outputStub: packStubURL
        )
        let outcome = try await runProcess(
            executablePath: smolvmPath,
            arguments: args,
            timeout: .seconds(120)
        )
        guard outcome.exitCode == 0,
              FileManager.default.fileExists(atPath: sidecarURL.path(percentEncoded: false)) else {
            throw AssistantFailure(message: "Couldn’t prepare the offline sandbox image: \(outcome.stderr)")
        }
    }

    private func ensurePythonPackagesIfNeeded(smolvmPath: String) async {
        if FileManager.default.fileExists(atPath: packagesMarkerURL.path(percentEncoded: false)) {
            return
        }
        let args = SmolVMCommandBuilder.packageProvisionArguments(
            stateDir: provisionStateDirectory,
            packagesDir: packagesDirectory
        )
        if let outcome = try? await runProcess(
            executablePath: smolvmPath,
            arguments: args,
            timeout: .seconds(90)
        ), outcome.exitCode == 0 {
            try? Data("ok\n".utf8).write(to: packagesMarkerURL, options: .atomic)
        }
    }

    private func ensureMachineReady(smolvmPath: String) async throws {
        let markerPayload = [
            inputDirectory.path(percentEncoded: false),
            outputDirectory.path(percentEncoded: false),
            packagesDirectory.path(percentEncoded: false),
            sidecarURL.path(percentEncoded: false),
        ].joined(separator: "\n")
        let existingMarker = try? String(contentsOf: machineMarkerURL, encoding: .utf8)
        if existingMarker != markerPayload {
            _ = try? await runProcess(
                executablePath: smolvmPath,
                arguments: SmolVMCommandBuilder.machineDeleteArguments(stateDir: stateDirectory),
                timeout: .seconds(15)
            )
            let createOutcome = try await runProcess(
                executablePath: smolvmPath,
                arguments: SmolVMCommandBuilder.machineCreateArguments(
                    stateDir: stateDirectory,
                    sidecarPath: sidecarURL,
                    inputDir: inputDirectory,
                    outputDir: outputDirectory,
                    packagesDir: packagesDirectory
                ),
                timeout: .seconds(30)
            )
            guard createOutcome.exitCode == 0 else {
                throw AssistantFailure(message: "Couldn’t create the isolated sandbox VM: \(createOutcome.stderr)")
            }
            try Data(markerPayload.utf8).write(to: machineMarkerURL, options: .atomic)
            vmRunning = false
        }
        if !vmRunning {
            try await startMachine(smolvmPath: smolvmPath)
        }
    }

    private func startMachine(smolvmPath: String) async throws {
        let outcome = try await runProcess(
            executablePath: smolvmPath,
            arguments: SmolVMCommandBuilder.machineStartArguments(stateDir: stateDirectory),
            timeout: .seconds(45)
        )
        if outcome.exitCode == 0 || outcome.stderr.localizedCaseInsensitiveContains("already running") {
            vmRunning = true
            return
        }
        throw AssistantFailure(message: "Couldn’t start the isolated sandbox VM: \(outcome.stderr)")
    }

    private func clearDirectory(_ directory: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path(percentEncoded: false)) else {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            return
        }
        let items = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for item in items {
            try fm.removeItem(at: item)
        }
    }

    private func collectOutputFiles() -> [AssistantSandboxResult.OutputFile] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: outputDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var totalPreviewBytes = 0
        var results: [AssistantSandboxResult.OutputFile] = []
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).prefix(Self.maxOutputFiles) {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else { continue }
            let size = values?.fileSize ?? 0
            var preview: String?
            if size > 0, totalPreviewBytes < Self.maxTotalPreviewBytes,
               let handle = try? FileHandle(forReadingFrom: url) {
                defer { try? handle.close() }
                let allowed = min(Self.maxOutputFilePreviewBytes, Self.maxTotalPreviewBytes - totalPreviewBytes)
                if let chunk = try? handle.read(upToCount: allowed),
                   !chunk.contains(0),
                   let text = String(data: chunk, encoding: .utf8) {
                    preview = text
                    totalPreviewBytes += chunk.count
                }
            }
            results.append(AssistantSandboxResult.OutputFile(
                name: url.lastPathComponent,
                bytes: size,
                textPreview: preview
            ))
        }
        return results
    }

    private struct ProcessOutcome: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
        let truncatedStdout: Bool
        let truncatedStderr: Bool
    }

    private struct BoundedBuffer: Sendable {
        var data = Data()
        var truncated = false

        mutating func append(_ chunk: Data, limit: Int) {
            guard !chunk.isEmpty else { return }
            let remaining = limit - data.count
            if remaining <= 0 {
                truncated = true
                return
            }
            if chunk.count <= remaining {
                data.append(chunk)
            } else {
                data.append(chunk.prefix(remaining))
                truncated = true
            }
        }
    }

    private func runProcess(
        executablePath: String,
        arguments: [String],
        timeout: Duration
    ) async throws -> ProcessOutcome {
        try Task.checkCancellation()
        let proc = Process()
        proc.executableURL = URL(filePath: executablePath)
        proc.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        proc.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        proc.standardInput = FileHandle.nullDevice

        let stdoutLock = OSAllocatedUnfairLock(initialState: BoundedBuffer())
        let stderrLock = OSAllocatedUnfairLock(initialState: BoundedBuffer())
        let timedOut = OSAllocatedUnfairLock(initialState: false)
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let resumed = OSAllocatedUnfairLock(initialState: false)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let finish: @Sendable (Result<ProcessOutcome, Error>) -> Void = { [weak self] result in
                    let shouldResume = resumed.withLock { flag -> Bool in
                        guard !flag else { return false }
                        flag = true
                        return true
                    }
                    guard shouldResume else { return }
                    Task { @MainActor in
                        if self?.activeProcess === proc {
                            self?.activeProcess = nil
                        }
                    }
                    continuation.resume(with: result)
                }

                let timeoutTask = Task.detached {
                    do { try await Task.sleep(for: timeout) } catch { return }
                    timedOut.withLock { $0 = true }
                    Self.terminateProcess(proc)
                }

                stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                    } else {
                        stdoutLock.withLock { $0.append(chunk, limit: Self.maxOutputBytes) }
                    }
                }
                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                    } else {
                        stderrLock.withLock { $0.append(chunk, limit: Self.maxOutputBytes) }
                    }
                }

                proc.terminationHandler = { finished in
                    timeoutTask.cancel()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    let remOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    let remErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    let outBuf = stdoutLock.withLock { buf -> BoundedBuffer in
                        buf.append(remOut, limit: Self.maxOutputBytes)
                        return buf
                    }
                    let errBuf = stderrLock.withLock { buf -> BoundedBuffer in
                        buf.append(remErr, limit: Self.maxOutputBytes)
                        return buf
                    }
                    if cancelled.withLock({ $0 }) {
                        finish(.failure(CancellationError()))
                        return
                    }
                    if timedOut.withLock({ $0 }) {
                        finish(.failure(AssistantFailure(message: "The sandbox command timed out.")))
                        return
                    }
                    finish(.success(ProcessOutcome(
                        exitCode: finished.terminationStatus,
                        stdout: String(decoding: outBuf.data, as: UTF8.self),
                        stderr: String(decoding: errBuf.data, as: UTF8.self),
                        truncatedStdout: outBuf.truncated,
                        truncatedStderr: errBuf.truncated
                    )))
                }

                do {
                    activeProcess = proc
                    try proc.run()
                } catch {
                    timeoutTask.cancel()
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    finish(.failure(AssistantFailure(message: "Couldn’t launch sandbox process: \(error.localizedDescription)")))
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            Self.terminateProcess(proc)
        }
    }

    nonisolated private static func looksLikeStoppedVM(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        return lower.contains("not running")
            || lower.contains("connection refused")
            || lower.contains("no such file")
            || lower.contains("broken pipe")
    }

    nonisolated private static func terminateProcess(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        Task.detached {
            try? await Task.sleep(for: .milliseconds(350))
            if process.isRunning, pid > 0 {
                kill(pid, SIGKILL)
            }
        }
    }

    nonisolated private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let duration = start.duration(to: .now)
        return max(0, Int(duration.components.seconds) * 1000 + Int(duration.components.attoseconds / 1_000_000_000_000_000))
    }
}
#endif

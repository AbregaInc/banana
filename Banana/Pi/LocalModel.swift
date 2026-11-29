#if BANANA_AI
#if os(macOS)
import Foundation
import os

/// Banana Pi's model files on the Mac, kept by the app itself when the user chooses to download them.
///
/// The pinned files (`pi-local-model*.json`: repo, revision, each file's size and SHA-256) are checked
/// passively on launch via `refreshStatus()`. Downloads start only on explicit user action
/// (`startDownload()`), can be deferred (`deferDownload()`), cancelled mid-flight (`cancelDownload()`),
/// resumed across completed files, or removed (`removeModel()`). Until ready, Pi uses Apple's on-device
/// model. See docs/design/PI-LOCAL-MODEL.md.
@MainActor
final class LocalModel: ObservableObject {
    static let shared = LocalModel()

    static let didBecomeReady = Notification.Name("BananaLocalModelDidBecomeReady")
    static let didRemoveModel = Notification.Name("BananaLocalModelDidRemoveModel")
    static let didChangeSelection = Notification.Name("BananaLocalModelDidChangeSelection")

    struct ModelOption: Identifiable, Equatable {
        let id: String
        let title: String
        let tier: MacInferenceTier?
        let totalBytes: Int64?
        let isDownloaded: Bool
    }

    enum State: Equatable {
        case missing
        case downloading(received: Int64, total: Int64)
        case verifying
        case ready
        case failed(String)
    }

    typealias Manifest = PinnedModelFiles.Manifest
    typealias FileDownloader = @Sendable (URL, @escaping @Sendable (Int64) -> Void) async throws -> (URL, Int)
    typealias DiskCapacityProvider = @Sendable (URL) -> Int64?

    @Published private(set) var state: State = .missing
    @Published private(set) var completedBytes: Int64 = 0
    @Published private(set) var isDeferred: Bool = false
    @Published private(set) var preferredChoiceID: String = LocalModelSelectionPolicy.automaticChoiceID
    @Published private(set) var tier: MacInferenceTier
    @Published private(set) var manifest: Manifest?

    private static let deferredRevisionKey = "localModel.deferredRevision"
    private static let preferredTierKey = "localModel.preferredTier"

    private let defaults: UserDefaults
    private let baseDirectory: URL
    private let downloadFile: FileDownloader
    private let availableCapacity: DiskCapacityProvider
    private let onRemoveBeforeDelete: @MainActor () -> Void

    private var downloadTask: Task<Void, Never>?
    private var removalTask: Task<Void, Never>?
    private var downloadGeneration: UInt64 = 0

    private convenience init() {
        let storedChoice = UserDefaults.standard.string(forKey: Self.preferredTierKey) ?? LocalModelSelectionPolicy.automaticChoiceID
        let hardwareTier = Self.currentTier
        let selectedTier = LocalModelSelectionPolicy.resolve(
            choiceID: storedChoice,
            physicalBytes: ProcessInfo.processInfo.physicalMemory,
            supportsLargeEngine: MacLocalInference.supportsMlxServe
        )
        let manifest = selectedTier.flatMap { Self.loadManifest(for: $0) }
        self.init(
            tier: selectedTier ?? hardwareTier,
            manifest: manifest,
            defaults: .standard,
            baseDirectory: Self.defaultBaseDirectory,
            downloadFile: Self.defaultDownloadFile,
            availableCapacity: Self.defaultAvailableCapacity,
            onRemoveBeforeDelete: { MacLocalInference.shared.clearConfiguration() }
        )
    }

    private static func loadManifest(for tier: MacInferenceTier) -> Manifest? {
        Bundle.main.url(forResource: tier.manifestResource, withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Manifest.self, from: $0) }
    }

    init(
        tier: MacInferenceTier,
        manifest: Manifest?,
        defaults: UserDefaults = .standard,
        baseDirectory: URL = LocalModel.defaultBaseDirectory,
        downloadFile: @escaping FileDownloader = LocalModel.defaultDownloadFile,
        availableCapacity: @escaping DiskCapacityProvider = LocalModel.defaultAvailableCapacity,
        onRemoveBeforeDelete: @escaping @MainActor () -> Void = {}
    ) {
        self.tier = tier
        self.manifest = manifest
        self.defaults = defaults
        self.baseDirectory = baseDirectory
        self.downloadFile = downloadFile
        self.availableCapacity = availableCapacity
        self.onRemoveBeforeDelete = onRemoveBeforeDelete
        let storedChoice = defaults.string(forKey: Self.preferredTierKey) ?? LocalModelSelectionPolicy.automaticChoiceID
        let normalizedChoice = storedChoice.isEmpty ? LocalModelSelectionPolicy.automaticChoiceID : storedChoice
        self.preferredChoiceID = normalizedChoice
        if let manifest {
            self.isDeferred = LocalModelDownloadPolicy.isDeferred(
                revision: manifest.revision,
                storedDeferredRevision: defaults.string(forKey: Self.deferredRevisionKey)
            )
        }
        refreshStatus()
    }

    nonisolated private static var defaultBaseDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    nonisolated private static let defaultDownloadFile: FileDownloader = { url, report in
        let progress = DownloadProgress(minInterval: .milliseconds(250), report: report)
        let (temporary, response) = try await URLSession.shared.download(from: url, delegate: progress)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (temporary, status)
    }

    nonisolated private static let defaultAvailableCapacity: DiskCapacityProvider = { url in
        let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let plain = values?.volumeAvailableCapacity {
            return Int64(plain)
        }
        return nil
    }

    /// Selects the single resident model tier from installed RAM (32 GiB+ `.large`, 24 GiB `.medium`,
    /// otherwise `.compact`) when macOS 26.2+ and the bundled `mlx-serve` support it.
    static var currentTier: MacInferenceTier {
        .select(physicalBytes: ProcessInfo.processInfo.physicalMemory,
                supportsLargeEngine: MacLocalInference.supportsMlxServe)
    }

    var isReady: Bool { state == .ready }

    var isActive: Bool {
        switch state {
        case .downloading, .verifying: return true
        default: return false
        }
    }

    var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    var totalBytes: Int64 { manifest?.totalBytes ?? 0 }

    var remainingBytes: Int64 { max(0, totalBytes - completedBytes) }

    var hasPartialDownload: Bool { !isReady && completedBytes > 0 && remainingBytes > 0 }

    var showsInlineBanner: Bool {
        guard manifest != nil else { return false }
        return LocalModelDownloadPolicy.shouldShowInlineOffer(
            isReady: isReady,
            isActive: isActive,
            isFailed: isFailed,
            isDeferred: isDeferred
        )
    }

    var availableOptions: [ModelOption] {
        let hardware = Self.currentTier
        let eligible = MacInferenceTier.eligibleTiers(
            physicalBytes: ProcessInfo.processInfo.physicalMemory,
            supportsLargeEngine: MacLocalInference.supportsMlxServe
        )
        var options: [ModelOption] = [
            ModelOption(
                id: LocalModelSelectionPolicy.automaticChoiceID,
                title: "Automatic (\(hardware.title))",
                tier: hardware,
                totalBytes: nil,
                isDownloaded: false
            ),
        ]
        for candidate in eligible {
            let loaded = Self.loadManifest(for: candidate)
            let downloaded = loaded.map { PinnedModelFiles.isChecked($0, in: PinnedModelFiles.folder(for: $0, base: baseDirectory)) } ?? false
            options.append(ModelOption(
                id: candidate.rawValue,
                title: candidate.title,
                tier: candidate,
                totalBytes: loaded?.totalBytes,
                isDownloaded: downloaded
            ))
        }
        options.append(ModelOption(
            id: LocalModelSelectionPolicy.appleChoiceID,
            title: "Apple Intelligence",
            tier: nil,
            totalBytes: nil,
            isDownloaded: true
        ))
        return options
    }

    func selectChoice(_ choiceID: String) {
        let normalized = choiceID.isEmpty ? LocalModelSelectionPolicy.automaticChoiceID : choiceID
        guard normalized != preferredChoiceID else { return }
        cancelDownload()
        onRemoveBeforeDelete()
        defaults.set(normalized, forKey: Self.preferredTierKey)
        preferredChoiceID = normalized
        let resolvedTier = LocalModelSelectionPolicy.resolve(
            choiceID: normalized,
            physicalBytes: ProcessInfo.processInfo.physicalMemory,
            supportsLargeEngine: MacLocalInference.supportsMlxServe
        )
        tier = resolvedTier ?? Self.currentTier
        manifest = resolvedTier.flatMap { Self.loadManifest(for: $0) }
        isDeferred = manifest.map {
            LocalModelDownloadPolicy.isDeferred(revision: $0.revision, storedDeferredRevision: defaults.string(forKey: Self.deferredRevisionKey))
        } ?? false
        completedBytes = 0
        state = .missing
        refreshStatus()
        NotificationCenter.default.post(name: Self.didChangeSelection, object: self)
    }

    /// Checks whether the pinned files are already present and stamped on disk without starting any download.
    func refreshStatus() {
        guard let manifest else {
            completedBytes = 0
            if state != .missing { state = .missing }
            return
        }
        guard !isActive else { return }
        if removalTask != nil {
            completedBytes = 0
            if state != .missing { state = .missing }
            return
        }
        let folder = PinnedModelFiles.folder(for: manifest, base: baseDirectory)
        let wasReady = isReady
        if PinnedModelFiles.isChecked(manifest, in: folder) {
            completedBytes = manifest.totalBytes
            state = .ready
            if !wasReady {
                NotificationCenter.default.post(name: Self.didBecomeReady, object: self)
            }
        } else {
            completedBytes = LocalModelDownloadPolicy.completedBytes(manifest, in: folder)
            if wasReady { state = .missing }
        }
    }

    /// Starts or resumes downloading the pinned model files after explicit user confirmation.
    func startDownload() {
        guard let manifest, !isActive, !isReady else { return }
        defaults.removeObject(forKey: Self.deferredRevisionKey)
        isDeferred = false
        let folder = PinnedModelFiles.folder(for: manifest, base: baseDirectory)
        if removalTask == nil, PinnedModelFiles.isChecked(manifest, in: folder) {
            completedBytes = manifest.totalBytes
            state = .ready
            NotificationCenter.default.post(name: Self.didBecomeReady, object: self)
            return
        }
        let alreadyDone = removalTask == nil ? LocalModelDownloadPolicy.completedBytes(manifest, in: folder) : 0
        completedBytes = alreadyDone
        downloadGeneration &+= 1
        let generation = downloadGeneration
        state = .downloading(received: alreadyDone, total: manifest.totalBytes)
        downloadTask = Task { [weak self] in
            await self?.prepare(manifest, generation: generation)
        }
    }

    /// Cancels an active download or verification, keeping any already-completed files on disk for later resume.
    func cancelDownload() {
        downloadGeneration &+= 1
        downloadTask?.cancel()
        downloadTask = nil
        if let manifest, removalTask == nil {
            let folder = PinnedModelFiles.folder(for: manifest, base: baseDirectory)
            completedBytes = LocalModelDownloadPolicy.completedBytes(manifest, in: folder)
        } else {
            completedBytes = 0
        }
        if !isReady { state = .missing }
    }

    /// Dismisses the inline download offer for the current model revision until the user starts it in Settings.
    func deferDownload() {
        guard let manifest else { return }
        defaults.set(manifest.revision, forKey: Self.deferredRevisionKey)
        isDeferred = true
        if isFailed { state = .missing }
    }

    /// Stops any worker using the model, cancels downloads, and deletes the downloaded files from disk.
    func removeModel() {
        guard let manifest else { return }
        cancelDownload()
        onRemoveBeforeDelete()
        completedBytes = 0
        state = .missing
        NotificationCenter.default.post(name: Self.didRemoveModel, object: self)
        let folder = PinnedModelFiles.folder(for: manifest, base: baseDirectory)
        removalTask?.cancel()
        removalTask = Task { [weak self] in
            await Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: folder)
            }.value
            guard let self else { return }
            self.removalTask = nil
            self.refreshStatus()
        }
    }

    /// Truthful one-line summary for Settings.
    var statusLine: String {
        guard let manifest else { return "Apple Intelligence · on this Mac" }
        let name = manifest.name
        switch state {
        case .missing:
            if hasPartialDownload {
                return "\(name) · \(LocalModelDownloadPolicy.formatGigabytes(remainingBytes)) GB left"
            }
            return "\(name) · \(LocalModelDownloadPolicy.formatGigabytes(totalBytes)) GB"
        case .downloading(let received, let total):
            return "Downloading \(name) · \(LocalModelDownloadPolicy.formatGigabytes(received)) of \(LocalModelDownloadPolicy.formatGigabytes(total)) GB"
        case .verifying:
            return "Checking \(name)…"
        case .ready:
            return "\(name) · on this Mac"
        case .failed(let reason):
            return "\(name) couldn’t be set up: \(reason)"
        }
    }

    // MARK: - The files

    private func prepare(_ manifest: Manifest, generation: UInt64) async {
        await removalTask?.value
        guard !Task.isCancelled, downloadGeneration == generation else { return }
        let folder = PinnedModelFiles.folder(for: manifest, base: baseDirectory)
        let remaining = LocalModelDownloadPolicy.remainingBytes(manifest, in: folder)
        completedBytes = max(0, manifest.totalBytes - remaining)

        let base = baseDirectory
        let capacityCheck = availableCapacity
        let available = await Task.detached(priority: .utility) { capacityCheck(base) }.value
        guard !Task.isCancelled, downloadGeneration == generation else { return }
        guard LocalModelDownloadPolicy.hasSufficientDiskSpace(availableBytes: available, remainingBytes: remaining) else {
            let needed = LocalModelDownloadPolicy.formatGigabytes(LocalModelDownloadPolicy.requiredFreeBytes(remainingBytes: remaining))
            downloadTask = nil
            state = .failed("Not enough free disk space (needs \(needed) GB).")
            return
        }

        do {
            try await Task.detached(priority: .utility) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }.value
            guard !Task.isCancelled, downloadGeneration == generation else { throw CancellationError() }

            if PinnedModelFiles.isChecked(manifest, in: folder) {
                downloadTask = nil
                completedBytes = manifest.totalBytes
                state = .ready
                NotificationCenter.default.post(name: Self.didBecomeReady, object: self)
                return
            }

            try await download(manifest, into: folder, generation: generation)
            guard !Task.isCancelled, downloadGeneration == generation else { throw CancellationError() }

            state = .verifying
            try await PinnedModelFiles.verify(manifest, in: folder)
            try await Task.detached(priority: .utility) {
                try PinnedModelFiles.stamp(manifest, in: folder)
            }.value
            guard !Task.isCancelled, downloadGeneration == generation else { throw CancellationError() }

            downloadTask = nil
            completedBytes = manifest.totalBytes
            state = .ready
            NotificationCenter.default.post(name: Self.didBecomeReady, object: self)
        } catch let error where error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
            guard downloadGeneration == generation else { return }
            downloadTask = nil
            completedBytes = LocalModelDownloadPolicy.completedBytes(manifest, in: folder)
            state = .missing
        } catch {
            guard downloadGeneration == generation else { return }
            downloadTask = nil
            completedBytes = LocalModelDownloadPolicy.completedBytes(manifest, in: folder)
            state = .failed(error.localizedDescription)
        }
    }

    private func download(_ manifest: Manifest, into folder: URL, generation: UInt64) async throws {
        let total = manifest.totalBytes
        var done = LocalModelDownloadPolicy.completedBytes(manifest, in: folder)
        completedBytes = done
        state = .downloading(received: done, total: total)

        for (name, file) in manifest.files.sorted(by: { $0.value.bytes < $1.value.bytes }) {
            try Task.checkCancellation()
            let target = folder.appendingPathComponent(name)
            guard PinnedModelFiles.size(of: target) != file.bytes else { continue }
            guard let url = URL(string: "https://huggingface.co/\(manifest.repo)/resolve/\(manifest.revision)/\(name)") else { continue }
            let base = done
            let (temporary, statusCode) = try await downloadFile(url) { [weak self] received in
                Task { @MainActor [weak self] in
                    guard let self, self.downloadGeneration == generation else { return }
                    self.state = .downloading(received: min(total, base + received), total: total)
                }
            }
            if Task.isCancelled || downloadGeneration != generation {
                try? FileManager.default.removeItem(at: temporary)
                throw CancellationError()
            }
            guard statusCode == 200 else {
                try? FileManager.default.removeItem(at: temporary)
                throw PinnedModelFailure("Hugging Face answered \(statusCode) for \(name)")
            }
            try await Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: temporary, to: target)
            }.value
            guard !Task.isCancelled, downloadGeneration == generation else { throw CancellationError() }
            done += file.bytes
            completedBytes = done
            state = .downloading(received: done, total: total)
        }
    }
}

/// Throttles per-chunk download progress callbacks off the main actor.
private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let throttle: OSAllocatedUnfairLock<LocalModelDownloadPolicy.ProgressThrottle>
    let report: @Sendable (Int64) -> Void

    init(minInterval: Duration = .milliseconds(250), report: @escaping @Sendable (Int64) -> Void) {
        self.throttle = OSAllocatedUnfairLock(initialState: LocalModelDownloadPolicy.ProgressThrottle(minInterval: minInterval))
        self.report = report
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let now = ContinuousClock.now
        let shouldSend = throttle.withLock {
            $0.shouldEmit(bytesWritten: totalBytesWritten, totalExpected: totalBytesExpectedToWrite, at: now)
        }
        if shouldSend { report(totalBytesWritten) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
#endif

#endif

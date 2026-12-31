#if BANANA_AI
#if os(macOS)
import Foundation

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
        let subscriptionProvider: SubscriptionCLIProvider?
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
    typealias FileDownloader = PinnedModelFiles.FileDownloader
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
            downloadFile: PinnedModelFiles.downloadFile,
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
        downloadFile: @escaping FileDownloader = PinnedModelFiles.downloadFile,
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

    var selectedSubscriptionProvider: SubscriptionCLIProvider? {
        LocalModelSelectionPolicy.subscriptionProvider(for: preferredChoiceID)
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
                subscriptionProvider: nil,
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
                subscriptionProvider: nil,
                totalBytes: loaded?.totalBytes,
                isDownloaded: downloaded
            ))
        }
        for provider in SubscriptionCLIProvider.allCases {
            let installed = MacSubscriptionInference.shared.availability(for: provider).isAvailable
            let modelName = MacSubscriptionInference.shared.resolvedModel(for: provider).displayName
            let displayTitle: String
            if !installed {
                displayTitle = provider.title
            } else if modelName.localizedCaseInsensitiveContains(provider.title) {
                displayTitle = modelName
            } else {
                displayTitle = "\(provider.title) \(modelName)"
            }
            options.append(ModelOption(
                id: provider.choiceID,
                title: displayTitle,
                tier: nil,
                subscriptionProvider: provider,
                totalBytes: nil,
                isDownloaded: installed
            ))
        }
        options.append(ModelOption(
            id: LocalModelSelectionPolicy.appleChoiceID,
            title: "Apple Intelligence",
            tier: nil,
            subscriptionProvider: nil,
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
        if LocalModelSelectionPolicy.subscriptionProvider(for: normalized) != nil {
            MacSubscriptionInference.shared.refreshAvailability()
        }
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
            if state == .missing, completedBytes == manifest.totalBytes { startDownload() }
        }
    }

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

    func deferDownload() {
        guard let manifest else { return }
        defaults.set(manifest.revision, forKey: Self.deferredRevisionKey)
        isDeferred = true
        if isFailed { state = .missing }
    }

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

    var statusLine: String {
        if let provider = selectedSubscriptionProvider {
            return MacSubscriptionInference.shared.statusLine(for: provider)
        }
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
        try await PinnedModelFiles.downloadMissing(manifest, in: folder, fetch: downloadFile) { [weak self] received in
            Task { @MainActor [weak self] in
                guard let self, self.downloadGeneration == generation,
                      case .downloading(let current, _) = self.state, current < received else { return }
                self.state = .downloading(received: received, total: total)
            }
        } completed: { done in
            try await MainActor.run {
                guard !Task.isCancelled, self.downloadGeneration == generation else { throw CancellationError() }
                self.completedBytes = done
                self.state = .downloading(received: done, total: total)
            }
        }
    }
}
#endif
#endif

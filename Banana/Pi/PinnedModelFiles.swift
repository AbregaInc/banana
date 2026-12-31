import CryptoKit
import Foundation
import os

protocol PinnedModelManifest: Sendable {
    var repo: String { get }
    var revision: String { get }
    var files: [String: PinnedModelFiles.Manifest.File] { get }
}

extension PinnedModelManifest {
    var totalBytes: Int64 { files.values.reduce(0) { $0 + $1.bytes } }
}

enum PinnedModelFiles {
    struct Manifest: Decodable, PinnedModelManifest {
        struct File: Decodable { let bytes: Int64; let sha256: String }
        struct Profile: Decodable {
            let modelId: String
            let serverModel: String
            let name: String
            let port: Int
            var macWorkerPort: Int {
                #if PI_DEVELOPMENT
                port
                #elseif BANANA_DEVELOPMENT
                41794
                #elseif BANANA_BETA
                41793
                #else
                41792
                #endif
            }
            let contextWindow: Int
            let maxTokens: Int
            let thinkingLevel: String
            let promptCacheGiB: Double?
            let directToolUse: Bool?
        }
        let repo: String
        let revision: String
        let files: [String: File]
        let profile: Profile
        var name: String { profile.name }
    }

    static func folder(for manifest: some PinnedModelManifest, base: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) -> URL {
        let name = manifest.repo.split(separator: "/").last.map(String.init) ?? "model"
        return base.appending(path: "Banana Pi/Models/\(name)@\(manifest.revision.prefix(12))", directoryHint: .isDirectory)
    }

    static func isChecked(_ manifest: some PinnedModelManifest, in folder: URL) -> Bool {
        guard let stamp = try? String(contentsOf: folder.appending(path: ".checked"), encoding: .utf8),
              stamp == manifest.revision else { return false }
        return manifest.files.allSatisfy { name, file in size(of: folder.appending(path: name)) == file.bytes }
    }

    static func stamp(_ manifest: some PinnedModelManifest, in folder: URL) throws {
        try Data(manifest.revision.utf8).write(to: folder.appending(path: ".checked"), options: .atomic)
    }

    static func verify(_ manifest: some PinnedModelManifest, in folder: URL) async throws {
        let worker = Task.detached(priority: .utility) {
            for (name, file) in manifest.files {
                try Task.checkCancellation()
                let url = folder.appending(path: name)
                guard size(of: url) == file.bytes else { throw PinnedModelFailure("\(name) is incomplete") }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                var hasher = SHA256()
                while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
                    try Task.checkCancellation()
                    hasher.update(data: chunk)
                }
                let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                guard digest == file.sha256 else {
                    try? FileManager.default.removeItem(at: url)
                    throw PinnedModelFailure("\(name) didn’t match its checksum")
                }
            }
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    typealias FileDownloader = @Sendable (URL, @escaping @Sendable (Int64) -> Void) async throws -> (URL, Int)

    static func downloadMissing(_ manifest: some PinnedModelManifest, in folder: URL, fetch: FileDownloader,
                                report: @escaping @Sendable (Int64) -> Void,
                                completed: @Sendable (Int64) async throws -> Void = { _ in }) async throws {
        try Task.checkCancellation()
        let storage = FileManager.default
        let stamp = folder.appending(path: ".checked")
        if storage.fileExists(atPath: stamp.path(percentEncoded: false)) { try storage.removeItem(at: stamp) }
        var done = LocalModelDownloadPolicy.completedBytes(manifest, in: folder)
        report(done)
        for (name, file) in manifest.files.sorted(by: { $0.value.bytes < $1.value.bytes }) {
            try Task.checkCancellation()
            let target = folder.appending(path: name)
            guard size(of: target) != file.bytes else { continue }
            let url = URL(string: "https://huggingface.co")!.appending(path: "\(manifest.repo)/resolve/\(manifest.revision)/\(name)")
            let base = done
            let (temporary, status) = try await fetch(url) { report(base + min($0, file.bytes)) }
            defer { try? storage.removeItem(at: temporary) }
            try Task.checkCancellation()
            guard status == 200 else { throw PinnedModelFailure("Hugging Face answered \(status) for \(name)") }
            guard size(of: temporary) == file.bytes else {
                throw PinnedModelFailure("\(name) is incomplete")
            }
            try storage.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if storage.fileExists(atPath: target.path(percentEncoded: false)) { try storage.removeItem(at: target) }
            try storage.moveItem(at: temporary, to: target)
            done += file.bytes
            try await completed(done)
            report(done)
        }
    }

    static let downloadFile: FileDownloader = { url, report in
        let progress = DownloadProgress(minInterval: .milliseconds(250), report: report)
        let (temporary, response) = try await URLSession.shared.download(from: url, delegate: progress)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (temporary, status)
    }

    static func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? NSNumber)?.int64Value
    }
}

struct PinnedModelFailure: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum MacInferenceTier: String, Equatable, CaseIterable, Sendable {
    case compact
    case medium
    case large

    static let mediumMemoryThreshold: UInt64 = 24 << 30
    static let largeMemoryThreshold: UInt64 = 32 << 30

    static func select(physicalBytes: UInt64, supportsLargeEngine: Bool) -> Self {
        guard supportsLargeEngine else { return .compact }
        if physicalBytes >= largeMemoryThreshold { return .large }
        if physicalBytes >= mediumMemoryThreshold { return .medium }
        return .compact
    }

    static func eligibleTiers(physicalBytes: UInt64, supportsLargeEngine: Bool) -> [MacInferenceTier] {
        switch select(physicalBytes: physicalBytes, supportsLargeEngine: supportsLargeEngine) {
        case .large: [.large, .medium, .compact]
        case .medium: [.medium, .compact]
        case .compact: [.compact]
        }
    }

    var title: String {
        switch self {
        case .compact: "Qwen3.5 4B"
        case .medium: "Nemotron 3.5 Bolt E4B"
        case .large: "Gemma 4 26B"
        }
    }

    var manifestResource: String {
        switch self {
        case .compact: "pi-local-model"
        case .medium: "pi-local-model-nemotron"
        case .large: "pi-local-model-gemma"
        }
    }
}

enum LocalModelSelectionPolicy {
    static let automaticChoiceID = "auto"
    static let appleChoiceID = "apple"

    static func subscriptionProvider(for choiceID: String?) -> SubscriptionCLIProvider? {
        SubscriptionCLIProvider.from(choiceID: choiceID)
    }

    static func resolve(choiceID: String?, physicalBytes: UInt64, supportsLargeEngine: Bool) -> MacInferenceTier? {
        let eligible = MacInferenceTier.eligibleTiers(physicalBytes: physicalBytes, supportsLargeEngine: supportsLargeEngine)
        guard let choiceID, !choiceID.isEmpty, choiceID != automaticChoiceID else {
            return eligible.first
        }
        if choiceID == appleChoiceID || subscriptionProvider(for: choiceID) != nil { return nil }
        if let requested = MacInferenceTier(rawValue: choiceID), eligible.contains(requested) {
            return requested
        }
        return eligible.first
    }
}

enum LocalModelDownloadPolicy {
    static let requiredHeadroomBytes: Int64 = 2 << 30

    static func completedBytes(_ manifest: some PinnedModelManifest, in folder: URL) -> Int64 {
        manifest.files.reduce(0) { sum, entry in
            PinnedModelFiles.size(of: folder.appending(path: entry.key)) == entry.value.bytes
                ? sum + entry.value.bytes : sum
        }
    }

    static func remainingBytes(_ manifest: some PinnedModelManifest, in folder: URL) -> Int64 {
        max(0, manifest.totalBytes - completedBytes(manifest, in: folder))
    }

    static func requiredFreeBytes(remainingBytes: Int64) -> Int64 {
        max(0, remainingBytes) + requiredHeadroomBytes
    }

    static func hasSufficientDiskSpace(availableBytes: Int64?, remainingBytes: Int64) -> Bool {
        guard let availableBytes else { return true }
        return availableBytes >= requiredFreeBytes(remainingBytes: remainingBytes)
    }

    static func isDeferred(revision: String, storedDeferredRevision: String?) -> Bool {
        storedDeferredRevision == revision
    }

    static func shouldShowInlineOffer(isReady: Bool, isActive: Bool, isFailed: Bool, isDeferred: Bool) -> Bool {
        if isReady { return false }
        if isActive || isFailed { return true }
        return !isDeferred
    }

    static func formatGigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f", Double(max(0, bytes)) / 1_000_000_000)
    }

    struct ProgressThrottle: Sendable {
        let minInterval: Duration
        private var lastEmit: ContinuousClock.Instant?
        private var lastBytes: Int64 = -1

        init(minInterval: Duration = .milliseconds(250)) {
            self.minInterval = minInterval
        }

        mutating func shouldEmit(bytesWritten: Int64, totalExpected: Int64, at now: ContinuousClock.Instant) -> Bool {
            guard bytesWritten != lastBytes else { return false }
            let isCompletion = totalExpected > 0 && bytesWritten >= totalExpected
            if !isCompletion, let lastEmit, lastEmit.duration(to: now) < minInterval {
                return false
            }
            lastEmit = now
            lastBytes = bytesWritten
            return true
        }
    }
}

private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let throttle: OSAllocatedUnfairLock<LocalModelDownloadPolicy.ProgressThrottle>
    let report: @Sendable (Int64) -> Void

    init(minInterval: Duration = .milliseconds(250), report: @escaping @Sendable (Int64) -> Void) {
        self.throttle = OSAllocatedUnfairLock(initialState: LocalModelDownloadPolicy.ProgressThrottle(minInterval: minInterval))
        self.report = report
    }

    private var observation: NSKeyValueObservation?

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.observe(\.countOfBytesReceived, options: .new) { [weak self] task, _ in
            guard let self else { return }
            let received = task.countOfBytesReceived
            let expected = task.countOfBytesExpectedToReceive
            let now = ContinuousClock.now
            let shouldSend = self.throttle.withLock {
                $0.shouldEmit(bytesWritten: received, totalExpected: expected, at: now)
            }
            if shouldSend { self.report(received) }
        }
    }
}

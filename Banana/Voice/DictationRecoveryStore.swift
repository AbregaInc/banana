#if BANANA_FEATURE_VOICE
import AVFoundation
import Combine
import Foundation

struct FailedDictation: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let startedAt: Date
    let durationSeconds: TimeInterval
    let failureMessage: String
    let partialTranscript: String?
    let hints: [String]
}

struct DictationRecoveryRetryGuard: Equatable, Sendable {
    private(set) var retryingIDs: Set<UUID> = []

    func isRetrying(_ id: UUID) -> Bool {
        retryingIDs.contains(id)
    }

    mutating func begin(_ id: UUID) -> Bool {
        retryingIDs.insert(id).inserted
    }

    mutating func finish(_ id: UUID) {
        retryingIDs.remove(id)
    }
}

@MainActor
final class DictationRecoveryStore: ObservableObject {
    typealias Transcriber = @Sendable (_ url: URL, _ hints: [String]) async throws -> String

    static let shared = DictationRecoveryStore()
    static let maxRetainedCount = 10
    static let minimumDurationSeconds: TimeInterval = 0.3

    @Published private(set) var failedDictations: [FailedDictation] = []

    @Published private(set) var retryGuard = DictationRecoveryRetryGuard()

    func beginRetry(_ id: UUID) -> Bool {
        record(for: id) != nil && retryGuard.begin(id)
    }

    func endRetry(_ id: UUID) {
        retryGuard.finish(id)
    }

    let directory: URL
    private let transcriber: Transcriber

    init(
        directory: URL? = nil,
        transcriber: @escaping Transcriber = { url, hints in
            try await DictationModel.shared.transcribe(url, hints: hints)
        }
    ) {
        self.transcriber = transcriber
        if let directory {
            self.directory = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.directory = appSupport.appending(path: "DictationRecovery", directoryHint: .isDirectory)
        }
        loadExisting()
    }

    func record(for id: UUID) -> FailedDictation? {
        failedDictations.first { $0.id == id }
    }

    func audioURL(for record: FailedDictation) -> URL {
        sessionDirectory(for: record.id).appending(path: "audio.wav")
    }

    @discardableResult
    func save(
        wavURL: URL,
        startedAt: Date = Date(),
        durationSeconds: TimeInterval? = nil,
        failureMessage: String,
        partialTranscript: String? = nil,
        hints: [String] = []
    ) -> FailedDictation? {
        guard FileManager.default.fileExists(atPath: wavURL.path(percentEncoded: false)) else { return nil }
        let measuredDuration = durationSeconds ?? Self.wavDuration(at: wavURL)
        guard measuredDuration > Self.minimumDurationSeconds else { return nil }

        let id = UUID()
        let folder = sessionDirectory(for: id)
        let destAudio = folder.appending(path: "audio.wav")
        let manifestURL = folder.appending(path: "manifest.json")

        let trimmedPartial = partialTranscript?.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = FailedDictation(
            id: id,
            startedAt: startedAt,
            durationSeconds: measuredDuration,
            failureMessage: failureMessage,
            partialTranscript: trimmedPartial?.isEmpty == false ? trimmedPartial : nil,
            hints: hints
        )

        do {
            Self.ensureExcludedDirectory(directory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            Self.excludeFromBackup(folder)
            if FileManager.default.fileExists(atPath: destAudio.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: destAudio)
            }
            try FileManager.default.copyItem(at: wavURL, to: destAudio)
            Self.excludeFromBackup(destAudio)

            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(item)
            try data.write(to: manifestURL, options: .atomic)
            Self.excludeFromBackup(manifestURL)

            failedDictations.insert(item, at: 0)
            pruneExcess()
            return item
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }

    func discard(_ id: UUID) {
        failedDictations.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: sessionDirectory(for: id))
    }

    func transcribe(_ id: UUID) async throws -> String {
        guard let item = record(for: id) else { throw VoiceFailure.empty }
        let url = audioURL(for: item)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            discard(id)
            throw VoiceFailure.empty
        }
        let text = try await transcriber(url, item.hints)
        try Task.checkCancellation()
        guard record(for: id) != nil else { throw VoiceFailure.empty }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw VoiceFailure.empty }
        return cleaned
    }

    func clearAll() {
        let ids = failedDictations.map(\.id)
        failedDictations.removeAll()
        for id in ids {
            try? FileManager.default.removeItem(at: sessionDirectory(for: id))
        }
    }

    private func sessionDirectory(for id: UUID) -> URL {
        directory.appending(path: id.uuidString.lowercased(), directoryHint: .isDirectory)
    }

    private func pruneExcess() {
        guard failedDictations.count > Self.maxRetainedCount else { return }
        let overflow = Array(failedDictations.dropFirst(Self.maxRetainedCount))
        failedDictations = Array(failedDictations.prefix(Self.maxRetainedCount))
        for item in overflow {
            try? FileManager.default.removeItem(at: sessionDirectory(for: item.id))
        }
    }

    private func loadExisting() {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var loaded: [FailedDictation] = []

        for entry in entries {
            let manifestURL = entry.appending(path: "manifest.json")
            let audioURL = entry.appending(path: "audio.wav")
            guard FileManager.default.fileExists(atPath: audioURL.path(percentEncoded: false)),
                  let data = try? Data(contentsOf: manifestURL),
                  let item = try? decoder.decode(FailedDictation.self, from: data) else {
                try? FileManager.default.removeItem(at: entry)
                continue
            }
            loaded.append(item)
        }

        failedDictations = loaded.sorted { $0.startedAt > $1.startedAt }
        pruneExcess()
    }

    private static func wavDuration(at url: URL) -> TimeInterval {
        guard let file = try? AVAudioFile(forReading: url),
              file.processingFormat.sampleRate > 0 else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    private static func ensureExcludedDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        excludeFromBackup(url)
    }

    private static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try? target.setResourceValues(values)
    }
}
#endif

#if !BANANA_PUBLIC
import CryptoKit
import Foundation

struct MailVoiceAdapterRecord: Codable, Equatable, Sendable {
    let id: String
    let relativePath: String
    let baseModelID: String
    let baseRevision: String
    let trainedAtMillis: Int64
    let sampleCount: Int
    let sftExamples: Int
    let adapterDigest: String
    let validated: Bool
    let validationSummary: String?
    let accounts: [String]
}

struct MailVoiceAdapterState: Codable, Equatable, Sendable {
    var enabled: Bool = true
    var active: MailVoiceAdapterRecord? = nil
    var lastAttemptAtMillis: Int64? = nil
    var lastError: String? = nil
    var failedAdapterDigest: String? = nil

    init(
        enabled: Bool = true,
        active: MailVoiceAdapterRecord? = nil,
        lastAttemptAtMillis: Int64? = nil,
        lastError: String? = nil,
        failedAdapterDigest: String? = nil
    ) {
        self.enabled = enabled
        self.active = active
        self.lastAttemptAtMillis = lastAttemptAtMillis
        self.lastError = lastError
        self.failedAdapterDigest = failedAdapterDigest
    }
}

struct MailVoiceAdapterSelection: Equatable, Sendable {
    let directory: URL
    let digest: String
    let record: MailVoiceAdapterRecord
}

enum MailVoiceAdapterValidationError: Error, Equatable {
    case missingWeights
    case emptyWeights
    case oversizedWeights
    case missingConfig
    case invalidConfig
    case invalidAdapterID
}

struct MailVoiceAdapterStore: Sendable {
    static let maxAdapterBytes: Int64 = 256 * 1024 * 1024
    static let minimumTrainingPairs = 40
    static let maxTrainingPairs = 360

    let baseDirectory: URL

    init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory
    }

    var metadataURL: URL {
        baseDirectory.appendingPathComponent("metadata.json", isDirectory: false)
    }

    var adaptersDirectory: URL {
        baseDirectory.appendingPathComponent("adapters", isDirectory: true)
    }

    var stagingDirectory: URL {
        baseDirectory.appendingPathComponent("staging", isDirectory: true)
    }

    static func validateAdapterDirectory(_ directory: URL, maxBytes: Int64 = maxAdapterBytes) throws -> String {
        let fm = FileManager.default
        let weightsURL = directory.appendingPathComponent("adapters.safetensors", isDirectory: false)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: weightsURL.path, isDirectory: &isDir), !isDir.boolValue else {
            throw MailVoiceAdapterValidationError.missingWeights
        }
        guard let attrs = try? fm.attributesOfItem(atPath: weightsURL.path),
              let byteSize = (attrs[.size] as? NSNumber)?.int64Value,
              byteSize > 0 else {
            throw MailVoiceAdapterValidationError.emptyWeights
        }
        guard byteSize <= maxBytes else {
            throw MailVoiceAdapterValidationError.oversizedWeights
        }

        let configURL = directory.appendingPathComponent("adapter_config.json", isDirectory: false)
        isDir = false
        guard fm.fileExists(atPath: configURL.path, isDirectory: &isDir), !isDir.boolValue else {
            throw MailVoiceAdapterValidationError.missingConfig
        }
        let configData: Data
        do {
            configData = try Data(contentsOf: configURL)
        } catch {
            throw MailVoiceAdapterValidationError.missingConfig
        }
        guard let json = try? JSONSerialization.jsonObject(with: configData) as? [String: Any],
              let fineTuneType = (json["fine_tune_type"] as? String)?.lowercased(),
              fineTuneType == "lora",
              let rawNumLayers = json["num_layers"],
              !(rawNumLayers is Bool),
              let numLayers = (rawNumLayers as? NSNumber)?.intValue,
              numLayers > 0,
              let params = json["lora_parameters"] as? [String: Any],
              let rawRank = params["rank"],
              !(rawRank is Bool),
              let rank = (rawRank as? NSNumber)?.intValue,
              rank > 0 else {
            throw MailVoiceAdapterValidationError.invalidConfig
        }

        var hasher = SHA256()
        let handle = try FileHandle(forReadingFrom: weightsURL)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        hasher.update(data: Data([0]))
        hasher.update(data: configData)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func loadState() -> MailVoiceAdapterState {
        guard let data = try? Data(contentsOf: metadataURL),
              let decoded = try? JSONDecoder().decode(MailVoiceAdapterState.self, from: data) else {
            return MailVoiceAdapterState()
        }
        return decoded
    }

    func saveState(_ state: MailVoiceAdapterState) throws {
        try ensureBaseDirectoryExists()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        var data = try encoder.encode(state)
        data.append(0x0A)
        try data.write(to: metadataURL, options: .atomic)
    }

    func resolveSafeDirectory(relativePath: String) -> URL? {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.hasPrefix("~") else {
            return nil
        }
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        let resolvedBase = baseDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let basePrefix = resolvedBase.path.hasSuffix("/") ? resolvedBase.path : resolvedBase.path + "/"
        var candidate = resolvedBase
        for part in parts {
            candidate.appendPathComponent(part, isDirectory: true)
        }
        let resolvedCandidate = candidate.standardizedFileURL.resolvingSymlinksInPath()
        guard resolvedCandidate.path.hasPrefix(basePrefix) else {
            return nil
        }
        return resolvedCandidate
    }

    func activeSelection(forModelID modelID: String, revision: String) -> MailVoiceAdapterSelection? {
        let state = loadState()
        guard state.enabled,
              let record = state.active,
              record.validated,
              record.baseModelID == modelID,
              record.baseRevision == revision,
              state.failedAdapterDigest != record.adapterDigest,
              let directory = resolveSafeDirectory(relativePath: record.relativePath) else {
            return nil
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDir),
              isDir.boolValue,
              let digest = try? Self.validateAdapterDirectory(directory),
              digest == record.adapterDigest else {
            return nil
        }
        return MailVoiceAdapterSelection(directory: directory, digest: digest, record: record)
    }

    @discardableResult
    func promoteVerifiedAdapter(from stagedDir: URL, record: MailVoiceAdapterRecord) throws -> MailVoiceAdapterRecord {
        guard Self.isValidAdapterID(record.id) else {
            throw MailVoiceAdapterValidationError.invalidAdapterID
        }
        let digest = try Self.validateAdapterDirectory(stagedDir)
        try ensureBaseDirectoryExists()
        let fm = FileManager.default
        try fm.createDirectory(at: adaptersDirectory, withIntermediateDirectories: true)
        let destination = adaptersDirectory.appendingPathComponent(record.id, isDirectory: true)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: stagedDir, to: destination)

        let promoted = MailVoiceAdapterRecord(
            id: record.id,
            relativePath: "adapters/\(record.id)",
            baseModelID: record.baseModelID,
            baseRevision: record.baseRevision,
            trainedAtMillis: record.trainedAtMillis,
            sampleCount: record.sampleCount,
            sftExamples: record.sftExamples,
            adapterDigest: digest,
            validated: true,
            validationSummary: record.validationSummary,
            accounts: record.accounts
        )
        var state = loadState()
        state.active = promoted
        state.lastAttemptAtMillis = promoted.trainedAtMillis
        state.lastError = nil
        state.failedAdapterDigest = nil
        try saveState(state)

        if let siblings = try? fm.contentsOfDirectory(at: adaptersDirectory, includingPropertiesForKeys: nil) {
            for entry in siblings where entry.lastPathComponent != record.id {
                try? fm.removeItem(at: entry)
            }
        }
        return promoted
    }

    func recordLoadFailure(digest: String, reason: String) throws {
        var state = loadState()
        state.failedAdapterDigest = digest
        state.lastError = Self.clipError(reason)
        try saveState(state)
    }

    func recordAttemptFailure(nowMillis: Int64, reason: String) throws {
        var state = loadState()
        state.lastAttemptAtMillis = nowMillis
        state.lastError = Self.clipError(reason)
        try saveState(state)
    }

    func setEnabled(_ enabled: Bool) throws {
        var state = loadState()
        state.enabled = enabled
        try saveState(state)
    }

    func resetAll() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: adaptersDirectory.path) {
            try fm.removeItem(at: adaptersDirectory)
        }
        if fm.fileExists(atPath: stagingDirectory.path) {
            try fm.removeItem(at: stagingDirectory)
        }
        try saveState(MailVoiceAdapterState())
    }

    private func ensureBaseDirectoryExists() throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var dir = baseDirectory
        try? dir.setResourceValues(values)
    }

    private static func isValidAdapterID(_ id: String) -> Bool {
        guard !id.isEmpty, id != ".", id != "..", id.count <= 128 else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "-" || scalar == "_" || scalar == "."
        }
    }

    private static func clipError(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 200 { return trimmed }
        return String(trimmed.suffix(200))
    }
}
#endif

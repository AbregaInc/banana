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
    let account: String

    private enum CodingKeys: String, CodingKey {
        case id
        case relativePath
        case baseModelID
        case baseRevision
        case trainedAtMillis
        case sampleCount
        case sftExamples
        case adapterDigest
        case validated
        case validationSummary
        case account
        case accounts
    }

    init(
        id: String,
        relativePath: String,
        baseModelID: String,
        baseRevision: String,
        trainedAtMillis: Int64,
        sampleCount: Int,
        sftExamples: Int,
        adapterDigest: String,
        validated: Bool,
        validationSummary: String?,
        account: String
    ) {
        self.id = id
        self.relativePath = relativePath
        self.baseModelID = baseModelID
        self.baseRevision = baseRevision
        self.trainedAtMillis = trainedAtMillis
        self.sampleCount = sampleCount
        self.sftExamples = sftExamples
        self.adapterDigest = adapterDigest
        self.validated = validated
        self.validationSummary = validationSummary
        self.account = MailVoiceAdapterStore.normalizeAccount(account)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        relativePath = try container.decode(String.self, forKey: .relativePath)
        baseModelID = try container.decode(String.self, forKey: .baseModelID)
        baseRevision = try container.decode(String.self, forKey: .baseRevision)
        trainedAtMillis = try container.decode(Int64.self, forKey: .trainedAtMillis)
        sampleCount = try container.decode(Int.self, forKey: .sampleCount)
        sftExamples = try container.decode(Int.self, forKey: .sftExamples)
        adapterDigest = try container.decode(String.self, forKey: .adapterDigest)
        validated = try container.decode(Bool.self, forKey: .validated)
        validationSummary = try container.decodeIfPresent(String.self, forKey: .validationSummary)
        if let rawAccount = try container.decodeIfPresent(String.self, forKey: .account) {
            let normalized = MailVoiceAdapterStore.normalizeAccount(rawAccount)
            guard !normalized.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .account, in: container, debugDescription: "empty account")
            }
            account = normalized
        } else if let rawAccounts = try container.decodeIfPresent([String].self, forKey: .accounts) {
            let normalized = Array(Set(rawAccounts.map(MailVoiceAdapterStore.normalizeAccount).filter { !$0.isEmpty }))
            guard normalized.count == 1, let sole = normalized.first else {
                throw DecodingError.dataCorruptedError(forKey: .accounts, in: container, debugDescription: "single account required")
            }
            account = sole
        } else {
            throw DecodingError.keyNotFound(CodingKeys.account, DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "missing account"))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(relativePath, forKey: .relativePath)
        try container.encode(baseModelID, forKey: .baseModelID)
        try container.encode(baseRevision, forKey: .baseRevision)
        try container.encode(trainedAtMillis, forKey: .trainedAtMillis)
        try container.encode(sampleCount, forKey: .sampleCount)
        try container.encode(sftExamples, forKey: .sftExamples)
        try container.encode(adapterDigest, forKey: .adapterDigest)
        try container.encode(validated, forKey: .validated)
        try container.encodeIfPresent(validationSummary, forKey: .validationSummary)
        try container.encode(account, forKey: .account)
    }
}

struct MailVoiceAdapterState: Codable, Equatable, Sendable {
    var enabled: Bool = false
    var adaptersByAccount: [String: MailVoiceAdapterRecord] = [:]
    var failedDigestByAccount: [String: String] = [:]
    var lastAttemptAtMillisByAccount: [String: Int64] = [:]
    var lastErrorByAccount: [String: String] = [:]
    var pendingPurgeAtMillisByAccount: [String: Int64] = [:]
    var pendingPurgeAllAtMillis: Int64? = nil

    private enum CodingKeys: String, CodingKey {
        case enabled
        case adaptersByAccount
        case failedDigestByAccount
        case lastAttemptAtMillisByAccount
        case lastErrorByAccount
        case pendingPurgeAtMillisByAccount
        case pendingPurgeAllAtMillis
        case active
    }

    var hasAdapters: Bool {
        !adaptersByAccount.isEmpty
    }

    func activeAdapter(for account: String) -> MailVoiceAdapterRecord? {
        let normalized = MailVoiceAdapterStore.normalizeAccount(account)
        guard !normalized.isEmpty else { return nil }
        return adaptersByAccount[normalized]
    }

    init(
        enabled: Bool = false,
        adaptersByAccount: [String: MailVoiceAdapterRecord] = [:],
        failedDigestByAccount: [String: String] = [:],
        lastAttemptAtMillisByAccount: [String: Int64] = [:],
        lastErrorByAccount: [String: String] = [:],
        pendingPurgeAtMillisByAccount: [String: Int64] = [:],
        pendingPurgeAllAtMillis: Int64? = nil
    ) {
        self.enabled = enabled
        self.adaptersByAccount = Dictionary(uniqueKeysWithValues: adaptersByAccount.compactMap { key, value in
            let normalized = MailVoiceAdapterStore.normalizeAccount(key)
            guard !normalized.isEmpty else { return nil }
            return (normalized, value)
        })
        self.failedDigestByAccount = Self.normalizeMap(failedDigestByAccount)
        self.lastAttemptAtMillisByAccount = Self.normalizeMap(lastAttemptAtMillisByAccount)
        self.lastErrorByAccount = Dictionary(uniqueKeysWithValues: lastErrorByAccount.compactMap { key, value in
            let normalized = MailVoiceAdapterStore.normalizeAccount(key)
            guard !normalized.isEmpty else { return nil }
            return (normalized, MailVoiceAdapterStore.sanitizeErrorCode(value))
        })
        self.pendingPurgeAtMillisByAccount = Self.normalizeMap(pendingPurgeAtMillisByAccount)
        self.pendingPurgeAllAtMillis = pendingPurgeAllAtMillis
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        let rawAdapters = (try? container.decodeIfPresent([String: MailVoiceAdapterRecord].self, forKey: .adaptersByAccount)) ?? [:]
        var normalizedAdapters: [String: MailVoiceAdapterRecord] = [:]
        for (key, value) in rawAdapters {
            let normalizedKey = MailVoiceAdapterStore.normalizeAccount(key)
            if !normalizedKey.isEmpty, normalizedKey == MailVoiceAdapterStore.normalizeAccount(value.account) {
                normalizedAdapters[normalizedKey] = value
            }
        }
        if normalizedAdapters.isEmpty,
           let legacy = try? container.decodeIfPresent(MailVoiceAdapterRecord.self, forKey: .active),
           !legacy.account.isEmpty {
            normalizedAdapters[legacy.account] = legacy
        }
        adaptersByAccount = normalizedAdapters
        failedDigestByAccount = Self.normalizeMap((try? container.decodeIfPresent([String: String].self, forKey: .failedDigestByAccount)) ?? [:])
        lastAttemptAtMillisByAccount = Self.normalizeMap((try? container.decodeIfPresent([String: Int64].self, forKey: .lastAttemptAtMillisByAccount)) ?? [:])
        let rawErrors = (try? container.decodeIfPresent([String: String].self, forKey: .lastErrorByAccount)) ?? [:]
        lastErrorByAccount = Dictionary(uniqueKeysWithValues: rawErrors.compactMap { key, value in
            let normalized = MailVoiceAdapterStore.normalizeAccount(key)
            guard !normalized.isEmpty else { return nil }
            return (normalized, MailVoiceAdapterStore.sanitizeErrorCode(value))
        })
        pendingPurgeAtMillisByAccount = Self.normalizeMap((try? container.decodeIfPresent([String: Int64].self, forKey: .pendingPurgeAtMillisByAccount)) ?? [:])
        pendingPurgeAllAtMillis = try? container.decodeIfPresent(Int64.self, forKey: .pendingPurgeAllAtMillis)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(adaptersByAccount, forKey: .adaptersByAccount)
        try container.encode(failedDigestByAccount, forKey: .failedDigestByAccount)
        try container.encode(lastAttemptAtMillisByAccount, forKey: .lastAttemptAtMillisByAccount)
        try container.encode(lastErrorByAccount, forKey: .lastErrorByAccount)
        try container.encode(pendingPurgeAtMillisByAccount, forKey: .pendingPurgeAtMillisByAccount)
        try container.encodeIfPresent(pendingPurgeAllAtMillis, forKey: .pendingPurgeAllAtMillis)
    }

    private static func normalizeMap<Value>(_ input: [String: Value]) -> [String: Value] {
        var result: [String: Value] = [:]
        for (key, value) in input {
            let normalized = MailVoiceAdapterStore.normalizeAccount(key)
            if !normalized.isEmpty {
                result[normalized] = value
            }
        }
        return result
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
    case invalidAccount
}

struct MailVoiceAdapterStore: Sendable {
    static let sftTrainingEnabled = false
    static let disconnectGracePeriodMillis: Int64 = 24 * 60 * 60 * 1_000
    static let maxAdapterBytes: Int64 = 256 * 1024 * 1024
    static let minimumTrainingPairs = 40
    static let maxTrainingPairs = 360

    static var defaultDirectory: URL {
        AppSupport.directory.appending(path: "VoiceAdapters", directoryHint: .isDirectory)
    }

    let baseDirectory: URL

    init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory
    }

    var metadataURL: URL {
        baseDirectory.appending(path: "metadata.json", directoryHint: .notDirectory)
    }

    var adaptersDirectory: URL {
        baseDirectory.appending(path: "adapters", directoryHint: .isDirectory)
    }

    var stagingDirectory: URL {
        baseDirectory.appending(path: "staging", directoryHint: .isDirectory)
    }

    static func normalizeAccount(_ account: String) -> String {
        account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func accountDirectoryName(for account: String) -> String {
        let normalized = normalizeAccount(account)
        let hex = Data(normalized.utf8).map { String(format: "%02x", $0) }.joined()
        return hex.isEmpty ? "invalid" : hex
    }

    func accountAdaptersDirectory(for account: String) -> URL {
        adaptersDirectory.appending(path: Self.accountDirectoryName(for: account), directoryHint: .isDirectory)
    }

    static func sanitizeErrorCode(_ raw: String?) -> String {
        guard let raw else { return "unknown_error" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidErrorCode(trimmed) else { return "unknown_error" }
        return trimmed
    }

    static func extractStructuredErrorCode(from text: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline).reversed() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let token: String?
            if line.hasPrefix("[error] error_code=") {
                token = String(line.dropFirst("[error] error_code=".count))
            } else if line.hasPrefix("error_code=") {
                token = String(line.dropFirst("error_code=".count))
            } else {
                token = nil
            }
            if let token, isValidErrorCode(token) {
                return token
            }
        }
        return nil
    }

    private static func isValidErrorCode(_ code: String) -> Bool {
        guard !code.isEmpty, code.count <= 80 else { return false }
        return code.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_" || scalar == "." || scalar == ":" || scalar == "-"
        }
    }

    static func validateAdapterDirectory(_ directory: URL, maxBytes: Int64 = maxAdapterBytes) throws -> String {
        let fm = FileManager.default
        let weightsURL = directory.appending(path: "adapters.safetensors", directoryHint: .notDirectory)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: weightsURL.path(percentEncoded: false), isDirectory: &isDir), !isDir.boolValue else {
            throw MailVoiceAdapterValidationError.missingWeights
        }
        guard let attrs = try? fm.attributesOfItem(atPath: weightsURL.path(percentEncoded: false)),
              let byteSize = (attrs[.size] as? NSNumber)?.int64Value,
              byteSize > 0 else {
            throw MailVoiceAdapterValidationError.emptyWeights
        }
        guard byteSize <= maxBytes else {
            throw MailVoiceAdapterValidationError.oversizedWeights
        }

        let configURL = directory.appending(path: "adapter_config.json", directoryHint: .notDirectory)
        isDir = false
        guard fm.fileExists(atPath: configURL.path(percentEncoded: false), isDirectory: &isDir), !isDir.boolValue else {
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
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metadataURL.path(percentEncoded: false))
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
        let basePrefix = resolvedBase.path(percentEncoded: false).hasSuffix("/") ? resolvedBase.path(percentEncoded: false) : resolvedBase.path(percentEncoded: false) + "/"
        var candidate = resolvedBase
        for part in parts {
            candidate.append(path: part, directoryHint: .isDirectory)
        }
        let resolvedCandidate = candidate.standardizedFileURL.resolvingSymlinksInPath()
        guard resolvedCandidate.path(percentEncoded: false).hasPrefix(basePrefix) else {
            return nil
        }
        return resolvedCandidate
    }

    func activeSelection(
        forModelID modelID: String,
        revision: String,
        account: String,
        nowMillis: Int64? = nil
    ) -> MailVoiceAdapterSelection? {
        let normalized = Self.normalizeAccount(account)
        guard !normalized.isEmpty else { return nil }
        let state = loadState()
        guard state.enabled,
              state.pendingPurgeAllAtMillis == nil,
              state.pendingPurgeAtMillisByAccount[normalized] == nil,
              let record = state.adaptersByAccount[normalized],
              Self.normalizeAccount(record.account) == normalized,
              record.validated,
              record.baseModelID == modelID,
              record.baseRevision == revision,
              state.failedDigestByAccount[normalized] != record.adapterDigest,
              let directory = resolveSafeDirectory(relativePath: record.relativePath) else {
            return nil
        }
        if let nowMillis,
           let pending = state.pendingPurgeAtMillisByAccount[normalized],
           nowMillis >= pending {
            return nil
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false), isDirectory: &isDir),
              isDir.boolValue,
              let digest = try? Self.validateAdapterDirectory(directory),
              digest == record.adapterDigest else {
            return nil
        }
        return MailVoiceAdapterSelection(directory: directory, digest: digest, record: record)
    }

    func activeSelections(forModelID modelID: String, revision: String) -> [String: MailVoiceAdapterSelection] {
        let state = loadState()
        guard state.enabled, state.pendingPurgeAllAtMillis == nil else { return [:] }
        var result: [String: MailVoiceAdapterSelection] = [:]
        for account in state.adaptersByAccount.keys.sorted() {
            if let selection = activeSelection(forModelID: modelID, revision: revision, account: account) {
                result[account] = selection
            }
        }
        return result
    }

    @discardableResult
    func promoteVerifiedAdapter(from stagedDir: URL, record: MailVoiceAdapterRecord) throws -> MailVoiceAdapterRecord {
        let normalized = Self.normalizeAccount(record.account)
        guard !normalized.isEmpty else {
            throw MailVoiceAdapterValidationError.invalidAccount
        }
        guard Self.isValidAdapterID(record.id) else {
            throw MailVoiceAdapterValidationError.invalidAdapterID
        }
        let digest = try Self.validateAdapterDirectory(stagedDir)
        try ensureBaseDirectoryExists()
        let fm = FileManager.default
        try fm.createDirectory(at: adaptersDirectory, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: adaptersDirectory.path(percentEncoded: false))
        let accountDirName = Self.accountDirectoryName(for: normalized)
        let accountDir = accountAdaptersDirectory(for: normalized)
        try fm.createDirectory(at: accountDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: accountDir.path(percentEncoded: false))

        let destination = accountDir.appending(path: record.id, directoryHint: .isDirectory)
        if fm.fileExists(atPath: destination.path(percentEncoded: false)) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: stagedDir, to: destination)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: destination.path(percentEncoded: false))

        let promoted = MailVoiceAdapterRecord(
            id: record.id,
            relativePath: "adapters/\(accountDirName)/\(record.id)",
            baseModelID: record.baseModelID,
            baseRevision: record.baseRevision,
            trainedAtMillis: record.trainedAtMillis,
            sampleCount: record.sampleCount,
            sftExamples: record.sftExamples,
            adapterDigest: digest,
            validated: true,
            validationSummary: record.validationSummary,
            account: normalized
        )
        var state = loadState()
        state.adaptersByAccount[normalized] = promoted
        state.lastAttemptAtMillisByAccount[normalized] = promoted.trainedAtMillis
        state.lastErrorByAccount.removeValue(forKey: normalized)
        state.failedDigestByAccount.removeValue(forKey: normalized)
        state.pendingPurgeAtMillisByAccount.removeValue(forKey: normalized)
        try saveState(state)

        if let siblings = try? fm.contentsOfDirectory(at: accountDir, includingPropertiesForKeys: nil) {
            for entry in siblings where entry.lastPathComponent != record.id {
                try? fm.removeItem(at: entry)
            }
        }
        return promoted
    }

    func recordLoadFailure(account: String, digest: String, reason: String) throws {
        let normalized = Self.normalizeAccount(account)
        guard !normalized.isEmpty else { return }
        var state = loadState()
        state.failedDigestByAccount[normalized] = digest
        state.lastErrorByAccount[normalized] = Self.sanitizeErrorCode(reason)
        try saveState(state)
    }

    func recordAttemptFailure(account: String, nowMillis: Int64, reason: String) throws {
        let normalized = Self.normalizeAccount(account)
        guard !normalized.isEmpty else { return }
        var state = loadState()
        state.lastAttemptAtMillisByAccount[normalized] = nowMillis
        state.lastErrorByAccount[normalized] = Self.sanitizeErrorCode(reason)
        try saveState(state)
    }

    func purgeAccount(_ account: String) throws {
        let normalized = Self.normalizeAccount(account)
        guard !normalized.isEmpty else { return }
        let fm = FileManager.default
        let accountDir = accountAdaptersDirectory(for: normalized)
        if fm.fileExists(atPath: accountDir.path(percentEncoded: false)) {
            try fm.removeItem(at: accountDir)
        }
        var state = loadState()
        state.adaptersByAccount.removeValue(forKey: normalized)
        state.failedDigestByAccount.removeValue(forKey: normalized)
        state.lastAttemptAtMillisByAccount.removeValue(forKey: normalized)
        state.lastErrorByAccount.removeValue(forKey: normalized)
        state.pendingPurgeAtMillisByAccount.removeValue(forKey: normalized)
        try saveState(state)
    }

    func setEnabled(_ enabled: Bool) throws {
        var state = loadState()
        state.enabled = enabled
        try saveState(state)
    }

    func resetAll() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: adaptersDirectory.path(percentEncoded: false)) {
            try fm.removeItem(at: adaptersDirectory)
        }
        if fm.fileExists(atPath: stagingDirectory.path(percentEncoded: false)) {
            try fm.removeItem(at: stagingDirectory)
        }
        try saveState(MailVoiceAdapterState(enabled: false))
    }

    private func ensureBaseDirectoryExists() throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: baseDirectory.path(percentEncoded: false))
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
}

struct MailVoiceDataRetention: Sendable {
    static var shared: MailVoiceDataRetention {
        MailVoiceDataRetention(
            adapterStore: MailVoiceAdapterStore(baseDirectory: MailVoiceAdapterStore.defaultDirectory),
            feedbackStore: MailVoiceFeedbackStore(baseDirectory: MailVoiceFeedbackStore.defaultDirectory),
            personalContextStore: PersonalContextStore.shared
        )
    }

    let adapterStore: MailVoiceAdapterStore
    let feedbackStore: MailVoiceFeedbackStore
    let personalContextStore: PersonalContextStore
    let gracePeriodMillis: Int64

    init(
        adapterStore: MailVoiceAdapterStore,
        feedbackStore: MailVoiceFeedbackStore,
        personalContextStore: PersonalContextStore = PersonalContextStore(baseDirectory: PersonalContextStore.defaultDirectory),
        gracePeriodMillis: Int64 = MailVoiceAdapterStore.disconnectGracePeriodMillis
    ) {
        self.adapterStore = adapterStore
        self.feedbackStore = feedbackStore
        self.personalContextStore = personalContextStore
        self.gracePeriodMillis = gracePeriodMillis
    }

    func schedulePurge(
        account: String,
        nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) throws {
        let normalized = MailVoiceAdapterStore.normalizeAccount(account)
        guard !normalized.isEmpty else { return }
        var state = adapterStore.loadState()
        let deadline = nowMillis + gracePeriodMillis
        if let existing = state.pendingPurgeAtMillisByAccount[normalized] {
            state.pendingPurgeAtMillisByAccount[normalized] = min(existing, deadline)
        } else {
            state.pendingPurgeAtMillisByAccount[normalized] = deadline
        }
        try adapterStore.saveState(state)
    }

    func schedulePurgeAll(
        accounts: [String] = [],
        nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) throws {
        var state = adapterStore.loadState()
        let deadline = nowMillis + gracePeriodMillis
        var allAccounts = Set(accounts.map(MailVoiceAdapterStore.normalizeAccount).filter { !$0.isEmpty })
        allAccounts.formUnion(state.adaptersByAccount.keys)
        allAccounts.formUnion(state.pendingPurgeAtMillisByAccount.keys)
        allAccounts.formUnion(feedbackStore.storedAccounts())
        allAccounts.formUnion(personalContextStore.storedAccounts())
        for account in allAccounts {
            if let existing = state.pendingPurgeAtMillisByAccount[account] {
                state.pendingPurgeAtMillisByAccount[account] = min(existing, deadline)
            } else {
                state.pendingPurgeAtMillisByAccount[account] = deadline
            }
        }
        if let existingAll = state.pendingPurgeAllAtMillis {
            state.pendingPurgeAllAtMillis = min(existingAll, deadline)
        } else {
            state.pendingPurgeAllAtMillis = deadline
        }
        try adapterStore.saveState(state)
    }

    func cancelPendingPurge(accounts: [String]) throws {
        let normalized = Set(accounts.map(MailVoiceAdapterStore.normalizeAccount).filter { !$0.isEmpty })
        guard !normalized.isEmpty else { return }
        var state = adapterStore.loadState()
        var changed = false
        for account in normalized where state.pendingPurgeAtMillisByAccount.removeValue(forKey: account) != nil {
            changed = true
        }
        if state.pendingPurgeAllAtMillis != nil {
            state.pendingPurgeAllAtMillis = nil
            changed = true
        }
        if changed {
            try adapterStore.saveState(state)
        }
    }

    @discardableResult
    func purgeExpired(
        nowMillis: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
    ) throws -> [String] {
        let state = adapterStore.loadState()
        let dueAccounts = state.pendingPurgeAtMillisByAccount
            .compactMap { account, deadline in nowMillis >= deadline ? account : nil }
            .sorted()
        for account in dueAccounts {
            try feedbackStore.purge(account: account)
            try personalContextStore.purge(account: account)
            try adapterStore.purgeAccount(account)
        }
        let refreshed = adapterStore.loadState()
        if let allDeadline = refreshed.pendingPurgeAllAtMillis, nowMillis >= allDeadline {
            try feedbackStore.purgeAll()
            try personalContextStore.purgeAll()
            try adapterStore.resetAll()
        }
        return dueAccounts
    }

    func purgeAllImmediately() throws {
        try feedbackStore.purgeAll()
        try personalContextStore.purgeAll()
        try adapterStore.resetAll()
    }

    func nextPurgeDeadlineMillis() -> Int64? {
        let state = adapterStore.loadState()
        var deadlines = Array(state.pendingPurgeAtMillisByAccount.values)
        if let allDeadline = state.pendingPurgeAllAtMillis {
            deadlines.append(allDeadline)
        }
        return deadlines.min()
    }
}
#endif

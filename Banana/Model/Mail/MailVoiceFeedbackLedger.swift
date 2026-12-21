#if !BANANA_PUBLIC
import Foundation

enum MailVoiceDraftOutcome: String, Codable, Equatable, Sendable {
    case sentUnchanged
    case sentLightlyEdited
    case sentModeratelyEdited
    case sentHeavilyRewritten
    case sentFactOnlyEdit
    case regenerated
    case gateRejected
    case deletedWithoutReply
}

struct MailVoiceDraftEvent: Codable, Equatable, Sendable {
    let id: String
    let account: String
    let register: String
    let inboundPrompt: String
    let generatedDraft: String
    let finalSentBody: String?
    let outcome: MailVoiceDraftOutcome
    let editRatio: Double?
    let createdAtMillis: Int64
}

struct MailVoiceDraftTracking: Equatable, Sendable {
    let id: String
    let account: String
    let register: String
    let inboundPrompt: String
    let generatedDraft: String
}

struct MailVoiceKTORecord: Codable, Equatable, Sendable {
    let prompt: String
    let completion: String
    let desirable: Bool
    let weight: Double
    let source: String
    let register: String
    let createdAtMillis: Int64
}

struct MailVoiceRetrainInput: Equatable, Sendable {
    let cleanSentCount: Int
    let newCleanSentSinceLastTrain: Int
    let newKTOOutcomesSinceLastTrain: Int
    let lastTrainedAtMillis: Int64?
    let nowMillis: Int64
    let trainedBaseModelID: String?
    let activeBaseModelID: String
}

enum MailVoiceRetrainDecision: Equatable, Sendable {
    case skip(reason: String)
    case train(reason: String)
}

enum MailVoiceFeedbackClassifier {
    static let lightEditThreshold = 0.15
    static let heavyEditThreshold = 0.40
    static let factOnlySkeletonRetention = 0.85

    private static let millisPerDay: Double = 86_400_000.0
    private static let factPatterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"<?https?://\S+>?"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\b\d{1,2}(?::\d{2})?\s*(?:am|pm)\b"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\b(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?|mon(?:day)?|tue(?:sday)?|wed(?:nesday)?|thu(?:rsday)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?)\b"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"[$€£]?\d[\d,./:-]*"#, options: [.caseInsensitive]),
    ]

    static func normalizedEditRatio(generated: String, finalSent: String) -> Double {
        let lhs = normalizedWords(in: generated)
        let rhs = normalizedWords(in: finalSent)
        let maxCount = max(lhs.count, rhs.count)
        guard maxCount > 0 else { return 0.0 }
        let distance = levenshteinDistance(lhs, rhs)
        return Double(distance) / Double(maxCount)
    }

    static func isFactOnlyEdit(generated: String, finalSent: String) -> Bool {
        let rawRatio = normalizedEditRatio(generated: generated, finalSent: finalSent)
        guard rawRatio >= lightEditThreshold else { return false }
        let skeletonA = normalizedWords(in: stripFacts(from: generated))
        let skeletonB = normalizedWords(in: stripFacts(from: finalSent))
        guard skeletonA.count >= 4, skeletonB.count >= 4 else { return false }
        let maxCount = max(skeletonA.count, skeletonB.count)
        let skeletonDistance = levenshteinDistance(skeletonA, skeletonB)
        let retention = 1.0 - (Double(skeletonDistance) / Double(maxCount))
        return retention >= factOnlySkeletonRetention
    }

    static func classifySentDraft(
        generated: String,
        finalSent: String
    ) -> (outcome: MailVoiceDraftOutcome, editRatio: Double) {
        let trimmedGenerated = generated.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFinal = finalSent.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedGenerated == trimmedFinal {
            return (.sentUnchanged, 0.0)
        }
        let ratio = normalizedEditRatio(generated: trimmedGenerated, finalSent: trimmedFinal)
        if ratio < lightEditThreshold {
            return (.sentLightlyEdited, ratio)
        }
        if isFactOnlyEdit(generated: trimmedGenerated, finalSent: trimmedFinal) {
            return (.sentFactOnlyEdit, ratio)
        }
        if ratio > heavyEditThreshold {
            return (.sentHeavilyRewritten, ratio)
        }
        return (.sentModeratelyEdited, ratio)
    }

    static func boundedInboundPrompt(instruction: String?, quotedEmail: String) -> String {
        let clippedInstruction = (instruction ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let boundedInstruction = clippedInstruction.isEmpty
            ? ""
            : MailVoiceProfile.clipAtWordBoundary(clippedInstruction, maxCharacters: 300)
        let clippedQuoted = quotedEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        let boundedQuoted = clippedQuoted.isEmpty
            ? ""
            : MailVoiceProfile.clipAtWordBoundary(clippedQuoted, maxCharacters: 700)
        return [boundedInstruction, boundedQuoted]
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    static func sentEvent(
        tracking: MailVoiceDraftTracking,
        finalSentBody: String,
        nowMillis: Int64
    ) -> MailVoiceDraftEvent {
        let trimmedFinal = finalSentBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let classified = classifySentDraft(generated: tracking.generatedDraft, finalSent: trimmedFinal)
        return MailVoiceDraftEvent(
            id: tracking.id,
            account: MailVoiceFeedbackStore.normalizeAccount(tracking.account),
            register: tracking.register,
            inboundPrompt: tracking.inboundPrompt,
            generatedDraft: tracking.generatedDraft,
            finalSentBody: trimmedFinal,
            outcome: classified.outcome,
            editRatio: classified.editRatio,
            createdAtMillis: nowMillis
        )
    }

    static func regeneratedEvent(tracking: MailVoiceDraftTracking, nowMillis: Int64) -> MailVoiceDraftEvent {
        MailVoiceDraftEvent(
            id: tracking.id,
            account: MailVoiceFeedbackStore.normalizeAccount(tracking.account),
            register: tracking.register,
            inboundPrompt: tracking.inboundPrompt,
            generatedDraft: tracking.generatedDraft,
            finalSentBody: nil,
            outcome: .regenerated,
            editRatio: nil,
            createdAtMillis: nowMillis
        )
    }

    static func deletedWithoutReplyEvent(tracking: MailVoiceDraftTracking, nowMillis: Int64) -> MailVoiceDraftEvent {
        MailVoiceDraftEvent(
            id: tracking.id,
            account: MailVoiceFeedbackStore.normalizeAccount(tracking.account),
            register: tracking.register,
            inboundPrompt: tracking.inboundPrompt,
            generatedDraft: tracking.generatedDraft,
            finalSentBody: nil,
            outcome: .deletedWithoutReply,
            editRatio: nil,
            createdAtMillis: nowMillis
        )
    }

    static func gateRejectedEvent(
        account: String,
        register: String,
        inboundPrompt: String,
        generatedDraft: String,
        nowMillis: Int64
    ) -> MailVoiceDraftEvent? {
        let normalizedAccount = MailVoiceFeedbackStore.normalizeAccount(account)
        let trimmedDraft = generatedDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedAccount.isEmpty, !trimmedDraft.isEmpty else { return nil }
        return MailVoiceDraftEvent(
            id: UUID().uuidString,
            account: normalizedAccount,
            register: register,
            inboundPrompt: inboundPrompt,
            generatedDraft: trimmedDraft,
            finalSentBody: nil,
            outcome: .gateRejected,
            editRatio: nil,
            createdAtMillis: nowMillis
        )
    }

    static func ktoRecords(
        from event: MailVoiceDraftEvent,
        referenceDateMillis: Int64
    ) -> [MailVoiceKTORecord] {
        let weight = recencyWeight(createdAtMillis: event.createdAtMillis, referenceDateMillis: referenceDateMillis)
        let trimmedGenerated = event.generatedDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFinal = event.finalSentBody?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        switch event.outcome {
        case .sentUnchanged, .sentLightlyEdited:
            guard MailVoiceProfile.isCleanSample(trimmedGenerated) else { return [] }
            return [
                MailVoiceKTORecord(
                    prompt: event.inboundPrompt,
                    completion: trimmedGenerated,
                    desirable: true,
                    weight: weight,
                    source: event.outcome.rawValue,
                    register: event.register,
                    createdAtMillis: event.createdAtMillis
                )
            ]
        case .sentModeratelyEdited:
            guard MailVoiceProfile.isCleanSample(trimmedFinal) else { return [] }
            return [
                MailVoiceKTORecord(
                    prompt: event.inboundPrompt,
                    completion: trimmedFinal,
                    desirable: true,
                    weight: weight * 0.75,
                    source: event.outcome.rawValue,
                    register: event.register,
                    createdAtMillis: event.createdAtMillis
                )
            ]
        case .sentHeavilyRewritten:
            var records: [MailVoiceKTORecord] = []
            if !trimmedGenerated.isEmpty {
                records.append(
                    MailVoiceKTORecord(
                        prompt: event.inboundPrompt,
                        completion: trimmedGenerated,
                        desirable: false,
                        weight: weight,
                        source: "rewritten_draft",
                        register: event.register,
                        createdAtMillis: event.createdAtMillis
                    )
                )
            }
            if MailVoiceProfile.isCleanSample(trimmedFinal) {
                records.append(
                    MailVoiceKTORecord(
                        prompt: event.inboundPrompt,
                        completion: trimmedFinal,
                        desirable: true,
                        weight: weight,
                        source: "final_sent",
                        register: event.register,
                        createdAtMillis: event.createdAtMillis
                    )
                )
            }
            return records
        case .regenerated, .gateRejected:
            guard !trimmedGenerated.isEmpty else { return [] }
            return [
                MailVoiceKTORecord(
                    prompt: event.inboundPrompt,
                    completion: trimmedGenerated,
                    desirable: false,
                    weight: weight,
                    source: event.outcome.rawValue,
                    register: event.register,
                    createdAtMillis: event.createdAtMillis
                )
            ]
        case .sentFactOnlyEdit, .deletedWithoutReply:
            return []
        }
    }

    private static func recencyWeight(createdAtMillis: Int64, referenceDateMillis: Int64) -> Double {
        let ageMillis = MailVoiceProfile.elapsedMillis(from: createdAtMillis, to: referenceDateMillis)
        let ageDays = Double(ageMillis) / millisPerDay
        return pow(0.5, ageDays / MailVoiceProfile.recencyHalfLifeDays)
    }

    private static func stripFacts(from text: String) -> String {
        var result = text
        for regex in factPatterns {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: " ")
        }
        return result
    }

    private static func normalizedWords(in text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private static func levenshteinDistance(_ lhs: [String], _ rhs: [String]) -> Int {
        if lhs.isEmpty { return rhs.count }
        if rhs.isEmpty { return lhs.count }
        var previous = Array(0...rhs.count)
        var current = Array(repeating: 0, count: rhs.count + 1)
        for (i, leftToken) in lhs.enumerated() {
            current[0] = i + 1
            for (j, rightToken) in rhs.enumerated() {
                let substitutionCost = leftToken == rightToken ? 0 : 1
                current[j + 1] = min(
                    previous[j + 1] + 1,
                    current[j] + 1,
                    previous[j] + substitutionCost
                )
            }
            swap(&previous, &current)
        }
        return previous[rhs.count]
    }
}

enum MailVoiceRetrainPolicy {
    static let coldStartMinCleanSent = 150
    static let refreshCooldownDays = 14
    static let refreshMinNewSent = 30
    static let refreshMinNewKTO = 15

    static func evaluate(_ input: MailVoiceRetrainInput) -> MailVoiceRetrainDecision {
        guard input.cleanSentCount >= coldStartMinCleanSent else {
            return .skip(reason: "insufficient_sent_history")
        }
        guard let lastTrainedAtMillis = input.lastTrainedAtMillis else {
            return .train(reason: "cold_start")
        }
        if input.trainedBaseModelID != input.activeBaseModelID {
            return .train(reason: "base_model_changed")
        }
        let elapsedMillis = MailVoiceProfile.elapsedMillis(from: lastTrainedAtMillis, to: input.nowMillis)
        let elapsedDays = Double(elapsedMillis) / 86_400_000.0
        guard elapsedDays >= Double(refreshCooldownDays) else {
            return .skip(reason: "cooldown_active")
        }
        if input.newCleanSentSinceLastTrain >= refreshMinNewSent
            || input.newKTOOutcomesSinceLastTrain >= refreshMinNewKTO {
            return .train(reason: "new_voice_evidence")
        }
        return .skip(reason: "no_significant_drift")
    }
}

struct MailVoiceFeedbackStore: Sendable {
    private static let writes = DispatchQueue(label: "MailVoiceFeedback", qos: .utility)

    @MainActor static func writer(for source: MailSource) -> (@Sendable (MailVoiceDraftEvent) -> Void)? {
        guard source.liveMailSource != nil else { return nil }
        return { event in
            writes.async {
                try? Self(baseDirectory: defaultDirectory).append(event)
            }
        }
    }

    static let retentionDays = 548
    private static let millisPerDayInt64: Int64 = 86_400_000

    static var defaultDirectory: URL {
        AppSupport.directory.appending(path: "VoiceFeedback", directoryHint: .isDirectory)
    }

    let baseDirectory: URL

    init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory
    }

    static func normalizeAccount(_ account: String) -> String {
        account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func decodeAccountHex(_ stem: String) -> String? {
        guard !stem.isEmpty,
              stem != "default",
              stem.count.isMultiple(of: 2) else {
            return nil
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(stem.count / 2)
        var index = stem.startIndex
        while index < stem.endIndex {
            let nextIndex = stem.index(index, offsetBy: 2)
            let pair = stem[index..<nextIndex]
            guard pair.unicodeScalars.allSatisfy({
                ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f")
            }), let byte = UInt8(pair, radix: 16) else {
                return nil
            }
            bytes.append(byte)
            index = nextIndex
        }
        guard let decoded = String(bytes: bytes, encoding: .utf8) else {
            return nil
        }
        let normalized = normalizeAccount(decoded)
        return normalized.isEmpty ? nil : normalized
    }

    func fileURL(for account: String) -> URL {
        let normalized = Self.normalizeAccount(account)
        let hex = Data(normalized.utf8).map { String(format: "%02x", $0) }.joined()
        let stem = hex.isEmpty ? "default" : hex
        return baseDirectory.appending(path: "\(stem).jsonl", directoryHint: .notDirectory)
    }

    func storedAccounts() -> [String] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let decoded = entries.compactMap { entry -> String? in
            guard entry.pathExtension == "jsonl" else { return nil }
            let stem = entry.deletingPathExtension().lastPathComponent
            return Self.decodeAccountHex(stem)
        }
        return Array(Set(decoded)).sorted()
    }

    func append(_ event: MailVoiceDraftEvent) throws {
        try ensureBaseDirectoryExists()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var line = try encoder.encode(event)
        line.append(0x0A)
        let url = fileURL(for: event.account)
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: url, options: .atomic)
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
    }

    func loadEvents(account: String, nowMillis: Int64) throws -> [MailVoiceDraftEvent] {
        let url = fileURL(for: account)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return [] }
        let raw = try String(contentsOf: url, encoding: .utf8)
        let decoder = JSONDecoder()
        let maxAgeMillis = Int64(Self.retentionDays) * Self.millisPerDayInt64
        var events: [MailVoiceDraftEvent] = []
        for line in raw.split(whereSeparator: \.isNewline) where !line.isEmpty {
            guard let data = line.data(using: .utf8),
                  let event = try? decoder.decode(MailVoiceDraftEvent.self, from: data) else {
                continue
            }
            let ageMillis = MailVoiceProfile.elapsedMillis(from: event.createdAtMillis, to: nowMillis)
            if ageMillis <= maxAgeMillis {
                events.append(event)
            }
        }
        return events.sorted {
            if $0.createdAtMillis != $1.createdAtMillis { return $0.createdAtMillis < $1.createdAtMillis }
            return $0.id < $1.id
        }
    }

    func pruneExpired(account: String, nowMillis: Int64) throws {
        let kept = try loadEvents(account: account, nowMillis: nowMillis)
        let url = fileURL(for: account)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return }
        if kept.isEmpty {
            try FileManager.default.removeItem(at: url)
            return
        }
        try ensureBaseDirectoryExists()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var output = Data()
        for event in kept {
            output.append(try encoder.encode(event))
            output.append(0x0A)
        }
        try output.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
    }

    func purge(account: String) throws {
        let url = fileURL(for: account)
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func purgeAll() throws {
        if FileManager.default.fileExists(atPath: baseDirectory.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: baseDirectory)
        }
    }

    func exportKTOJSONL(account: String, to destination: URL, nowMillis: Int64) throws -> Int {
        let events = try loadEvents(account: account, nowMillis: nowMillis)
        let records = events.flatMap {
            MailVoiceFeedbackClassifier.ktoRecords(from: $0, referenceDateMillis: nowMillis)
        }
        let parentDir = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parentDir,
            withIntermediateDirectories: true
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parentDir.path(percentEncoded: false))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var payload = Data()
        for record in records {
            payload.append(try encoder.encode(record))
            payload.append(0x0A)
        }
        try payload.write(to: destination, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path(percentEncoded: false))
        return records.count
    }

    private func ensureBaseDirectoryExists() throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: baseDirectory.path(percentEncoded: false))
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var dir = baseDirectory
        try? dir.setResourceValues(values)
    }
}
#endif

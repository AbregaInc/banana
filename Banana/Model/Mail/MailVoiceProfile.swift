#if !BANANA_PUBLIC
import Foundation

struct MailVoiceSample: Equatable, Sendable {
    let text: String
    let recipientAddresses: [String]
    let sentAtMillis: Int64
    let isReply: Bool
}

enum MailVoiceRegister: String, Equatable, Sendable {
    case directRecipient
    case sameDomain
    case external
}

struct MailVoiceMetrics: Equatable, Sendable {
    let sampleCount: Int
    let medianWordCount: Int
    let p75WordCount: Int
    let medianSentenceWords: Double
    let sentenceBurstinessStd: Double
    let greetingRate: Double
    let topGreetings: [String]
    let signOffRate: Double
    let topSignOff: String?
    let lowercaseStartRate: Double
    let contractionRate: Double
    let exclamationRate: Double
    let emDashRate: Double
    let bulletListRate: Double
    let observedClicheRates: [String: Double]
}

struct MailVoiceProfile: Equatable, Sendable {
    let register: MailVoiceRegister
    let metrics: MailVoiceMetrics
    let exemplars: [String]
    let avoidedAICliches: [String]
    let sharesOwnerDomain: Bool

    static let minimumSamples = 3
    static let generalLookbackDays = 548
    static let directLookbackDays = 730
    static let recencyHalfLifeDays = 180.0
    private static let millisPerDayInt64: Int64 = 86_400_000
    private static let millisPerDay: Double = 86_400_000.0

    private static let publicMailDomains: Set<String> = [
        "gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com",
        "outlook.com", "hotmail.com", "live.com", "yahoo.com", "proton.me",
        "protonmail.com", "fastmail.com", "aol.com",
    ]

    private static let greetingRules: [(label: String, pattern: String)] = [
        ("Good morning", #"^good\s+morning\b"#),
        ("Good afternoon", #"^good\s+afternoon\b"#),
        ("Hi team", #"^hi\s+team\b"#),
        ("Hi all", #"^hi\s+(?:all|everyone|folks)\b"#),
        ("Hey team", #"^hey\s+team\b"#),
        ("Hey all", #"^hey\s+(?:all|everyone|folks)\b"#),
        ("Morning", #"^morning\b(?=[,!\s]|$)"#),
        ("Hi", #"^hi\b"#),
        ("Hey", #"^hey\b"#),
        ("Hello", #"^hello\b"#),
        ("Dear", #"^dear\b"#),
    ]

    private static let contractionRegex = try! NSRegularExpression(
        pattern: #"\b(?:i|you|we|they|he|she|it|that|there|what|who|don|doesn|didn|won|wouldn|can|couldn|shouldn|isn|aren|wasn|weren|haven|hasn|hadn|let)['’](?:m|re|ve|ll|d|s|t)\b"#,
        options: [.caseInsensitive]
    )

    private static let bulletLineRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:[-*•]|\d+[.)])\s+\S"#,
        options: [.anchorsMatchLines]
    )

    private static let urlStripRegex = try! NSRegularExpression(
        pattern: #"<?https?://\S+>?"#,
        options: [.caseInsensitive]
    )

    private static let nonSignOffLineWords: Set<String> = [
        "yes", "no", "ok", "okay", "sure", "done", "great", "good", "agreed", "thanks", "thank",
        "please", "sorry", "tomorrow", "today", "monday", "tuesday", "wednesday", "thursday",
        "friday", "saturday", "sunday", "morning", "afternoon", "evening", "here", "below",
        "attached", "confirmed", "approved", "noted", "sent", "updated", "fixed", "works", "fine",
        "maybe", "later", "soon", "perfect", "awesome", "welcome", "cheers", "best", "regards"
    ]

    private static let blockedBoilerplateRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:----------\s*forwarded message|begin forwarded message:|-----\s*original message\s*-----|out of office|automatic reply|auto-reply|currently away from|limited access to email|i am away from the office|reacted via gmail|reacted to your message)"#
    )

    static func isCleanSample(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2000 else { return false }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        if blockedBoilerplateRegex.firstMatch(in: trimmed, range: range) != nil {
            return false
        }
        let withoutURLs = urlStripRegex.stringByReplacingMatches(in: trimmed, range: range, withTemplate: " ")
        let words = alphabeticWords(in: withoutURLs)
        return words.count >= 2
    }

    static func build(
        from samples: [MailVoiceSample],
        targetRecipients: [String],
        ownerDomains: Set<String> = [],
        referenceDateMillis: Int64? = nil
    ) -> MailVoiceProfile? {
        let sorted = samples
            .map { sample in
                MailVoiceSample(
                    text: sample.text.trimmingCharacters(in: .whitespacesAndNewlines),
                    recipientAddresses: sample.recipientAddresses.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty },
                    sentAtMillis: sample.sentAtMillis,
                    isReply: sample.isReply
                )
            }
            .filter { isCleanSample($0.text) }
            .sorted {
                if $0.sentAtMillis != $1.sentAtMillis { return $0.sentAtMillis > $1.sentAtMillis }
                return $0.text < $1.text
            }

        var seenNormalized = Set<String>()
        var deduplicated: [MailVoiceSample] = []
        deduplicated.reserveCapacity(sorted.count)
        for sample in sorted {
            let key = normalizedDedupeKey(sample.text)
            if seenNormalized.insert(key).inserted {
                deduplicated.append(sample)
            }
        }
        guard deduplicated.count >= minimumSamples else { return nil }

        let effectiveNow = referenceDateMillis ?? deduplicated.first?.sentAtMillis ?? 0
        let directMaxAgeMillis = Int64(directLookbackDays) * millisPerDayInt64
        let generalMaxAgeMillis = Int64(generalLookbackDays) * millisPerDayInt64

        let normalizedTargets = Set(
            targetRecipients
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        let targetDomains = Set(normalizedTargets.compactMap(domain(of:))).subtracting(publicMailDomains)
        let normalizedOwnerDomains = Set(
            ownerDomains
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )

        let direct = deduplicated.filter { sample in
            elapsedMillis(from: sample.sentAtMillis, to: effectiveNow) <= directMaxAgeMillis
                && !normalizedTargets.isDisjoint(with: sample.recipientAddresses)
        }
        let recentGeneral = deduplicated.filter { sample in
            elapsedMillis(from: sample.sentAtMillis, to: effectiveNow) <= generalMaxAgeMillis
        }
        let sameDomain = recentGeneral.filter { sample in
            guard !targetDomains.isEmpty else { return false }
            let sampleDomains = Set(sample.recipientAddresses.compactMap(domain(of:))).subtracting(publicMailDomains)
            return !targetDomains.isDisjoint(with: sampleDomains)
        }

        let register: MailVoiceRegister
        let pool: [MailVoiceSample]
        if direct.count >= minimumSamples {
            register = .directRecipient
            pool = direct
        } else if sameDomain.count >= minimumSamples {
            register = .sameDomain
            pool = sameDomain
        } else if recentGeneral.count >= minimumSamples {
            register = .external
            pool = recentGeneral
        } else {
            return nil
        }

        let metrics = computeMetrics(over: pool, referenceDateMillis: effectiveNow)
        let avoided = MailVoiceGate.aiCliches
            .filter { cliche in
                guard cliche.personalizable else { return false }
                let rate = cliche.code == "em_dash"
                    ? metrics.emDashRate
                    : (metrics.observedClicheRates[cliche.code] ?? 0.0)
                return rate < 0.05
            }
            .map(\.code)

        var orderedCandidates: [MailVoiceSample] = []
        var usedKeys = Set<String>()
        for group in [direct, sameDomain, recentGeneral] {
            for sample in group {
                let key = normalizedDedupeKey(sample.text)
                if usedKeys.insert(key).inserted {
                    orderedCandidates.append(sample)
                }
            }
        }

        let exemplars = selectExemplars(from: orderedCandidates, limit: 3, maxCharacters: 320)
        let sharesOwner = !targetDomains.isDisjoint(with: normalizedOwnerDomains)

        return MailVoiceProfile(
            register: register,
            metrics: metrics,
            exemplars: exemplars,
            avoidedAICliches: avoided,
            sharesOwnerDomain: sharesOwner
        )
    }

    func promptGuidance(compact: Bool, includeExemplars: Bool = true) -> String {
        let maxCharacters = compact ? 650 : 1400
        let maxExemplars = compact ? 2 : 3
        let exemplarLimit = compact ? 180 : 320

        let registerLabel: String
        switch register {
        case .directRecipient:
            registerLabel = "direct correspondent"
        case .sameDomain:
            registerLabel = sharesOwnerDomain ? "internal team" : "same organization"
        case .external:
            registerLabel = "general owner style"
        }

        var habitParts: [String] = []
        if metrics.greetingRate < 0.15 {
            habitParts.append("usually omits greetings")
        } else if !metrics.topGreetings.isEmpty {
            let requirement = metrics.greetingRate >= 0.35 ? "always greet by recipient first name when clear" : "use recipient first name"
            habitParts.append("typical greeting: \(metrics.topGreetings.joined(separator: ", ")) <Name> (\(requirement); avoid bare \"Hi.\")")
        } else {
            habitParts.append("uses brief greetings (use recipient first name when clear; avoid bare \"Hi.\")")
        }
        if metrics.signOffRate < 0.15 {
            habitParts.append("usually omits sign-offs")
        } else if let signOff = metrics.topSignOff {
            habitParts.append("sign-off: end with \"\(signOff)\" on its own line")
        }
        if metrics.contractionRate >= 0.40 {
            habitParts.append("uses contractions")
        }
        if metrics.lowercaseStartRate >= 0.50 {
            habitParts.append("often begins lowercase")
        }
        if metrics.bulletListRate >= 0.25 {
            habitParts.append("uses short lists when helpful")
        }

        var lines: [String] = [
            "Owner voice (\(registerLabel)): typical length \(metrics.medianWordCount)-\(metrics.p75WordCount) words; \(habitParts.joined(separator: "; "))."
        ]

        let prioritizedAvoided = MailVoiceGate.aiCliches
            .filter { avoidedAICliches.contains($0.code) }
            .sorted { lhs, rhs in
                (lhs.code == "em_dash" ? 0 : 1) < (rhs.code == "em_dash" ? 0 : 1)
            }
        let avoidedLabels = prioritizedAvoided
            .prefix(compact ? 4 : 6)
            .map(\.displayLabel)
        if !avoidedLabels.isEmpty {
            lines.append("Avoid: \(avoidedLabels.joined(separator: ", ")).")
        }

        if includeExemplars {
            let chosenExemplars = exemplars.prefix(maxExemplars).map { Self.clipAtWordBoundary($0, maxCharacters: exemplarLimit) }.filter { !$0.isEmpty }
            if !chosenExemplars.isEmpty {
                let header = "Owner voice reference (style only; never copy facts, dates, links, or commitments from these examples):"
                var candidateLines = lines + [header]
                for exemplar in chosenExemplars {
                    let singleLine = exemplar.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    let entry = "- \(singleLine)"
                    let trial = (candidateLines + [entry]).joined(separator: "\n")
                    if trial.count <= maxCharacters {
                        candidateLines.append(entry)
                    }
                }
                if candidateLines.count > lines.count + 1 {
                    lines = candidateLines
                }
            }
        }

        let joined = lines.joined(separator: "\n")
        if joined.count <= maxCharacters {
            return joined
        }
        return Self.clipAtWordBoundary(joined, maxCharacters: maxCharacters)
    }

    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    static func clipAtWordBoundary(_ text: String, maxCharacters: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxCharacters else { return trimmed }
        let cutoff = trimmed.index(trimmed.startIndex, offsetBy: max(0, maxCharacters))
        let prefix = String(trimmed[..<cutoff])
        if let space = prefix.lastIndex(where: \.isWhitespace), prefix.distance(from: prefix.startIndex, to: space) > maxCharacters / 2 {
            return String(prefix[..<space]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return prefix.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func selectExemplars(from candidates: [MailVoiceSample], limit: Int, maxCharacters: Int) -> [String] {
        let hasSubstantive = candidates.contains { wordCount($0.text) >= 5 }
        var picked: [String] = []
        var overflowShort: [String] = []
        var shortCount = 0

        for sample in candidates {
            let clipped = clipAtWordBoundary(sample.text, maxCharacters: maxCharacters)
            guard !clipped.isEmpty else { continue }
            let words = wordCount(sample.text)
            if words <= 3 && hasSubstantive && shortCount >= 1 {
                overflowShort.append(clipped)
                continue
            }
            if words <= 3 { shortCount += 1 }
            picked.append(clipped)
            if picked.count == limit { return picked }
        }

        for fallback in overflowShort where picked.count < limit {
            picked.append(fallback)
        }
        return picked
    }

    private static func computeMetrics(over pool: [MailVoiceSample], referenceDateMillis: Int64) -> MailVoiceMetrics {
        let weightedSamples = pool.map { sample in
            (
                sample: sample,
                words: wordCount(sample.text),
                weight: recencyWeight(for: sample, referenceDateMillis: referenceDateMillis)
            )
        }
        let wordPairs = weightedSamples.map { (value: $0.words, weight: $0.weight) }
        let medianWords = weightedQuantile(wordPairs, quantile: 0.5) ?? 0
        let p75Words = weightedQuantile(wordPairs, quantile: 0.75) ?? 0

        var sentencePairs: [(value: Double, weight: Double)] = []
        var greetingWeight = 0.0
        var greetingFrequency: [String: Double] = [:]
        var signOffWeight = 0.0
        var signOffFrequency: [String: Double] = [:]
        var lowercaseWeight = 0.0
        var contractionWeight = 0.0
        var exclamationWeight = 0.0
        var emDashWeight = 0.0
        var bulletWeight = 0.0
        var clicheWeights: [String: Double] = [:]
        var totalWeight = 0.0

        for item in weightedSamples {
            let text = item.sample.text
            let w = item.weight
            totalWeight += w

            for sentenceLength in sentenceWordCounts(in: text) {
                sentencePairs.append((value: sentenceLength, weight: w))
            }

            if let greeting = detectedGreeting(in: text) {
                greetingWeight += w
                greetingFrequency[greeting, default: 0.0] += w
            }
            if let signOff = detectedSignOff(in: text) {
                signOffWeight += w
                signOffFrequency[signOff, default: 0.0] += w
            }

            if let first = text.first(where: { !$0.isWhitespace }), first.isLowercase {
                lowercaseWeight += w
            }

            let fullRange = NSRange(text.startIndex..., in: text)
            if contractionRegex.firstMatch(in: text, range: fullRange) != nil {
                contractionWeight += w
            }
            if text.contains("!") {
                exclamationWeight += w
            }
            if text.contains("—") {
                emDashWeight += w
            }
            if bulletLineRegex.firstMatch(in: text, range: fullRange) != nil {
                bulletWeight += w
            }

            for cliche in MailVoiceGate.aiCliches {
                if MailVoiceGate.matches(pattern: cliche.pattern, in: text) {
                    clicheWeights[cliche.code, default: 0.0] += w
                }
            }
        }

        let denom = totalWeight > 0 ? totalWeight : Double(pool.count)
        let medianSentence = weightedQuantile(sentencePairs, quantile: 0.5) ?? 0.0
        let burstiness = weightedStandardDeviation(sentencePairs)

        let topGreetings = greetingFrequency
            .filter { $0.value / denom >= 0.10 }
            .sorted {
                if abs($0.value - $1.value) > 1e-12 { return $0.value > $1.value }
                return $0.key < $1.key
            }
            .prefix(2)
            .map(\.key)

        let signOffRate = signOffWeight / denom
        let topSignOff: String? = signOffRate >= 0.40
            ? signOffFrequency
                .filter { $0.value / denom >= 0.25 }
                .sorted {
                    if abs($0.value - $1.value) > 1e-12 { return $0.value > $1.value }
                    return $0.key < $1.key
                }
                .first?.key
            : nil

        var rates: [String: Double] = [:]
        for cliche in MailVoiceGate.aiCliches {
            rates[cliche.code] = clicheWeights[cliche.code, default: 0.0] / denom
        }

        return MailVoiceMetrics(
            sampleCount: pool.count,
            medianWordCount: medianWords,
            p75WordCount: p75Words,
            medianSentenceWords: medianSentence,
            sentenceBurstinessStd: burstiness,
            greetingRate: greetingWeight / denom,
            topGreetings: topGreetings,
            signOffRate: signOffRate,
            topSignOff: topSignOff,
            lowercaseStartRate: lowercaseWeight / denom,
            contractionRate: contractionWeight / denom,
            exclamationRate: exclamationWeight / denom,
            emDashRate: emDashWeight / denom,
            bulletListRate: bulletWeight / denom,
            observedClicheRates: rates
        )
    }

    static func elapsedMillis(from earlierMillis: Int64, to laterMillis: Int64) -> Int64 {
        let diff = laterMillis.subtractingReportingOverflow(earlierMillis)
        if diff.overflow {
            return laterMillis >= earlierMillis ? Int64.max : 0
        }
        return max(0, diff.partialValue)
    }

    private static func recencyWeight(for sample: MailVoiceSample, referenceDateMillis: Int64) -> Double {
        let ageDays = Double(elapsedMillis(from: sample.sentAtMillis, to: referenceDateMillis)) / millisPerDay
        return pow(0.5, ageDays / recencyHalfLifeDays)
    }

    private static func detectedGreeting(in text: String) -> String? {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for rule in greetingRules {
            if trimmed.range(of: rule.pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                return rule.label
            }
        }
        return nil
    }

    private static func detectedSignOff(in text: String) -> String? {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.count >= 2, let last = lines.last, (2...24).contains(last.count) else { return nil }
        if let endChar = last.last, ".?!:;".contains(endChar) { return nil }
        let words = last.split(whereSeparator: \.isWhitespace).map(String.init)
        guard (1...2).contains(words.count) else { return nil }
        let validNameWords = words.allSatisfy { word in
            guard let first = word.first, first.isUppercase, first.isLetter else { return false }
            guard word.contains(where: \.isLowercase) else { return false }
            return word.allSatisfy { $0.isLetter || $0 == "-" || $0 == "'" || $0 == "’" }
        }
        guard validNameWords else { return nil }
        if words.count == 1 && nonSignOffLineWords.contains(words[0].lowercased()) { return nil }
        return last
    }

    private static func sentenceWordCounts(in text: String) -> [Double] {
        var counts: [Double] = []
        var current = 0
        for token in text.split(whereSeparator: \.isWhitespace) {
            current += 1
            if let last = token.last, ".!?".contains(last) {
                counts.append(Double(current))
                current = 0
            }
        }
        if current > 0 {
            counts.append(Double(current))
        }
        return counts
    }

    private static func alphabeticWords(in text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.contains(where: \.isLetter) }
    }

    private static func normalizedDedupeKey(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func domain(of address: String) -> String? {
        guard let at = address.lastIndex(of: "@") else { return nil }
        let host = address[address.index(after: at)...].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return host.isEmpty ? nil : host
    }

    private static func weightedQuantile<T: Comparable>(_ pairs: [(value: T, weight: Double)], quantile: Double) -> T? {
        guard !pairs.isEmpty else { return nil }
        let sorted = pairs.sorted { $0.value < $1.value }
        let totalWeight = sorted.reduce(0.0) { $0 + $1.weight }
        guard totalWeight > 0 else { return sorted[sorted.count / 2].value }
        let target = quantile * totalWeight
        var cumulative = 0.0
        for pair in sorted {
            cumulative += pair.weight
            if cumulative + 1e-12 >= target {
                return pair.value
            }
        }
        return sorted[sorted.count - 1].value
    }

    private static func weightedStandardDeviation(_ pairs: [(value: Double, weight: Double)]) -> Double {
        guard pairs.count >= 2 else { return 0.0 }
        let totalWeight = pairs.reduce(0.0) { $0 + $1.weight }
        guard totalWeight > 0 else { return 0.0 }
        let mean = pairs.reduce(0.0) { $0 + $1.value * $1.weight } / totalWeight
        let variance = pairs.reduce(0.0) { $0 + $1.weight * ($1.value - mean) * ($1.value - mean) } / totalWeight
        return sqrt(variance)
    }
}
#endif

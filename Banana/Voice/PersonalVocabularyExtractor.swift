#if BANANA_FEATURE_VOICE
import Foundation
import NaturalLanguage
#if canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
#if !BANANA_PUBLIC
import GRDB
#endif

struct VocabularySourceDocument: Sendable {
    let id: String
    let source: String
    let timestampMs: Int64
    let fromMe: Bool
    let text: String
    let namedPeople: [String]
    let domains: [String]
    let contactKeys: [String]

    init(
        id: String,
        source: String,
        timestampMs: Int64,
        fromMe: Bool,
        text: String,
        namedPeople: [String] = [],
        domains: [String] = [],
        contactKeys: [String] = []
    ) {
        self.id = id
        self.source = source
        self.timestampMs = timestampMs
        self.fromMe = fromMe
        self.text = text
        self.namedPeople = namedPeople
        self.domains = domains
        self.contactKeys = contactKeys
    }
}

enum PersonalVocabularyExtractor {
    static let halfLifeDays = 60.0
    static let defaultMaxEntries = 250

    private struct CandidateObservation {
        let display: String
        let category: VocabularyTermCategory
        let contextID: String
        let source: String
        let timestampMs: Int64
        let fromMe: Bool
        let contactKeys: [String]
        let trustedEntity: Bool
    }

    private struct AggregatedCandidate {
        var displayCounts: [String: Double] = [:]
        var bestCategory: VocabularyTermCategory
        var categoryWeight: Double = 0
        var weightedScore: Double = 0
        var occurrences: Int = 0
        var contexts: Set<String> = []
        var sources: Set<String> = []
        var contactKeyWeights: [String: Double] = [:]
        var lastSeenMs: Int64 = 0
        var fromMeCount: Int = 0
        var trustedEntityCount: Int = 0
    }

    static func extract(
        from documents: [VocabularySourceDocument],
        now: Date = Date(),
        maxEntries: Int = defaultMaxEntries,
        commonWordCheck: (@Sendable (String) -> Bool)? = nil
    ) -> DerivedVocabularySnapshot {
        let nowMs = Int64(now.timeIntervalSince1970 * 1_000)
        var aggregates: [String: AggregatedCandidate] = [:]

        for doc in documents {
            let cleaned = stripNoise(from: doc.text)
            let observations = extractObservations(from: doc, cleanedText: cleaned, commonWordCheck: commonWordCheck)
            guard !observations.isEmpty else { continue }

            let ageMs = max(Int64(0), nowMs - doc.timestampMs)
            let ageDays = Double(ageMs) / 86_400_000.0
            let decay = exp(-log(2.0) * ageDays / halfLifeDays)
            let sourceWeight: Double = doc.fromMe ? 3.0 : (doc.source == "calendar" || doc.source == "notes" ? 2.0 : 1.0)
            let observationWeight = sourceWeight * decay

            var docTermsSeen = Set<String>()
            for obs in observations {
                let canonical = normalizeTerm(obs.display)
                guard isAcceptableTerm(canonical, category: obs.category, commonWordCheck: commonWordCheck) else { continue }
                let key = canonical.lowercased()
                guard docTermsSeen.insert(key).inserted else { continue }

                var entry = aggregates[key] ?? AggregatedCandidate(bestCategory: obs.category)
                entry.displayCounts[canonical, default: 0] += observationWeight
                if categoryPriority(obs.category) >= categoryPriority(entry.bestCategory) {
                    entry.bestCategory = obs.category
                }
                entry.weightedScore += observationWeight
                entry.occurrences += 1
                entry.contexts.insert(obs.contextID)
                entry.sources.insert(obs.source)
                for contactKey in obs.contactKeys {
                    let cleanKey = contactKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !cleanKey.isEmpty {
                        entry.contactKeyWeights[cleanKey, default: 0] += observationWeight
                    }
                }
                if obs.timestampMs > entry.lastSeenMs { entry.lastSeenMs = obs.timestampMs }
                if obs.fromMe { entry.fromMeCount += 1 }
                if obs.trustedEntity { entry.trustedEntityCount += 1 }
                aggregates[key] = entry
            }
        }

        var entries: [DerivedVocabularyEntry] = []
        entries.reserveCapacity(aggregates.count)

        for (_, agg) in aggregates {
            let distinctContexts = agg.contexts.count
            let passesDiversityGate: Bool
            switch agg.bestCategory {
            case .person, .organization, .acronym, .technical:
                passesDiversityGate = distinctContexts >= 1
            case .domainWord:
                passesDiversityGate = distinctContexts >= 2 || (agg.fromMeCount >= 1 && agg.occurrences >= 2)
            case .phrase:
                passesDiversityGate = agg.trustedEntityCount >= 1 || distinctContexts >= 2 || (agg.fromMeCount >= 1 && agg.occurrences >= 2)
            }
            guard passesDiversityGate else { continue }

            let bestDisplay = agg.displayCounts.max {
                if $0.value != $1.value { return $0.value < $1.value }
                return $0.key > $1.key
            }?.key ?? ""
            guard !bestDisplay.isEmpty else { continue }

            let categoryBoost: Double = switch agg.bestCategory {
            case .person, .organization: 1.35
            case .acronym, .technical: 1.25
            case .phrase: 1.15
            case .domainWord: 1.0
            }
            let score = log(1.0 + agg.weightedScore) * (1.0 + log(1.0 + Double(distinctContexts))) * categoryBoost
            let topContacts = agg.contactKeyWeights
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(8)
                .map(\.key)

            entries.append(
                DerivedVocabularyEntry(
                    term: bestDisplay,
                    category: agg.bestCategory,
                    score: score,
                    occurrences: agg.occurrences,
                    distinctContexts: distinctContexts,
                    lastSeenMs: agg.lastSeenMs,
                    sources: agg.sources.sorted(),
                    contactKeys: Array(topContacts)
                )
            )
        }

        entries.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.lastSeenMs != $1.lastSeenMs { return $0.lastSeenMs > $1.lastSeenMs }
            return $0.term < $1.term
        }

        return DerivedVocabularySnapshot(
            schemaVersion: DerivedVocabularySnapshot.currentSchemaVersion,
            updatedAtMs: nowMs,
            entries: Array(entries.prefix(max(0, maxEntries)))
        )
    }

    static func defaultPlatformCommonWordCheck(_ word: String) -> Bool {
        let lower = word.lowercased()
        if commonEnglishWords.contains(lower) { return true }
        #if canImport(AppKit) && !targetEnvironment(macCatalyst)
        return AppKitWordCache.shared.isKnownWord(lower)
        #else
        return false
        #endif
    }

    private static func extractObservations(
        from doc: VocabularySourceDocument,
        cleanedText: String,
        commonWordCheck: (@Sendable (String) -> Bool)?
    ) -> [CandidateObservation] {
        var observations: [CandidateObservation] = []
        let checker = commonWordCheck ?? defaultPlatformCommonWordCheck

        for rawPerson in doc.namedPeople {
            let cleaned = cleanPersonName(rawPerson)
            guard !cleaned.isEmpty, !isAutomatedDisplayName(cleaned) else { continue }
            observations.append(CandidateObservation(
                display: cleaned,
                category: .person,
                contextID: doc.id,
                source: doc.source,
                timestampMs: doc.timestampMs,
                fromMe: doc.fromMe,
                contactKeys: doc.contactKeys,
                trustedEntity: true
            ))
        }

        for rawDomain in doc.domains {
            let lowerDomain = rawDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !lowerDomain.isEmpty, !publicDomains.contains(lowerDomain), let orgStem = organizationName(fromDomain: lowerDomain) else { continue }
            observations.append(CandidateObservation(
                display: orgStem,
                category: .organization,
                contextID: doc.id,
                source: doc.source,
                timestampMs: doc.timestampMs,
                fromMe: doc.fromMe,
                contactKeys: doc.contactKeys,
                trustedEntity: true
            ))
        }

        guard !cleanedText.isEmpty else { return observations }

        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = cleanedText
        tagger.enumerateTags(in: cleanedText.startIndex..<cleanedText.endIndex, unit: .word, scheme: .nameType, options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            guard let tag, tag == .personalName || tag == .organizationName || tag == .placeName else { return true }
            let fragment = String(cleanedText[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            let wordCount = fragment.split(whereSeparator: \.isWhitespace).count
            let category: VocabularyTermCategory = switch tag {
            case .personalName: .person
            case .organizationName: wordCount > 1 ? .phrase : .organization
            default: wordCount > 1 ? .phrase : .domainWord
            }
            observations.append(CandidateObservation(
                display: fragment,
                category: category,
                contextID: doc.id,
                source: doc.source,
                timestampMs: doc.timestampMs,
                fromMe: doc.fromMe,
                contactKeys: doc.contactKeys,
                trustedEntity: true
            ))
            return true
        }

        let rawTokens = cleanedText
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: trimPunctuation) }
            .filter { !$0.isEmpty }

        for token in rawTokens {
            if isAcronymToken(token, commonWordCheck: checker) {
                observations.append(CandidateObservation(
                    display: token,
                    category: .acronym,
                    contextID: doc.id,
                    source: doc.source,
                    timestampMs: doc.timestampMs,
                    fromMe: doc.fromMe,
                    contactKeys: doc.contactKeys,
                    trustedEntity: false
                ))
            } else if isTechnicalIdentifier(token) {
                observations.append(CandidateObservation(
                    display: token,
                    category: .technical,
                    contextID: doc.id,
                    source: doc.source,
                    timestampMs: doc.timestampMs,
                    fromMe: doc.fromMe,
                    contactKeys: doc.contactKeys,
                    trustedEntity: false
                ))
            } else if isDomainWordCandidate(token, commonWordCheck: checker) {
                let normalized = token == token.uppercased() ? token.lowercased() : token
                observations.append(CandidateObservation(
                    display: normalized,
                    category: .domainWord,
                    contextID: doc.id,
                    source: doc.source,
                    timestampMs: doc.timestampMs,
                    fromMe: doc.fromMe,
                    contactKeys: doc.contactKeys,
                    trustedEntity: false
                ))
            }
        }

        let sentenceTokens = cleanedText.components(separatedBy: .newlines)
        for line in sentenceTokens {
            let parts = line.split(whereSeparator: \.isWhitespace).map { String($0) }
            var run: [String] = []
            func flushRun() {
                defer { run.removeAll(keepingCapacity: true) }
                guard run.count >= 2 else { return }
                let maxSpan = min(3, run.count)
                for n in 2...maxSpan {
                    for start in 0...(run.count - n) {
                        let phrase = run[start..<(start + n)].joined(separator: " ")
                        observations.append(CandidateObservation(
                            display: phrase,
                            category: .phrase,
                            contextID: doc.id,
                            source: doc.source,
                            timestampMs: doc.timestampMs,
                            fromMe: doc.fromMe,
                            contactKeys: doc.contactKeys,
                            trustedEntity: false
                        ))
                    }
                }
            }
            for raw in parts {
                let trimmed = raw.trimmingCharacters(in: trimPunctuation)
                let hadTerminal = raw.last.map { ".!?,;:".contains($0) } ?? false
                if isTitleCasePhraseToken(trimmed) {
                    run.append(trimmed)
                    if hadTerminal { flushRun() }
                } else {
                    flushRun()
                }
            }
            flushRun()
        }

        return observations
    }

    private static func stripNoise(from text: String) -> String {
        guard !text.isEmpty else { return "" }
        let nonQuotedLines = text
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(">") }
            .joined(separator: "\n")
        var cleaned = nonQuotedLines
        for regex in [urlRegex, emailRegex, uuidRegex, hexHashRegex] {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: " ")
        }
        return cleaned
    }

    private static func cleanPersonName(_ raw: String) -> String {
        let stripped = raw
            .replacingOccurrences(of: "\"", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .punctuationCharacters)
        guard !stripped.contains("@"), !stripped.contains("://") else { return "" }
        return stripped
    }

    private static func isAutomatedDisplayName(_ name: String) -> Bool {
        let lower = name.lowercased()
        for prefix in automatedPrefixes where lower == prefix || lower.contains(prefix) {
            return true
        }
        return false
    }

    private static func organizationName(fromDomain domain: String) -> String? {
        let labels = domain.split(separator: ".").map(String.init)
        guard let first = labels.first, first.count >= 3 else { return nil }
        if genericSubdomains.contains(first), labels.count >= 2, labels[1].count >= 3 {
            return labels[1].prefix(1).uppercased() + labels[1].dropFirst()
        }
        if genericSubdomains.contains(first) { return nil }
        return first.prefix(1).uppercased() + first.dropFirst()
    }

    private static func isAcronymToken(_ token: String, commonWordCheck: (String) -> Bool) -> Bool {
        let cleaned = token.replacingOccurrences(of: "'s", with: "").replacingOccurrences(of: "’s", with: "")
        guard cleaned.count >= 2, cleaned.count <= 6 else { return false }
        let letters = cleaned.filter(\.isLetter)
        let digits = cleaned.filter(\.isNumber)
        guard !letters.isEmpty, letters.count + digits.count == cleaned.count else { return false }
        guard letters.allSatisfy(\.isUppercase) else { return false }
        let lower = cleaned.lowercased()
        if genericShortTokens.contains(lower) { return false }
        if quarterRegex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)) != nil { return false }
        if commonWordCheck(lower) && cleaned.count >= 2 && lower != "ai" && lower != "okrs" {
            return false
        }
        return true
    }

    private static func isTechnicalIdentifier(_ token: String) -> Bool {
        guard token.count >= 3, token.count <= 32 else { return false }
        if token.contains("/") || token.contains("-") {
            let parts = token.split(whereSeparator: { $0 == "/" || $0 == "-" })
            guard parts.count >= 2, parts.allSatisfy({ $0.count >= 2 && $0.contains(where: \.isLetter) }) else { return false }
            let hasUpper = token.contains(where: \.isUppercase)
            let hasDigit = token.contains(where: \.isNumber)
            let slash = token.contains("/")
            return hasUpper || hasDigit || slash
        }
        var transitions = 0
        let chars = Array(token)
        guard chars.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
        for i in 1..<chars.count {
            if chars[i - 1].isLowercase && chars[i].isUppercase { transitions += 1 }
        }
        return transitions >= 1
    }

    private static func isDomainWordCandidate(_ token: String, commonWordCheck: (String) -> Bool) -> Bool {
        guard token.count >= 4, token.count <= 32 else { return false }
        guard token.allSatisfy({ $0.isLetter }) else { return false }
        let lower = token.lowercased()
        if commonEnglishWords.contains(lower) { return false }
        return !commonWordCheck(lower)
    }

    private static func isTitleCasePhraseToken(_ token: String) -> Bool {
        guard token.count >= 2, token.count <= 24, let first = token.first else { return false }
        guard first.isUppercase, token.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return false }
        let lower = token.lowercased()
        return !commonSentenceStarters.contains(lower)
    }

    private static func normalizeTerm(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isAcceptableTerm(
        _ term: String,
        category: VocabularyTermCategory,
        commonWordCheck: ((String) -> Bool)?
    ) -> Bool {
        guard term.count >= 2, term.count <= 48 else { return false }
        guard term.contains(where: \.isLetter) else { return false }
        let lower = term.lowercased()
        if commonEnglishWords.contains(lower) { return false }
        if category == .phrase {
            let parts = term.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
            if parts.count < 2 || parts.count > 4 { return false }
            if parts.allSatisfy({ commonEnglishWords.contains($0) || (commonWordCheck?($0) ?? false) && parts.count <= 2 }) {
                return false
            }
        }
        return true
    }

    private static func categoryPriority(_ category: VocabularyTermCategory) -> Int {
        switch category {
        case .domainWord: 1
        case .phrase: 2
        case .technical: 3
        case .acronym: 4
        case .organization: 5
        case .person: 6
        }
    }

    private static let trimPunctuation = CharacterSet.punctuationCharacters.union(.symbols)
    private static let urlRegex = try! NSRegularExpression(pattern: #"https?://\S+"#, options: [.caseInsensitive])
    private static let emailRegex = try! NSRegularExpression(pattern: #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, options: [.caseInsensitive])
    private static let uuidRegex = try! NSRegularExpression(pattern: #"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#, options: [.caseInsensitive])
    private static let hexHashRegex = try! NSRegularExpression(pattern: #"\b[0-9a-f]{8,}\b"#, options: [.caseInsensitive])
    private static let quarterRegex = try! NSRegularExpression(pattern: #"^Q[1-4]$"#, options: [])

    private static let publicDomains: Set<String> = [
        "gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com",
        "outlook.com", "hotmail.com", "live.com", "yahoo.com", "proton.me",
        "protonmail.com", "fastmail.com", "aol.com", "example.com", "plan.example",
    ]

    private static let genericSubdomains: Set<String> = [
        "mail", "mx", "noreply", "notify", "notifications", "email", "news", "updates", "support",
    ]

    private static let automatedPrefixes = [
        "no-reply", "noreply", "do-not-reply", "mailer-daemon", "notifications", "newsletter",
        "support", "billing", "unsubscribe", "postmaster",
    ]

    private static let genericShortTokens: Set<String> = [
        "am", "an", "as", "at", "be", "by", "do", "go", "he", "hi", "if", "in", "is", "it", "me",
        "my", "no", "of", "oh", "ok", "on", "or", "pm", "so", "to", "up", "us", "we",
        "all", "and", "any", "are", "but", "can", "day", "did", "end", "for", "get", "got", "had",
        "has", "her", "him", "his", "how", "its", "may", "new", "not", "now", "off", "old", "one",
        "our", "out", "own", "per", "put", "run", "saw", "say", "see", "set", "she", "the", "too",
        "two", "use", "was", "way", "who", "why", "yes", "yet", "you", "mon", "tue", "wed", "thu",
        "fri", "sat", "sun", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "oct", "nov", "dec",
    ]

    private static let commonSentenceStarters: Set<String> = [
        "after", "all", "also", "and", "another", "any", "are", "as", "at", "because", "before",
        "both", "but", "can", "check", "could", "did", "do", "does", "each", "even", "every", "first",
        "for", "from", "good", "great", "have", "here", "hey", "hi", "hello", "how", "if", "in",
        "into", "is", "it", "just", "last", "let", "like", "make", "many", "may", "monday", "tuesday",
        "wednesday", "thursday", "friday", "saturday", "sunday", "more", "most", "much", "must", "my",
        "need", "never", "new", "next", "no", "not", "now", "of", "ok", "okay", "on", "one", "only",
        "open", "or", "other", "our", "out", "over", "please", "read", "right", "said", "same", "save",
        "see", "send", "sent", "she", "should", "show", "since", "so", "some", "soon", "start", "still",
        "such", "sure", "take", "tell", "than", "thank", "thanks", "that", "the", "their", "them", "then",
        "there", "these", "they", "this", "those", "time", "to", "today", "tomorrow", "under", "up", "us",
        "use", "very", "want", "was", "we", "week", "well", "were", "what", "when", "where", "which",
        "while", "will", "with", "would", "year", "yes", "yet", "you", "your",
    ]

    private static let commonEnglishWords: Set<String> = commonSentenceStarters.union([
        "about", "above", "access", "account", "across", "action", "active", "actually", "added",
        "address", "after", "again", "against", "agree", "agreed", "ahead", "almost", "alone",
        "along", "already", "always", "among", "amount", "answer", "anyone", "anything", "anyway",
        "anywhere", "appear", "apply", "approach", "april", "around", "arrive", "asked", "assume",
        "attached", "attend", "audio", "august", "available", "away", "back", "balance", "based",
        "basic", "became", "become", "begin", "behind", "believe", "below", "best", "better",
        "between", "beyond", "bigger", "billing", "block", "board", "body", "book", "both",
        "break", "brief", "bring", "budget", "build", "building", "built", "business", "busy",
        "calendar", "call", "called", "came", "cancel", "canceled", "cancelled", "card", "care",
        "case", "catch", "center", "certain", "change", "changed", "changes", "check", "checked",
        "cheers", "choose", "city", "class", "clean", "clear", "clearly", "client", "close",
        "closed", "code", "comes", "coming", "comment", "common", "company", "compare", "complete",
        "completed", "confirm", "confirmed", "connect", "consider", "contact", "continue", "control",
        "copy", "correct", "cost", "could", "count", "course", "cover", "create", "created", "credit",
        "current", "custom", "daily", "data", "date", "dates", "days", "deal", "december", "decide",
        "decided", "default", "delete", "deleted", "deliver", "design", "detail", "details", "device",
        "different", "direct", "discuss", "discussed", "display", "document", "done", "double",
        "down", "download", "draft", "drive", "during", "early", "easier", "easily", "edit",
        "either", "else", "email", "emails", "empty", "enable", "enabled", "enough", "enter",
        "entire", "episode", "error", "errors", "evening", "event", "events", "ever", "example",
        "existing", "expect", "expected", "extra", "fact", "failed", "failure", "false", "family",
        "fast", "feature", "february", "feed", "feedback", "feel", "file", "files", "fill", "filter",
        "final", "finally", "find", "fine", "finish", "finished", "fixed", "focus", "folder",
        "follow", "following", "food", "forward", "found", "four", "free", "full", "future",
        "game", "general", "give", "given", "gives", "goal", "goals", "going", "gone", "group",
        "guess", "half", "hand", "handle", "happen", "happened", "hard", "having", "head", "health",
        "hear", "heard", "help", "helpful", "high", "higher", "history", "hold", "home", "hope",
        "hour", "hours", "house", "however", "huge", "human", "idea", "ideas", "ignore", "important",
        "include", "included", "including", "index", "info", "information", "input", "inside",
        "install", "installed", "instead", "internal", "invite", "issue", "issues", "item", "items",
        "january", "join", "july", "june", "keep", "kept", "kind", "knew", "know", "known", "label",
        "large", "later", "latest", "launch", "lead", "learn", "least", "leave", "left", "less",
        "letter", "level", "library", "life", "light", "likely", "limit", "line", "lines", "link",
        "list", "listed", "listen", "listening", "little", "live", "local", "location", "long",
        "longer", "look", "looked", "looking", "looks", "lost", "love", "lower", "lunch", "made",
        "mail", "main", "makes", "making", "manage", "manager", "march", "mark", "market", "match",
        "matched", "matter", "mean", "meaning", "means", "media", "meet", "meeting", "meetings",
        "member", "members", "memory", "mention", "mentioned", "message", "messages", "middle",
        "might", "mind", "minute", "minutes", "missing", "mobile", "mode", "model", "models",
        "moment", "money", "month", "months", "morning", "move", "moved", "moving", "multiple",
        "music", "name", "named", "names", "near", "needed", "needs", "network", "news", "night",
        "none", "normal", "note", "notes", "nothing", "notice", "november", "number", "numbers",
        "object", "october", "offer", "office", "often", "older", "once", "online", "opening",
        "option", "options", "order", "ordered", "original", "others", "outside", "overall", "owner",
        "page", "pages", "paid", "pair", "part", "partial", "particular", "parts", "pass", "passed",
        "past", "path", "pause", "pending", "people", "percent", "perfect", "perform", "period",
        "person", "personal", "phone", "photo", "phrase", "pick", "place", "plan", "planning",
        "plans", "play", "player", "playing", "plus", "podcast", "podcasts", "point", "points",
        "policy", "possible", "post", "practice", "prefer", "prepare", "prepared", "present",
        "preserve", "preserved", "press", "pretty", "previous", "price", "primary", "print",
        "private", "probably", "problem", "process", "product", "profile", "program", "progress",
        "project", "projects", "prompt", "proof", "protect", "provide", "provided", "public",
        "pull", "push", "quality", "quarter", "quarterly", "question", "questions", "quick",
        "quickly", "quiet", "quite", "quote", "quoted", "range", "rate", "rather", "ready", "real",
        "really", "reason", "recap", "receive", "received", "recent", "recently", "record",
        "recorded", "records", "recovery", "reduce", "reference", "refresh", "regard", "regards",
        "regular", "related", "release", "remain", "remaining", "remains", "remember", "remind",
        "reminder", "reminders", "remote", "remove", "removed", "repeat", "replace", "replied",
        "reply", "report", "reports", "request", "requested", "require", "required", "reset",
        "response", "rest", "result", "results", "resume", "retain", "return", "returned",
        "review", "reviewed", "room", "round", "route", "routine", "routines", "rule", "rules",
        "running", "safe", "sample", "save", "saved", "says", "scan", "schedule", "scheduled",
        "school", "score", "screen", "search", "second", "seconds", "section", "security", "seem",
        "seems", "seen", "select", "selected", "self", "sending", "sends", "sense", "sentence",
        "separate", "september", "series", "server", "service", "session", "settings", "seven",
        "several", "share", "shared", "sheet", "short", "shown", "shows", "side", "sign", "signal",
        "simple", "single", "site", "size", "sleep", "slide", "slides", "small", "smart", "smoke",
        "somebody", "someone", "something", "sometimes", "sorry", "sort", "sound", "source",
        "sources", "space", "speak", "speaker", "speakers", "speaking", "specific", "speech",
        "speed", "spend", "spent", "split", "spoken", "standard", "started", "starting", "state",
        "status", "stay", "step", "steps", "stop", "stopped", "store", "story", "stream", "street",
        "strong", "structure", "stuff", "style", "subject", "submit", "such", "summary", "support",
        "suppose", "sync", "synced", "system", "table", "taken", "takes", "taking", "talk",
        "talking", "target", "task", "tasks", "team", "teams", "telling", "tells", "term", "terms",
        "test", "testing", "text", "thank", "therefore", "thing", "things", "thinking", "third",
        "thought", "thread", "threads", "three", "through", "times", "title", "today", "together",
        "told", "tomorrow", "tone", "took", "tool", "tools", "topic", "total", "touch", "track",
        "tracking", "transcript", "transfer", "travel", "tree", "trend", "trends", "trial",
        "tried", "tries", "true", "trust", "trying", "turn", "turns", "twice", "type", "typed",
        "unable", "understand", "unique", "unit", "unless", "until", "update", "updated", "updates",
        "upload", "upon", "upper", "usage", "used", "user", "users", "using", "usual", "usually",
        "valid", "value", "values", "various", "verify", "version", "view", "voice", "wait",
        "waiting", "wake", "wants", "watch", "water", "ways", "weather", "weeks", "welcome", "went",
        "west", "whatever", "whether", "whole", "whom", "whose", "wide", "window", "within",
        "without", "word", "words", "worked", "working", "works", "workout", "workouts", "world",
        "worse", "worst", "worth", "write", "writing", "written", "wrong", "wrote", "years",
        "yesterday", "young", "zero",
    ])
}

#if canImport(AppKit) && !targetEnvironment(macCatalyst)
private final class AppKitWordCache: @unchecked Sendable {
    static let shared = AppKitWordCache()
    private let lock = NSLock()
    private var cache: [String: Bool] = [:]

    func isKnownWord(_ lower: String) -> Bool {
        lock.lock()
        if let cached = cache[lower] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let range = NSSpellChecker.shared.checkSpelling(of: lower, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
        let known = range.location == NSNotFound
        lock.lock()
        if cache.count >= 4096 { cache.removeAll(keepingCapacity: true) }
        cache[lower] = known
        lock.unlock()
        return known
    }
}
#endif

#if !BANANA_PUBLIC
enum PersonalVocabularyMailReader {
    static let accountsSQL = "SELECT account_pk, email FROM account WHERE account_pk > 0 ORDER BY account_pk ASC LIMIT ?"
    static let labelsSQL = "SELECT label_pk, gmail_id FROM label WHERE account_pk = ? AND gmail_id IN ('SENT', 'INBOX')"
    static let recentLabelMessagesSQL = """
        SELECT m.msg_pk, m.gmail_id, m.thread_pk, m.internal_date, m.flags, m.from_addr, m.from_name, m.subject, m.snippet, m.recipients, m.list_id
        FROM message_label ml
        JOIN message m ON m.msg_pk = ml.msg_pk
        WHERE ml.label_pk = ? AND m.vis IN (0, 4) AND m.fetch_state > 0
        ORDER BY ml.msg_pk DESC
        LIMIT ?
        """

    static func loadDocuments(directories: MailDirectories, messageLimitPerLabel: Int = 400, bodyLimit: Int = 80) -> [VocabularySourceDocument] {
        guard FileManager.default.fileExists(atPath: directories.indexDatabase.path(percentEncoded: false)) else { return [] }
        var config = Configuration()
        config.readonly = true
        config.busyMode = .timeout(1)
        #if os(iOS)
        config.observesSuspensionNotifications = true
        #endif
        guard let indexDB = try? DatabaseQueue(path: directories.indexDatabase.path(percentEncoded: false), configuration: config) else {
            return []
        }

        let blobsDB: DatabaseQueue? = FileManager.default.fileExists(atPath: directories.blobsDatabase.path(percentEncoded: false))
            ? (try? DatabaseQueue(path: directories.blobsDatabase.path(percentEncoded: false), configuration: config))
            : nil

        return (try? indexDB.read { db in
            let accountRows = try Row.fetchAll(db, sql: accountsSQL, arguments: [8])
            var docs: [VocabularySourceDocument] = []
            var seenMessages = Set<String>()
            var authoredBodyRequest: [(account: String, gmailID: String, docIndex: Int)] = []

            for accountRow in accountRows {
                let accountPK: Int64 = accountRow["account_pk"]
                let email: String = (accountRow["email"] as String).lowercased()
                let labelRows = try Row.fetchAll(db, sql: labelsSQL, arguments: [accountPK])
                for labelRow in labelRows {
                    let labelPK: Int64 = labelRow["label_pk"]
                    let msgRows = try Row.fetchAll(db, sql: recentLabelMessagesSQL, arguments: [labelPK, messageLimitPerLabel])
                    for row in msgRows {
                        if let listID = row["list_id"] as String?, !listID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            continue
                        }
                        let gmailID: String = row["gmail_id"]
                        let dedupKey = email + "|" + gmailID
                        guard seenMessages.insert(dedupKey).inserted else { continue }

                        let threadPK: Int64 = row["thread_pk"]
                        let dateMs: Int64 = row["internal_date"]
                        let flags = MailMessageFlags(rawValue: row["flags"])
                        let fromMe = flags.contains(.fromMe)
                        let fromAddr = (row["from_addr"] as String? ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        let fromName = (row["from_name"] as String? ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let subject = row["subject"] as String? ?? ""
                        let snippet = row["snippet"] as String? ?? ""

                        var recipientEmails: [String] = []
                        if let json = row["recipients"] as String?,
                           let decoded = try? JSONDecoder().decode(MailMessageImporter.Recipients.self, from: Data(json.utf8)) {
                            recipientEmails = (decoded.to + decoded.cc).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
                        }

                        var people: [String] = []
                        if !fromMe && !fromName.isEmpty { people.append(fromName) }

                        var allAddresses = recipientEmails
                        if !fromAddr.isEmpty { allAddresses.append(fromAddr) }
                        let domains = allAddresses.compactMap(domain(of:))
                        let contactKeys = contactKeys(names: people, addresses: allAddresses, domains: domains)

                        let combinedText = [subject, snippet].filter { !$0.isEmpty }.joined(separator: "\n")
                        let docIndex = docs.count
                        docs.append(VocabularySourceDocument(
                            id: "mail:\(email):\(threadPK)",
                            source: "mail",
                            timestampMs: dateMs,
                            fromMe: fromMe,
                            text: combinedText,
                            namedPeople: people,
                            domains: domains,
                            contactKeys: contactKeys
                        ))
                        if fromMe && authoredBodyRequest.count < bodyLimit {
                            authoredBodyRequest.append((email, gmailID, docIndex))
                        }
                    }
                }
            }

            if let blobsDB, !authoredBodyRequest.isEmpty {
                let grouped = Dictionary(grouping: authoredBodyRequest, by: \.account)
                try blobsDB.read { bdb in
                    for (account, items) in grouped {
                        let ids = items.map(\.gmailID)
                        let bodies = (try? MailVoiceReader.decodeAuthoredBodies(account: account, gmailIDs: ids, in: bdb)) ?? [:]
                        for item in items {
                            if let body = bodies[item.gmailID], !body.isEmpty {
                                let existing = docs[item.docIndex]
                                docs[item.docIndex] = VocabularySourceDocument(
                                    id: existing.id,
                                    source: existing.source,
                                    timestampMs: existing.timestampMs,
                                    fromMe: existing.fromMe,
                                    text: existing.text.isEmpty ? body : existing.text + "\n" + body,
                                    namedPeople: existing.namedPeople,
                                    domains: existing.domains,
                                    contactKeys: existing.contactKeys
                                )
                            }
                        }
                    }
                }
            }

            return docs
        }) ?? []
    }

    private static func domain(of address: String) -> String? {
        guard let at = address.lastIndex(of: "@") else { return nil }
        let host = String(address[address.index(after: at)...]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return host.isEmpty ? nil : host
    }

    private static func contactKeys(names: [String], addresses: [String], domains: [String]) -> [String] {
        var keys: [String] = []
        keys.append(contentsOf: addresses)
        keys.append(contentsOf: domains)
        for name in names {
            let clean = name.lowercased()
            if !clean.isEmpty { keys.append(clean) }
            for token in clean.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where token.count >= 3 {
                keys.append(String(token))
            }
        }
        return keys
    }
}

enum PersonalVocabularyWhatsAppReader {
    static let recentMessagesSQL = """
        SELECT m.rowid, m.chat_jid, m.msg_id, c.kind, c.name, c.archived,
               m.ts, m.from_me, CAST(m.sender_name AS TEXT) AS sender_name,
               CAST(m.text AS TEXT) AS text, CAST(m.display_text AS TEXT) AS display_text,
               CAST(m.media_caption AS TEXT) AS media_caption,
               m.revoked, m.deleted_for_me, m.deleted_at, m.payload_purged_at,
               CAST(m.banana_payload_kind AS TEXT) AS banana_payload_kind, m.is_forwarded
        FROM messages m
        JOIN chats c ON c.jid = m.chat_jid
        WHERE m.rowid > 0
        ORDER BY m.rowid DESC
        LIMIT ?
        """
    static let restrictionCheckSQL = "SELECT 1 FROM history_classification WHERE chat = ? AND id = ? AND source = 'restriction' LIMIT 1"

    static func loadDocuments(whatsappRoot: URL, messageLimit: Int = 1500) -> [VocabularySourceDocument] {
        guard let subdirs = try? FileManager.default.contentsOfDirectory(
            at: whatsappRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var docs: [VocabularySourceDocument] = []
        for dir in subdirs {
            let dbURL = dir.appending(path: "wacli.db")
            guard FileManager.default.fileExists(atPath: dbURL.path(percentEncoded: false)) else { continue }
            var config = Configuration()
            config.readonly = true
            config.busyMode = .timeout(1)
            #if os(iOS)
            config.observesSuspensionNotifications = true
            #endif
            guard let db = try? DatabaseQueue(path: dbURL.path(percentEncoded: false), configuration: config) else { continue }

            let historyURL = dir.appending(path: "banana-history.sqlite")
            let historyDB: DatabaseQueue? = FileManager.default.fileExists(atPath: historyURL.path(percentEncoded: false))
                ? (try? DatabaseQueue(path: historyURL.path(percentEncoded: false), configuration: config))
                : nil

            let accountDocs = (try? db.read { db -> [VocabularySourceDocument] in
                let rows = try Row.fetchAll(db, sql: recentMessagesSQL, arguments: [messageLimit])
                var result: [VocabularySourceDocument] = []
                for row in rows {
                    let archived: Bool = row["archived"] ?? false
                    let revoked: Bool = row["revoked"] ?? false
                    let deletedForMe: Bool = row["deleted_for_me"] ?? false
                    let deletedAt: Int64? = row["deleted_at"]
                    let purgedAt: Int64? = row["payload_purged_at"]
                    let payloadKind: String? = row["banana_payload_kind"]
                    let forwarded: Bool = row["is_forwarded"] ?? false
                    if archived || revoked || deletedForMe || deletedAt != nil || purgedAt != nil || forwarded || payloadKind == "viewOnce" {
                        continue
                    }

                    let chatJID: String = row["chat_jid"] ?? ""
                    let msgID: String = row["msg_id"] ?? ""
                    guard !chatJID.isEmpty, !msgID.isEmpty else { continue }

                    if let historyDB {
                        let restricted = (try? historyDB.read { hdb in
                            try Int.fetchOne(hdb, sql: restrictionCheckSQL, arguments: [chatJID, msgID]) != nil
                        }) ?? false
                        if restricted { continue }
                    }

                    let chatName = (row["name"] as String? ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let senderName = (row["sender_name"] as String? ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let fromMe: Bool = row["from_me"] ?? false
                    let rawTS: Int64 = row["ts"] ?? 0
                    let tsMs = rawTS < 10_000_000_000 ? rawTS * 1_000 : rawTS

                    let body = [row["display_text"] as String?, row["text"] as String?, row["media_caption"] as String?]
                        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .first { !$0.isEmpty } ?? ""

                    var people: [String] = []
                    if !chatName.isEmpty && !chatName.contains("@") { people.append(chatName) }
                    if !fromMe && !senderName.isEmpty && !senderName.contains("@") && senderName != chatName {
                        people.append(senderName)
                    }

                    var keys: [String] = []
                    for name in people {
                        let lower = name.lowercased()
                        keys.append(lower)
                        for token in lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where token.count >= 3 {
                            keys.append(String(token))
                        }
                    }

                    if !body.isEmpty || !people.isEmpty {
                        result.append(VocabularySourceDocument(
                            id: "whatsapp:\(chatJID)",
                            source: "whatsapp",
                            timestampMs: tsMs,
                            fromMe: fromMe,
                            text: body,
                            namedPeople: people,
                            domains: [],
                            contactKeys: keys
                        ))
                    }
                }
                return result
            }) ?? []
            docs.append(contentsOf: accountDocs)
        }
        return docs
    }
}

enum PersonalVocabularyNotesReader {
    static let recentNotesSQL = """
        SELECT id, created, transcript, episodeTitle, podcastTitle, excerpt, payload
        FROM notes
        WHERE archived = 0
        ORDER BY created DESC, id ASC
        LIMIT ?
        """

    static func loadDocuments(notesDatabaseURL: URL, limit: Int = 100) -> [VocabularySourceDocument] {
        #if BANANA_MODULE_NOTES
        guard FileManager.default.fileExists(atPath: notesDatabaseURL.path(percentEncoded: false)) else { return [] }
        var config = Configuration()
        config.readonly = true
        config.busyMode = .timeout(1)
        #if os(iOS)
        config.observesSuspensionNotifications = true
        #endif
        guard let db = try? DatabaseQueue(path: notesDatabaseURL.path(percentEncoded: false), configuration: config) else { return [] }
        let decoder = JSONDecoder()

        return (try? db.read { db in
            let rows = try Row.fetchAll(db, sql: recentNotesSQL, arguments: [limit])
            return rows.compactMap { row -> VocabularySourceDocument? in
                guard let payload: Data = row["payload"],
                      let note = try? decoder.decode(VoiceNote.self, from: payload) else { return nil }
                let id: String = row["id"]
                let createdSec: Double = row["created"]
                let tsMs = Int64(createdSec * 1_000)
                let textParts = [note.context?.eventTitle, note.userNotes, note.transcript, note.context?.episodeTitle, note.context?.podcastTitle]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let people = note.context?.attendees ?? []
                let keys = people.flatMap { person -> [String] in
                    let lower = person.lowercased()
                    return [lower] + lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).filter { $0.count >= 3 }.map(String.init)
                }
                return VocabularySourceDocument(
                    id: "notes:\(id)",
                    source: "notes",
                    timestampMs: tsMs,
                    fromMe: true,
                    text: textParts.joined(separator: "\n"),
                    namedPeople: people,
                    domains: [],
                    contactKeys: keys
                )
            }
        }) ?? []
        #else
        return []
        #endif
    }
}

actor PersonalVocabularyRefresher {
    static let shared = PersonalVocabularyRefresher()
    static let refreshIntervalMs: Int64 = 6 * 3_600 * 1_000

    func refreshIfNeeded(
        force: Bool = false,
        now: Date = Date(),
        mailRoot: URL? = nil,
        whatsappRoot: URL? = nil,
        personalContextStore: PersonalContextStore = .shared,
        notesDatabaseURL: URL? = nil
    ) async {
        let nowMs = Int64(now.timeIntervalSince1970 * 1_000)
        let derivedURL = VoiceVocabulary.defaultDerivedFileURL
        let existing = VoiceVocabulary.loadDerivedSnapshot(from: derivedURL)
        if !force,
           existing.updatedAtMs > 0,
           nowMs >= existing.updatedAtMs,
           nowMs - existing.updatedAtMs < Self.refreshIntervalMs {
            return
        }

        let resolvedMailRoot = mailRoot ?? AppSupport.directory.appending(path: "BananaMail", directoryHint: .isDirectory)
        let resolvedWhatsAppRoot = whatsappRoot ?? URL.applicationSupportDirectory.appending(path: "WhatsApp", directoryHint: .isDirectory)
        let resolvedNotesDB = notesDatabaseURL ?? AppSupport.directory.appending(path: "VoiceNotes", directoryHint: .isDirectory).appending(path: "notes.sqlite")

        let snapshot = await Task.detached(priority: .utility) { () -> DerivedVocabularySnapshot in
            var docs: [VocabularySourceDocument] = []
            if let mailDirs = try? MailDirectories(root: resolvedMailRoot) {
                docs.append(contentsOf: PersonalVocabularyMailReader.loadDocuments(directories: mailDirs))
            }
            docs.append(contentsOf: PersonalVocabularyWhatsAppReader.loadDocuments(whatsappRoot: resolvedWhatsAppRoot))
            docs.append(contentsOf: Self.calendarDocuments(from: personalContextStore))
            docs.append(contentsOf: PersonalVocabularyNotesReader.loadDocuments(notesDatabaseURL: resolvedNotesDB))
            return PersonalVocabularyExtractor.extract(from: docs, now: now)
        }.value

        #if canImport(UIKit)
        let filtered = await Self.filterCommonWordsOnUIKit(snapshot)
        #else
        let filtered = snapshot
        #endif

        await MainActor.run {
            VoiceVocabulary.shared.replaceDerivedSnapshot(filtered)
        }
    }

    nonisolated private static func calendarDocuments(from store: PersonalContextStore) -> [VocabularySourceDocument] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: store.baseDirectory, includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = JSONDecoder()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        var docs: [VocabularySourceDocument] = []
        for folder in files {
            let fileURL = folder.appending(path: "profile.json")
            guard let data = try? Data(contentsOf: fileURL),
                  let profile = try? decoder.decode(PersonalContextProfile.self, from: data) else { continue }
            for contact in profile.frequentContacts {
                let tsMs = Int64((formatter.date(from: contact.lastInteractionDay)?.timeIntervalSince1970 ?? 0) * 1_000)
                let email = contact.email.lowercased()
                let domain = email.split(separator: "@").last.map(String.init)
                let people = contact.name.map { [$0] } ?? []
                let keys = [email, domain, contact.name?.lowercased()].compactMap { $0 }
                docs.append(VocabularySourceDocument(
                    id: "calendar:\(email)",
                    source: "calendar",
                    timestampMs: tsMs > 0 ? tsMs : profile.updatedAtMillis,
                    fromMe: true,
                    text: contact.contextLabel ?? "",
                    namedPeople: people,
                    domains: domain.map { [$0] } ?? [],
                    contactKeys: keys
                ))
            }
            for workflow in profile.recurringWorkflows {
                docs.append(VocabularySourceDocument(
                    id: "calendar:workflow:\(workflow.title.lowercased())",
                    source: "calendar",
                    timestampMs: profile.updatedAtMillis,
                    fromMe: true,
                    text: workflow.title,
                    namedPeople: [],
                    domains: [],
                    contactKeys: workflow.title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).filter { $0.count >= 3 }.map(String.init)
                ))
            }
        }
        return docs
    }

    #if canImport(UIKit)
    private static func filterCommonWordsOnUIKit(_ snapshot: DerivedVocabularySnapshot) async -> DerivedVocabularySnapshot {
        let domainIndices = snapshot.entries.indices.filter { snapshot.entries[$0].category == .domainWord }
        guard !domainIndices.isEmpty else { return snapshot }
        var keptIndices = Set<Int>(snapshot.entries.indices)
        let batch = domainIndices.prefix(120)
        var checked = 0
        for idx in batch {
            let word = snapshot.entries[idx].term.lowercased()
            let isKnown = await MainActor.run { () -> Bool in
                let checker = UITextChecker()
                let nsWord = word as NSString
                let misspelled = checker.rangeOfMisspelledWord(in: word, range: NSRange(location: 0, length: nsWord.length), startingAt: 0, wrap: false, language: "en")
                return misspelled.location == NSNotFound
            }
            if isKnown { keptIndices.remove(idx) }
            checked += 1
            if checked.isMultiple(of: 12) { await Task.yield() }
        }
        let nextEntries = snapshot.entries.enumerated().compactMap { keptIndices.contains($0.offset) ? $0.element : nil }
        return DerivedVocabularySnapshot(schemaVersion: snapshot.schemaVersion, updatedAtMs: snapshot.updatedAtMs, entries: nextEntries)
    }
    #endif
}
#endif
#endif

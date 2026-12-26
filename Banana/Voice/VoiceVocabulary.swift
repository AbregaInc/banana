#if BANANA_FEATURE_VOICE
import Foundation

enum VocabularyTermCategory: String, Codable, Sendable, CaseIterable {
    case person
    case organization
    case acronym
    case technical
    case domainWord
    case phrase
}

struct DerivedVocabularyEntry: Codable, Equatable, Sendable {
    let term: String
    let category: VocabularyTermCategory
    let score: Double
    let occurrences: Int
    let distinctContexts: Int
    let lastSeenMs: Int64
    let sources: [String]
    let contactKeys: [String]
}

struct DerivedVocabularySnapshot: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let updatedAtMs: Int64
    let entries: [DerivedVocabularyEntry]

    static let empty = DerivedVocabularySnapshot(schemaVersion: currentSchemaVersion, updatedAtMs: 0, entries: [])
}

struct VocabularyAlias: Codable, Hashable, Identifiable, Sendable {
    var id: String { observed.lowercased() }
    let observed: String
    let target: String
}

struct SpokenShortcut: Codable, Hashable, Identifiable, Sendable {
    var id: String { phrase.lowercased() }
    let phrase: String
    let expansion: String
}

@MainActor
final class VoiceVocabulary: ObservableObject {
    static let shared = VoiceVocabulary()
    nonisolated static let storageKey = "voicePersonalVocabulary"
    nonisolated static let suppressedStorageKey = "voiceSuppressedVocabulary"
    nonisolated static let aliasesStorageKey = "voiceVocabularyAliases"
    nonisolated static let shortcutsStorageKey = "voiceSpokenShortcuts"

    @Published private(set) var customTerms: [String] = []
    @Published private(set) var derivedEntries: [DerivedVocabularyEntry] = []
    @Published private(set) var suppressedTerms: [String] = []
    @Published private(set) var aliases: [VocabularyAlias] = []
    @Published private(set) var shortcuts: [SpokenShortcut] = []

    private let defaults: UserDefaults
    private let derivedFileURL: URL?

    nonisolated static var defaultDerivedFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appending(path: "Banana", directoryHint: .isDirectory)
            .appending(path: "derived-vocabulary.json")
    }

    init(defaults: UserDefaults = .standard, derivedFileURL: URL? = nil) {
        self.defaults = defaults
        if let derivedFileURL {
            self.derivedFileURL = derivedFileURL
        } else if defaults === UserDefaults.standard {
            self.derivedFileURL = Self.defaultDerivedFileURL
        } else {
            self.derivedFileURL = nil
        }
        let stored = defaults.stringArray(forKey: Self.storageKey) ?? []
        customTerms = Self.deduplicateTerms(stored)
        let suppressed = defaults.stringArray(forKey: Self.suppressedStorageKey) ?? []
        suppressedTerms = Self.deduplicateTerms(suppressed)
        aliases = Self.currentAliases(defaults: defaults)
        shortcuts = Self.currentShortcuts(defaults: defaults)
        if let url = self.derivedFileURL {
            derivedEntries = Self.loadDerivedSnapshot(from: url).entries
        }
    }

    var visibleDerivedEntries: [DerivedVocabularyEntry] {
        let suppressed = Set(suppressedTerms.map { $0.lowercased() })
        let custom = Set(customTerms.map { $0.lowercased() })
        return derivedEntries.filter { entry in
            let lower = entry.term.lowercased()
            return !suppressed.contains(lower) && !custom.contains(lower)
        }
    }

    func addTerm(_ raw: String) {
        let cleaned = Self.cleanTerm(raw)
        guard cleaned.count >= 2 else { return }
        restoreSuppressedTerm(cleaned)
        if customTerms.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) { return }
        customTerms = Self.deduplicateTerms(customTerms + [cleaned])
        defaults.set(customTerms, forKey: Self.storageKey)
    }

    func removeTerm(_ term: String) {
        customTerms.removeAll { $0.caseInsensitiveCompare(term) == .orderedSame }
        defaults.set(customTerms, forKey: Self.storageKey)
    }

    func removeTerms(at offsets: IndexSet) {
        var next = customTerms
        for index in offsets.sorted(by: >) where next.indices.contains(index) {
            next.remove(at: index)
        }
        customTerms = next
        defaults.set(customTerms, forKey: Self.storageKey)
    }

    func replaceDerivedSnapshot(_ snapshot: DerivedVocabularySnapshot) {
        derivedEntries = snapshot.entries
        guard let url = derivedFileURL else { return }
        Self.saveDerivedSnapshot(snapshot, to: url)
    }

    func suppressDerivedTerm(_ term: String) {
        let cleaned = Self.cleanTerm(term)
        guard cleaned.count >= 2 else { return }
        if suppressedTerms.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) { return }
        suppressedTerms = Self.deduplicateTerms(suppressedTerms + [cleaned])
        defaults.set(suppressedTerms, forKey: Self.suppressedStorageKey)
    }

    func restoreSuppressedTerm(_ term: String) {
        let before = suppressedTerms.count
        suppressedTerms.removeAll { $0.caseInsensitiveCompare(term) == .orderedSame }
        if suppressedTerms.count != before {
            defaults.set(suppressedTerms, forKey: Self.suppressedStorageKey)
        }
    }

    nonisolated static func canAddAlias(observed: String, target: String) -> Bool {
        let heard = cleanTerm(observed)
        let replacement = cleanTerm(target)
        return heard.count >= 2 && replacement.count >= 2 && heard.caseInsensitiveCompare(replacement) != .orderedSame
    }

    nonisolated static func canAddShortcut(phrase: String, expansion: String) -> Bool {
        cleanTerm(phrase).count >= 2 && !expansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func addAlias(observed rawObserved: String, target rawTarget: String) {
        guard Self.canAddAlias(observed: rawObserved, target: rawTarget) else { return }
        let observed = Self.cleanTerm(rawObserved)
        let target = Self.cleanTerm(rawTarget)
        aliases.removeAll { $0.observed.caseInsensitiveCompare(observed) == .orderedSame }
        aliases.append(VocabularyAlias(observed: observed, target: target))
        aliases.sort { $0.observed.localizedCaseInsensitiveCompare($1.observed) == .orderedAscending }
        Self.saveCodable(aliases, forKey: Self.aliasesStorageKey, defaults: defaults)
    }

    func removeAlias(_ observed: String) {
        aliases.removeAll { $0.observed.caseInsensitiveCompare(observed) == .orderedSame }
        Self.saveCodable(aliases, forKey: Self.aliasesStorageKey, defaults: defaults)
    }

    func addShortcut(phrase rawPhrase: String, expansion rawExpansion: String) {
        let phrase = Self.cleanTerm(rawPhrase)
        let expansion = rawExpansion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.canAddShortcut(phrase: phrase, expansion: expansion) else { return }
        shortcuts.removeAll { $0.phrase.caseInsensitiveCompare(phrase) == .orderedSame }
        shortcuts.append(SpokenShortcut(phrase: phrase, expansion: expansion))
        shortcuts.sort { $0.phrase.localizedCaseInsensitiveCompare($1.phrase) == .orderedAscending }
        Self.saveCodable(shortcuts, forKey: Self.shortcutsStorageKey, defaults: defaults)
    }

    func removeShortcut(_ phrase: String) {
        shortcuts.removeAll { $0.phrase.caseInsensitiveCompare(phrase) == .orderedSame }
        Self.saveCodable(shortcuts, forKey: Self.shortcutsStorageKey, defaults: defaults)
    }

    nonisolated static func currentAliases(defaults: UserDefaults = .standard) -> [VocabularyAlias] {
        guard let data = defaults.data(forKey: aliasesStorageKey),
              let decoded = try? JSONDecoder().decode([VocabularyAlias].self, from: data) else {
            return []
        }
        return decoded
    }

    nonisolated static func currentShortcuts(defaults: UserDefaults = .standard) -> [SpokenShortcut] {
        guard let data = defaults.data(forKey: shortcutsStorageKey),
              let decoded = try? JSONDecoder().decode([SpokenShortcut].self, from: data) else {
            return []
        }
        return decoded
    }

    private nonisolated static func saveCodable<T: Encodable>(_ value: T, forKey key: String, defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    nonisolated static func currentSnapshotTerms(
        hints: [String] = [],
        defaults: UserDefaults = .standard,
        derivedFileURL: URL? = nil,
        maxDerived: Int = 120
    ) -> [String] {
        var terms: [String] = defaults.stringArray(forKey: storageKey) ?? []
        terms.append(contentsOf: hints)
        let suppressed = Set((defaults.stringArray(forKey: suppressedStorageKey) ?? []).map { cleanTerm($0).lowercased() })
        let snapshotURL = derivedFileURL ?? (defaults === UserDefaults.standard ? defaultDerivedFileURL : nil)
        if let snapshotURL {
            let derived = loadDerivedSnapshot(from: snapshotURL).entries
                .filter { !suppressed.contains($0.term.lowercased()) }
                .prefix(maxDerived)
                .map(\.term)
            terms.append(contentsOf: derived)
        }
        #if !BANANA_PUBLIC
        terms.append(contentsOf: personalContextTerms())
        #endif
        return expandTerms(terms)
    }

    func effectiveTerms(hints: [String] = [], maxDerived: Int = 120) -> [String] {
        var terms = customTerms
        terms.append(contentsOf: hints)
        terms.append(contentsOf: visibleDerivedEntries.prefix(maxDerived).map(\.term))
        #if !BANANA_PUBLIC
        terms.append(contentsOf: Self.personalContextTerms())
        #endif
        return Self.expandTerms(terms)
    }

    func meetingBoostTerms(
        eventTitle: String?,
        attendees: [String],
        maxGlobal: Int = 120,
        maxMeeting: Int = 60
    ) -> [String] {
        var ordered: [String] = customTerms
        if let title = eventTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            ordered.append(title)
        }
        ordered.append(contentsOf: attendees)

        let queryKeys = Self.contactMatchKeys(eventTitle: eventTitle, attendees: attendees)
        let visible = visibleDerivedEntries
        var meetingSpecific: [String] = []
        var remainder: [String] = []
        for entry in visible {
            let entryKeys = Set(entry.contactKeys.map { $0.lowercased() })
            if !queryKeys.isEmpty && !entryKeys.isDisjoint(with: queryKeys) && meetingSpecific.count < maxMeeting {
                meetingSpecific.append(entry.term)
            } else {
                remainder.append(entry.term)
            }
        }
        ordered.append(contentsOf: meetingSpecific)
        ordered.append(contentsOf: remainder.prefix(maxGlobal))
        #if !BANANA_PUBLIC
        ordered.append(contentsOf: Self.personalContextTerms())
        #endif
        return Self.expandTerms(ordered)
    }

    func podcastBoostTerms(
        podcastTitle: String?,
        author: String?,
        episodeTitle: String,
        summary: String?
    ) -> [String] {
        Self.podcastBoostTerms(
            podcastTitle: podcastTitle,
            author: author,
            episodeTitle: episodeTitle,
            summary: summary,
            customTerms: customTerms
        )
    }

    nonisolated static func podcastBoostTerms(
        podcastTitle: String?,
        author: String?,
        episodeTitle: String,
        summary: String?,
        customTerms: [String]
    ) -> [String] {
        var ordered: [String] = customTerms
        if let podcastTitle = podcastTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !podcastTitle.isEmpty,
           podcastTitle.count <= 60 {
            ordered.append(podcastTitle)
        }
        if let author = author?.trimmingCharacters(in: .whitespacesAndNewlines),
           !author.isEmpty,
           author.count <= 60 {
            ordered.append(author)
        }
        ordered.append(contentsOf: extractContextHints(from: episodeTitle, maxTerms: 16))
        if let summary, !summary.isEmpty {
            let cleaned = stripSummaryMarkupAndURLs(summary)
            if !cleaned.isEmpty {
                let leadSummary = String(cleaned.prefix(2_000))
                ordered.append(contentsOf: extractContextHints(from: leadSummary, maxTerms: 40))
            }
        }
        return expandTerms(ordered)
    }

    nonisolated private static func stripSummaryMarkupAndURLs(_ raw: String) -> String {
        var text = raw.replacingOccurrences(
            of: "</(?:p|div|li|h[1-6]|tr|blockquote)>|<br\\s*/?>",
            with: ". ",
            options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "&apos;", with: "'", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "&#39;", with: "'", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "&quot;", with: "\"", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "&nbsp;", with: " ", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "https?://\\S+", with: " ", options: .regularExpression)
        return text
    }

    nonisolated static func loadDerivedSnapshot(from url: URL) -> DerivedVocabularySnapshot {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(DerivedVocabularySnapshot.self, from: data) else {
            return .empty
        }
        return decoded
    }

    nonisolated static func saveDerivedSnapshot(_ snapshot: DerivedVocabularySnapshot, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var dirValues = URLResourceValues()
        dirValues.isExcludedFromBackup = true
        var mutableDir = dir
        try? mutableDir.setResourceValues(dirValues)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
        var fileValues = URLResourceValues()
        fileValues.isExcludedFromBackup = true
        var mutableFile = url
        try? mutableFile.setResourceValues(fileValues)
    }

    nonisolated private static func contactMatchKeys(eventTitle: String?, attendees: [String]) -> Set<String> {
        var keys = Set<String>()
        for attendee in attendees {
            let trimmed = attendee.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty else { continue }
            keys.insert(trimmed)
            if let at = trimmed.lastIndex(of: "@") {
                let domain = String(trimmed[trimmed.index(after: at)...])
                if !domain.isEmpty { keys.insert(domain) }
                let local = String(trimmed[..<at])
                for token in local.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where token.count >= 3 {
                    keys.insert(String(token))
                }
            } else {
                for token in trimmed.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where token.count >= 3 {
                    keys.insert(String(token))
                }
            }
        }
        if let eventTitle {
            for token in eventTitle.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where token.count >= 3 {
                keys.insert(String(token))
            }
        }
        return keys
    }

    #if !BANANA_PUBLIC
    nonisolated static func personalContextTerms(in folder: URL? = nil) -> [String] {
        let targetFolder = folder ?? PersonalContextStore.shared.baseDirectory
        guard let entries = try? FileManager.default.contentsOfDirectory(at: targetFolder, includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = JSONDecoder()
        var out: [String] = []
        for entry in entries {
            let fileURL = entry.pathExtension == "json" ? entry : entry.appending(path: "profile.json")
            guard let data = try? Data(contentsOf: fileURL),
                  let profile = try? decoder.decode(PersonalContextProfile.self, from: data) else { continue }
            for contact in profile.frequentContacts {
                if let name = contact.name, !name.isEmpty { out.append(name) }
            }
            for workflow in profile.recurringWorkflows where !workflow.title.isEmpty {
                out.append(workflow.title)
            }
        }
        return out
    }
    #endif

    nonisolated static func extractContextHints(from text: String, maxTerms: Int = 24) -> [String] {
        guard maxTerms > 0, !text.isEmpty else { return [] }
        let slice = text.count > 2_000 ? String(text.suffix(2_000)) : text
        let rawTokens = PreparedVocabulary.tokenizeContextWindow(slice)
        guard !rawTokens.isEmpty else { return [] }

        var midSentenceCap = Set<String>()
        var sentenceBoundary = true
        for token in rawTokens {
            if PreparedVocabulary.startsWithUppercaseLetter(token.core), !sentenceBoundary {
                midSentenceCap.insert(token.core.lowercased())
            }
            sentenceBoundary = token.endsSentence
        }

        var candidates: [String] = []
        var idx = 0
        while idx < rawTokens.count {
            let current = rawTokens[idx]
            let core = current.core
            let lower = core.lowercased()

            if idx + 1 < rawTokens.count, !current.endsClauseOrSentence {
                let next = rawTokens[idx + 1]
                let c0 = PreparedVocabulary.startsWithUppercaseLetter(core) && core.count >= 2 && !PreparedVocabulary.isHexToken(lower)
                let c1 = PreparedVocabulary.startsWithUppercaseLetter(next.core) && next.core.count >= 2 && !PreparedVocabulary.isHexToken(next.core.lowercased())
                if c0 && c1
                    && !PreparedVocabulary.shortCommonWords.contains(lower)
                    && !PreparedVocabulary.shortCommonWords.contains(next.core.lowercased())
                    && !PreparedVocabulary.commonWords.contains(next.core.lowercased())
                    && !PreparedVocabulary.extraStopWords.contains(lower)
                    && !PreparedVocabulary.extraStopWords.contains(next.core.lowercased()) {
                    candidates.append("\(core) \(next.core)")
                }
            }

            if PreparedVocabulary.isAcronymCandidate(core) {
                candidates.append(core)
            } else if PreparedVocabulary.isTechnicalCandidate(core) {
                candidates.append(core)
            } else if PreparedVocabulary.startsWithUppercaseLetter(core),
                      core.count >= 3,
                      midSentenceCap.contains(lower),
                      !PreparedVocabulary.commonWords.contains(lower),
                      !PreparedVocabulary.shortCommonWords.contains(lower),
                      !PreparedVocabulary.extraStopWords.contains(lower),
                      !PreparedVocabulary.isHexToken(lower) {
                candidates.append(core)
            }
            idx += 1
        }

        var seen = Set<String>()
        var recentFirst: [String] = []
        for candidate in candidates.reversed() {
            let cleaned = cleanTerm(candidate)
            let key = cleaned.lowercased()
            guard cleaned.count >= 2, seen.insert(key).inserted else { continue }
            recentFirst.append(cleaned)
            if recentFirst.count >= maxTerms { break }
        }
        return recentFirst
    }

    nonisolated static func correct(_ text: String, terms: [String]) -> String {
        correct(text, terms: terms, aliases: [], shortcuts: [])
    }

    nonisolated static func correct(
        _ text: String,
        terms: [String],
        aliases: [VocabularyAlias],
        shortcuts: [SpokenShortcut]
    ) -> String {
        guard !text.isEmpty else { return text }
        let mergedTerms = deduplicateTerms(terms + aliases.map(\.target))
        let vocabulary = PreparedVocabulary(terms: expandTerms(mergedTerms))
        guard !vocabulary.isEmpty || !aliases.isEmpty || !shortcuts.isEmpty else { return text }

        let afterAliases = aliases.isEmpty ? text : PreparedVocabulary.applyAliases(aliases, to: text)
        let afterVocab: String
        if !vocabulary.isEmpty {
            afterVocab = PreparedVocabulary.mapUnprotectedSegments(in: afterAliases) { segment in
                let replacedPhrases = vocabulary.applyMultiWordPhrases(to: segment)
                return vocabulary.applySingleWordCorrections(to: replacedPhrases)
            }
        } else {
            afterVocab = afterAliases
        }
        return shortcuts.isEmpty ? afterVocab : PreparedVocabulary.applyShortcuts(shortcuts, to: afterVocab)
    }

    nonisolated static func correct(_ text: String, hints: [String] = []) -> String {
        correct(
            text,
            terms: currentSnapshotTerms(hints: hints),
            aliases: currentAliases(),
            shortcuts: currentShortcuts()
        )
    }

    #if BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
    nonisolated static func correct(
        words: [TranscriptWord],
        terms: [String],
        aliases: [VocabularyAlias] = []
    ) -> [TranscriptWord] {
        let mergedTerms = deduplicateTerms(terms + aliases.map(\.target))
        let vocabulary = PreparedVocabulary(terms: expandTerms(mergedTerms))
        guard !vocabulary.isEmpty || !aliases.isEmpty, !words.isEmpty else { return words }
        var joined = ""
        var wordRanges: [Range<String.Index>] = []
        wordRanges.reserveCapacity(words.count)
        for (idx, word) in words.enumerated() {
            if idx > 0 { joined.append(" ") }
            let start = joined.endIndex
            joined.append(word.text)
            wordRanges.append(start..<joined.endIndex)
        }
        let protected = PreparedVocabulary.protectedAddressRanges(in: joined)

        func isProtected(_ wordIndices: Range<Int>) -> Bool {
            guard !protected.isEmpty, let first = wordIndices.first, let last = wordIndices.last else { return false }
            let span = wordRanges[first].lowerBound..<wordRanges[last].upperBound
            return PreparedVocabulary.intersectsProtected(span, protected: protected)
        }

        let compiledAliases: [(observedParts: [String], targetParts: [String])] = aliases.compactMap { alias in
            let obs = alias.observed.split(separator: " ").map { String($0).lowercased() }
            let tgt = alias.target.split(separator: " ").map(String.init)
            guard !obs.isEmpty, !tgt.isEmpty else { return nil }
            return (obs, tgt)
        }.sorted { $0.observedParts.count > $1.observedParts.count }

        var output: [TranscriptWord] = []
        output.reserveCapacity(words.count)
        var index = 0
        while index < words.count {
            var matchedAlias = false
            for alias in compiledAliases {
                let count = alias.observedParts.count
                guard index + count <= words.count else { continue }
                let span = index..<(index + count)
                guard !isProtected(span) else { continue }
                let rawParts = words[span].map { splitPunctuation($0.text).core.lowercased() }
                if rawParts == alias.observedParts {
                    let first = words[index]
                    let last = words[index + count - 1]
                    let firstSplit = splitPunctuation(first.text)
                    let lastSplit = splitPunctuation(last.text)
                    let totalStart = first.start
                    let totalEnd = max(first.start, last.end)
                    if alias.targetParts.count == count {
                        for offset in 0..<count {
                            var word = words[index + offset]
                            let split = splitPunctuation(word.text)
                            word.text = split.leading + alias.targetParts[offset] + split.trailing
                            output.append(word)
                        }
                    } else if alias.targetParts.count == 1 {
                        output.append(TranscriptWord(
                            text: firstSplit.leading + alias.targetParts[0] + lastSplit.trailing,
                            start: totalStart,
                            end: totalEnd,
                            speaker: first.speaker
                        ))
                    } else {
                        let step = max(0.0, totalEnd - totalStart) / Double(alias.targetParts.count)
                        for (pos, part) in alias.targetParts.enumerated() {
                            let prefix = pos == 0 ? firstSplit.leading : ""
                            let suffix = pos == alias.targetParts.count - 1 ? lastSplit.trailing : ""
                            let s = totalStart + Double(pos) * step
                            let e = pos == alias.targetParts.count - 1 ? totalEnd : totalStart + Double(pos + 1) * step
                            output.append(TranscriptWord(
                                text: prefix + part + suffix,
                                start: s,
                                end: max(s, e),
                                speaker: first.speaker
                            ))
                        }
                    }
                    index += count
                    matchedAlias = true
                    break
                }
            }
            if matchedAlias { continue }

            var matchedPhrase = false
            for phrase in vocabulary.phrases {
                let count = phrase.parts.count
                guard index + count <= words.count else { continue }
                let wordSpan = index..<(index + count)
                guard !isProtected(wordSpan) else { continue }
                let slice = words[wordSpan]
                let rawParts = slice.map { splitPunctuation($0.text).core }
                if vocabulary.matchesPhrase(rawParts, targetParts: phrase.parts, strictShortParts: phrase.joinedReplacement != nil) {
                    if let joined = phrase.joinedReplacement {
                        let first = words[index]
                        let last = words[index + count - 1]
                        let firstSplit = splitPunctuation(first.text)
                        let lastSplit = splitPunctuation(last.text)
                        output.append(TranscriptWord(
                            text: firstSplit.leading + joined + lastSplit.trailing,
                            start: first.start,
                            end: max(first.start, last.end),
                            speaker: first.speaker
                        ))
                    } else {
                        for offset in 0..<count {
                            var word = words[index + offset]
                            let split = splitPunctuation(word.text)
                            word.text = split.leading + phrase.parts[offset] + split.trailing
                            output.append(word)
                        }
                    }
                    index += count
                    matchedPhrase = true
                    break
                }
            }
            if matchedPhrase { continue }
            var current = words[index]
            if !isProtected(index..<(index + 1)) {
                current.text = vocabulary.applySingleWordCorrections(to: current.text)
            }
            output.append(current)
            index += 1
        }
        return output
    }

    nonisolated static func correct(words: [TranscriptWord], hints: [String] = []) -> [TranscriptWord] {
        correct(words: words, terms: currentSnapshotTerms(hints: hints), aliases: currentAliases())
    }
    #endif

    nonisolated private static func cleanTerm(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func deduplicateTerms(_ terms: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in terms {
            let cleaned = cleanTerm(raw)
            guard cleaned.count >= 2 else { continue }
            let key = cleaned.lowercased()
            if seen.insert(key).inserted { result.append(cleaned) }
        }
        return result
    }

    nonisolated static func expandTerms(_ rawTerms: [String]) -> [String] {
        deduplicateTerms(rawTerms)
    }

    nonisolated private static func splitPunctuation(_ token: String) -> (leading: String, core: String, trailing: String) {
        let chars = Array(token)
        var start = 0
        while start < chars.count, !(chars[start].isLetter || chars[start].isNumber) { start += 1 }
        var end = chars.count
        while end > start, !(chars[end - 1].isLetter || chars[end - 1].isNumber) { end -= 1 }
        let leading = String(chars[..<start])
        let core = String(chars[start..<end])
        let trailing = String(chars[end...])
        return (leading, core, trailing)
    }
}

private struct PreparedVocabulary {
    struct Entry {
        let replacement: String
        let lower: String
        let skeleton: String
        let phoneticSkeleton: String
    }

    struct PhraseEntry {
        let parts: [String]
        let entries: [Entry]
        let joinedReplacement: String?
    }

    let singles: [Entry]
    let phrases: [PhraseEntry]
    let exactLookup: [String: String]

    var isEmpty: Bool { singles.isEmpty && phrases.isEmpty }

    init(terms: [String]) {
        var singleList: [Entry] = []
        var phraseList: [PhraseEntry] = []
        var lookup: [String: String] = [:]
        for term in terms {
            let parts = term.split(separator: " ").map(String.init)
            guard !parts.isEmpty else { continue }
            if parts.count == 1 {
                let rawSingle = parts[0]
                let lower = rawSingle.lowercased()
                if rawSingle.count >= 4 {
                    if !Self.commonWords.contains(lower) {
                        lookup[lower] = rawSingle
                        singleList.append(Entry(
                            replacement: rawSingle,
                            lower: lower,
                            skeleton: Self.consonantSkeleton(rawSingle),
                            phoneticSkeleton: Self.phoneticSkeleton(rawSingle)
                        ))
                        if let compoundParts = Self.splitCompoundTerm(rawSingle) {
                            let compoundEntries = compoundParts.map { part in
                                Entry(
                                    replacement: part,
                                    lower: part.lowercased(),
                                    skeleton: Self.consonantSkeleton(part),
                                    phoneticSkeleton: Self.phoneticSkeleton(part)
                                )
                            }
                            phraseList.append(PhraseEntry(
                                parts: compoundParts,
                                entries: compoundEntries,
                                joinedReplacement: rawSingle
                            ))
                        }
                    }
                } else if !Self.shortCommonWords.contains(lower) {
                    lookup[lower] = rawSingle
                }
            } else {
                let entries = parts.map { part in
                    Entry(
                        replacement: part,
                        lower: part.lowercased(),
                        skeleton: Self.consonantSkeleton(part),
                        phoneticSkeleton: Self.phoneticSkeleton(part)
                    )
                }
                phraseList.append(PhraseEntry(parts: parts, entries: entries, joinedReplacement: nil))
                if parts.count <= 3 {
                    let display = parts.joined(separator: " ")
                    let joinedRaw = parts.joined()
                    let joinedLower = joinedRaw.lowercased()
                    lookup[joinedLower] = display
                    if joinedLower.count >= 6 {
                        singleList.append(Entry(
                            replacement: display,
                            lower: joinedLower,
                            skeleton: Self.consonantSkeleton(joinedRaw),
                            phoneticSkeleton: Self.phoneticSkeleton(joinedRaw)
                        ))
                    }
                }
            }
        }
        singles = singleList
        phrases = phraseList.sorted {
            if $0.parts.count != $1.parts.count { return $0.parts.count > $1.parts.count }
            return ($0.joinedReplacement != nil) && ($1.joinedReplacement == nil)
        }
        exactLookup = lookup
    }

    private static let linkDetector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let emailRegex = try! NSRegularExpression(
        pattern: #"(?:"(?:[^"\\]|\\.)*"|[\p{L}\p{M}\p{N}.!#$%&'*+/=?^_`{|}~-]+)@[\p{L}\p{M}\p{N}-]+(?:\.[\p{L}\p{M}\p{N}-]+)+"#
    )

    static func protectedAddressRanges(in text: String) -> [Range<String.Index>] {
        guard !text.isEmpty else { return [] }
        let full = NSRange(text.startIndex..., in: text)
        var rawRanges: [Range<String.Index>] = []
        for match in linkDetector.matches(in: text, range: full) {
            if let r = Range(match.range, in: text) { rawRanges.append(r) }
        }
        for match in emailRegex.matches(in: text, range: full) {
            if let r = Range(match.range, in: text) { rawRanges.append(r) }
        }
        guard !rawRanges.isEmpty else { return [] }
        let sorted = rawRanges.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for current in sorted {
            if let last = merged.last, current.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, current.upperBound)
            } else {
                merged.append(current)
            }
        }
        return merged
    }

    static func intersectsProtected(_ range: Range<String.Index>, protected: [Range<String.Index>]) -> Bool {
        for item in protected {
            if item.lowerBound >= range.upperBound { break }
            if item.upperBound > range.lowerBound { return true }
        }
        return false
    }

    static func mapUnprotectedSegments(in text: String, transform: (String) -> String) -> String {
        let protected = protectedAddressRanges(in: text)
        guard !protected.isEmpty else { return transform(text) }
        var result = ""
        result.reserveCapacity(text.count)
        var cursor = text.startIndex
        for span in protected {
            if cursor < span.lowerBound {
                result += transform(String(text[cursor..<span.lowerBound]))
            }
            result += String(text[span])
            cursor = span.upperBound
        }
        if cursor < text.endIndex {
            result += transform(String(text[cursor..<text.endIndex]))
        }
        return result
    }

    static func applyAliases(_ aliases: [VocabularyAlias], to text: String) -> String {
        let sorted = aliases
            .filter { !$0.observed.isEmpty && !$0.target.isEmpty }
            .sorted { $0.observed.count > $1.observed.count }
            .map { (needle: $0.observed, replacement: $0.target) }
        return replaceBoundaryPairs(sorted, in: text)
    }

    static func applyShortcuts(_ shortcuts: [SpokenShortcut], to text: String) -> String {
        let sorted = shortcuts
            .filter { !$0.phrase.isEmpty && !$0.expansion.isEmpty }
            .sorted { $0.phrase.count > $1.phrase.count }
            .map { (needle: $0.phrase, replacement: $0.expansion) }
        return replaceBoundaryPairs(sorted, in: text)
    }

    private static func replaceBoundaryPairs(_ pairs: [(needle: String, replacement: String)], in text: String) -> String {
        guard !pairs.isEmpty, !text.isEmpty else { return text }
        let protected = protectedAddressRanges(in: text)
        let completedByPair: [[Range<String.Index>]] = pairs.map { pair in
            guard pair.replacement.count > pair.needle.count,
                  pair.replacement.range(of: pair.needle, options: [.caseInsensitive]) != nil else {
                return []
            }
            return wordBoundaryRanges(of: pair.replacement, in: text, protected: protected)
        }
        var out = ""
        out.reserveCapacity(text.count)
        var cursor = text.startIndex
        while cursor < text.endIndex {
            if let protectedSpan = protected.first(where: { $0.lowerBound == cursor }) {
                out += String(text[protectedSpan])
                cursor = protectedSpan.upperBound
                continue
            }
            var bestMatch: (range: Range<String.Index>, replacement: String)?
            let searchLimit = protected.first(where: { $0.lowerBound > cursor })?.lowerBound ?? text.endIndex
            for (pairIndex, pair) in pairs.enumerated() {
                let completedRanges = completedByPair[pairIndex]
                var probe = cursor
                while probe < searchLimit,
                      let found = text.range(of: pair.needle, options: [.caseInsensitive], range: probe..<searchLimit) {
                    let insideCompleted = !completedRanges.isEmpty && completedRanges.contains {
                        $0.lowerBound <= found.lowerBound && found.upperBound <= $0.upperBound
                    }
                    if isWordBoundary(found, in: text) && !insideCompleted {
                        if let existing = bestMatch {
                            if found.lowerBound < existing.range.lowerBound
                                || (found.lowerBound == existing.range.lowerBound && pair.needle.count > (existing.range.upperBound.utf16Offset(in: text) - existing.range.lowerBound.utf16Offset(in: text))) {
                                bestMatch = (found, pair.replacement)
                            }
                        } else {
                            bestMatch = (found, pair.replacement)
                        }
                        break
                    }
                    probe = text.index(after: found.lowerBound)
                }
            }
            if let best = bestMatch {
                if cursor < best.range.lowerBound {
                    out += String(text[cursor..<best.range.lowerBound])
                }
                out += best.replacement
                cursor = best.range.upperBound
            } else {
                out += String(text[cursor..<searchLimit])
                cursor = searchLimit
            }
        }
        return out
    }

    private static func wordBoundaryRanges(
        of needle: String,
        in text: String,
        protected: [Range<String.Index>]
    ) -> [Range<String.Index>] {
        guard !needle.isEmpty, !text.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var cursor = text.startIndex
        while cursor < text.endIndex,
              let found = text.range(of: needle, options: [.caseInsensitive], range: cursor..<text.endIndex) {
            let overlapsProtected = protected.contains { $0.overlaps(found) }
            if !overlapsProtected && isWordBoundary(found, in: text) {
                ranges.append(found)
            }
            cursor = text.index(after: found.lowerBound)
        }
        return ranges
    }

    private static func isWordBoundary(_ range: Range<String.Index>, in text: String) -> Bool {
        if range.lowerBound > text.startIndex {
            let prevIndex = text.index(before: range.lowerBound)
            let prev = text[prevIndex]
            if prev.isLetter || prev.isNumber { return false }
            if prev == "-", prevIndex > text.startIndex {
                let beforeHyphen = text[text.index(before: prevIndex)]
                if beforeHyphen.isLetter || beforeHyphen.isNumber { return false }
            }
        }
        if range.upperBound < text.endIndex {
            let next = text[range.upperBound]
            if next.isLetter || next.isNumber { return false }
            if next == "-" {
                let afterHyphenIndex = text.index(after: range.upperBound)
                if afterHyphenIndex < text.endIndex {
                    let afterHyphen = text[afterHyphenIndex]
                    if afterHyphen.isLetter || afterHyphen.isNumber { return false }
                }
            }
        }
        return true
    }

    private static func splitCompoundTerm(_ term: String) -> [String]? {
        let chars = Array(term)
        guard chars.count >= 3, chars.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        var parts: [String] = []
        var buffer = String(chars[0])
        for idx in 1..<chars.count {
            let prev = chars[idx - 1]
            let cur = chars[idx]
            let next: Character? = idx + 1 < chars.count ? chars[idx + 1] : nil
            let camelSplit = prev.isLowercase && cur.isUppercase
            let acronymSplit = prev.isUppercase && cur.isUppercase && (next?.isLowercase ?? false)
            let digitSplit = prev.isLetter != cur.isLetter
            if camelSplit || acronymSplit || digitSplit {
                parts.append(buffer)
                buffer = String(cur)
            } else {
                buffer.append(cur)
            }
        }
        if !buffer.isEmpty { parts.append(buffer) }
        guard parts.count >= 2 && parts.count <= 3 && parts.allSatisfy({ !$0.isEmpty }) else {
            return nil
        }
        return parts
    }

    func applyMultiWordPhrases(to text: String) -> String {
        guard !phrases.isEmpty else { return text }
        let pieces = Self.tokenizeWithSeparators(text)
        let wordIndices = pieces.indices.filter { pieces[$0].isWord }
        guard wordIndices.count >= 2 else { return text }

        var mutable = pieces
        var cursor = 0
        while cursor < wordIndices.count {
            var matched = false
            for phrase in phrases {
                let count = phrase.parts.count
                guard cursor + count <= wordIndices.count else { continue }
                let spanIndices = Array(wordIndices[cursor..<(cursor + count)])
                var contiguous = true
                for pos in 0..<(count - 1) {
                    let gapStart = spanIndices[pos] + 1
                    let gapEnd = spanIndices[pos + 1]
                    for gapIndex in gapStart..<gapEnd {
                        let gap = mutable[gapIndex].text
                        if !gap.allSatisfy({ $0.isWhitespace || $0 == "-" }) {
                            contiguous = false
                            break
                        }
                    }
                    if !contiguous { break }
                }
                guard contiguous else { continue }
                let candidateWords = spanIndices.map { Self.splitWord(mutable[$0].text).core }
                if matchesPhrase(candidateWords, targetParts: phrase.parts, strictShortParts: phrase.joinedReplacement != nil) {
                    if let joined = phrase.joinedReplacement {
                        let firstIdx = spanIndices[0]
                        let lastIdx = spanIndices[count - 1]
                        let firstSplit = Self.splitWord(mutable[firstIdx].text)
                        let lastSplit = Self.splitWord(mutable[lastIdx].text)
                        mutable[firstIdx].text = firstSplit.leading + joined + lastSplit.trailing
                        for clearIdx in (firstIdx + 1)...lastIdx {
                            mutable[clearIdx].text = ""
                        }
                    } else {
                        for offset in 0..<count {
                            let idx = spanIndices[offset]
                            let split = Self.splitWord(mutable[idx].text)
                            mutable[idx].text = split.leading + phrase.parts[offset] + split.trailing
                        }
                    }
                    cursor += count
                    matched = true
                    break
                }
            }
            if !matched { cursor += 1 }
        }
        return mutable.map(\.text).joined()
    }

    func applySingleWordCorrections(to text: String) -> String {
        let pieces = Self.tokenizeWithSeparators(text)
        var out = ""
        out.reserveCapacity(text.count)
        for piece in pieces {
            guard piece.isWord else {
                out.append(piece.text)
                continue
            }
            let split = Self.splitWord(piece.text)
            guard !split.core.isEmpty else {
                out.append(piece.text)
                continue
            }
            let lower = split.core.lowercased()
            if let exact = exactLookup[lower] {
                out.append(split.leading + exact + split.trailing)
                continue
            }
            guard !Self.commonWords.contains(lower), split.core.count >= 4 else {
                out.append(piece.text)
                continue
            }
            if let best = bestSingleMatch(for: split.core) {
                out.append(split.leading + best + split.trailing)
            } else {
                out.append(piece.text)
            }
        }
        return out
    }

    func matchesPhrase(_ rawWords: [String], targetParts: [String], strictShortParts: Bool = false) -> Bool {
        guard rawWords.count == targetParts.count else { return false }
        var totalEdits = 0
        var totalLen = 0
        for (raw, target) in zip(rawWords, targetParts) {
            let r = raw.lowercased()
            let t = target.lowercased()
            totalLen += max(r.count, t.count)
            if r == t { continue }
            if strictShortParts && (target.count <= 2 || target.allSatisfy(\.isNumber)) {
                return false
            }
            guard r.first == t.first || Self.consonantSkeleton(raw) == Self.consonantSkeleton(target) else { return false }
            let dist = Self.levenshtein(r, t)
            let maxPerPart = t.count >= 6 ? 2 : 1
            guard dist <= maxPerPart else { return false }
            totalEdits += dist
        }
        return totalEdits == 0 || (totalLen > 0 && totalEdits <= max(1, totalLen / 4))
    }

    private func bestSingleMatch(for rawWord: String) -> String? {
        let lower = rawWord.lowercased()
        let skeleton = Self.consonantSkeleton(rawWord)
        var bestTerm: String?
        var bestScore = Int.max
        var ambiguous = false
        for entry in singles {
            let maxDist = entry.lower.count >= 8 ? 2 : 1
            guard abs(entry.lower.count - lower.count) <= maxDist else { continue }
            guard !skeleton.isEmpty, skeleton == entry.skeleton else { continue }
            let dist = Self.levenshtein(lower, entry.lower)
            guard dist <= maxDist else { continue }
            if dist < bestScore {
                bestScore = dist
                bestTerm = entry.replacement
                ambiguous = false
            } else if dist == bestScore && bestTerm != entry.replacement {
                ambiguous = true
            }
        }
        if let bestTerm, !ambiguous { return bestTerm }

        let phonetic = Self.phoneticSkeleton(rawWord)
        guard !phonetic.isEmpty else { return nil }
        var phoneticBest: String?
        var phoneticScore = Int.max
        var phoneticAmbiguous = false
        for entry in singles {
            let maxDist = entry.lower.count >= 8 ? 2 : 1
            guard abs(entry.lower.count - lower.count) <= maxDist else { continue }
            guard Self.phoneticCompatibleStart(lower.first, entry.lower.first) else { continue }
            guard phonetic == entry.phoneticSkeleton else { continue }
            guard abs(skeleton.count - entry.skeleton.count) <= 1,
                  Self.levenshtein(skeleton, entry.skeleton) <= 1 else { continue }
            let charDist = Self.levenshtein(lower, entry.lower)
            guard charDist <= max(2, entry.lower.count / 2) else { continue }
            if charDist < phoneticScore {
                phoneticScore = charDist
                phoneticBest = entry.replacement
                phoneticAmbiguous = false
            } else if charDist == phoneticScore && phoneticBest != entry.replacement {
                phoneticAmbiguous = true
            }
        }
        return phoneticAmbiguous ? nil : phoneticBest
    }

    private static func phoneticCompatibleStart(_ a: Character?, _ b: Character?) -> Bool {
        guard let a, let b else { return false }
        if a == b { return true }
        return phoneticGroup(a) == phoneticGroup(b)
    }

    private static func phoneticGroup(_ char: Character) -> Character {
        switch char {
        case "k", "q", "g": "c"
        case "d": "t"
        case "b": "p"
        case "v": "f"
        case "z": "s"
        default: char
        }
    }

    private static func phoneticSkeleton(_ text: String) -> String {
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        var result = ""
        var prev: Character?
        for (idx, char) in text.enumerated() {
            let lower = Character(char.lowercased())
            if idx > 0 && vowels.contains(lower) && !char.isUppercase { continue }
            let mapped = phoneticGroup(lower)
            if mapped != prev {
                result.append(mapped)
                prev = mapped
            }
        }
        return result
    }

    private static func consonantSkeleton(_ text: String) -> String {
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        var result = ""
        var prev: Character?
        for (idx, char) in text.enumerated() {
            let lower = Character(char.lowercased())
            if idx > 0 && vowels.contains(lower) && !char.isUppercase { continue }
            let mapped: Character = switch lower {
            case "k", "q": "c"
            case "z": "s"
            case "p": "p"
            default: lower
            }
            if mapped != prev {
                result.append(mapped)
                prev = mapped
            }
        }
        return result
    }

    private static func levenshtein(_ a: String, _ b: String) -> Int {
        let s = Array(a)
        let t = Array(b)
        if s.isEmpty { return t.count }
        if t.isEmpty { return s.count }
        var row = Array(0...t.count)
        for i in 1...s.count {
            var next = [i] + Array(repeating: 0, count: t.count)
            for j in 1...t.count {
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                next[j] = min(next[j - 1] + 1, row[j] + 1, row[j - 1] + cost)
            }
            row = next
        }
        return row[t.count]
    }

    private static func tokenizeWithSeparators(_ text: String) -> [(text: String, isWord: Bool)] {
        var result: [(String, Bool)] = []
        var buffer = ""
        var currentIsWord: Bool?
        for char in text {
            let isSep = char.isWhitespace
            let isWord = !isSep
            if currentIsWord == nil || currentIsWord == isWord {
                buffer.append(char)
                currentIsWord = isWord
            } else {
                result.append((buffer, currentIsWord!))
                buffer = String(char)
                currentIsWord = isWord
            }
        }
        if !buffer.isEmpty, let currentIsWord { result.append((buffer, currentIsWord)) }
        return result
    }

    private static func splitWord(_ token: String) -> (leading: String, core: String, trailing: String) {
        let chars = Array(token)
        var start = 0
        while start < chars.count, !(chars[start].isLetter || chars[start].isNumber) { start += 1 }
        var end = chars.count
        while end > start, !(chars[end - 1].isLetter || chars[end - 1].isNumber) { end -= 1 }
        return (String(chars[..<start]), String(chars[start..<end]), String(chars[end...]))
    }

    static func tokenizeContextWindow(_ text: String) -> [(core: String, endsSentence: Bool, endsClauseOrSentence: Bool)] {
        let rawPieces = text.split(whereSeparator: \.isWhitespace)
        var tokens: [(String, Bool, Bool)] = []
        tokens.reserveCapacity(rawPieces.count)
        let trimChars = CharacterSet.alphanumerics.inverted
        for pieceSub in rawPieces {
            let piece = String(pieceSub)
            let lowerPiece = piece.lowercased()
            let endsSentence = piece.last.map { ".!?\n".contains($0) } ?? false
            let endsClauseOrSentence = piece.last.map { ".!?,;:\n".contains($0) } ?? false
            if lowerPiece.contains("://") || lowerPiece.hasPrefix("http") || piece.contains("@") {
                tokens.append(("", endsSentence, true))
                continue
            }
            let core = piece.trimmingCharacters(in: trimChars)
            if core.isEmpty {
                tokens.append(("", endsSentence, endsClauseOrSentence))
            } else {
                tokens.append((core, endsSentence, endsClauseOrSentence))
            }
        }
        return tokens
    }

    static func startsWithUppercaseLetter(_ token: String) -> Bool {
        guard let first = token.first else { return false }
        return first.isLetter && first.isUppercase
    }

    static func isAcronymCandidate(_ token: String) -> Bool {
        guard token.count >= 2 && token.count <= 8 else { return false }
        let lower = token.lowercased()
        guard !shortCommonWords.contains(lower), !extraStopWords.contains(lower) else { return false }
        var upperCount = 0
        for scalar in token.unicodeScalars {
            if CharacterSet.lowercaseLetters.contains(scalar) { return false }
            if CharacterSet.uppercaseLetters.contains(scalar) { upperCount += 1 }
        }
        return upperCount >= 2
    }

    static func isTechnicalCandidate(_ token: String) -> Bool {
        guard token.count >= 3 && token.count <= 40 else { return false }
        let lower = token.lowercased()
        guard !isHexToken(lower) else { return false }
        let letterCount = token.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard letterCount >= 2 else { return false }
        let hasDigit = token.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
        let hasInternalUpper = token.dropFirst().unicodeScalars.contains { CharacterSet.uppercaseLetters.contains($0) }
        let hasSep = token.contains { $0 == "-" || $0 == "_" || $0 == "/" || $0 == "." }
        let hasUpper = token.unicodeScalars.contains { CharacterSet.uppercaseLetters.contains($0) }
        return hasInternalUpper || hasDigit || (hasSep && hasUpper)
    }

    static func isHexToken(_ lower: String) -> Bool {
        guard lower.count >= 8 else { return false }
        return lower.allSatisfy { ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") || $0 == "-" }
    }

    static let extraStopWords: Set<String> = [
        "pm", "ok", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "june", "july", "august", "september",
        "october", "november", "december",
    ]

    static let shortCommonWords: Set<String> = [
        "all", "am", "an", "and", "any", "are", "as", "at", "be", "but", "by", "can", "did", "do",
        "for", "get", "go", "got", "had", "has", "he", "her", "him", "his", "how", "i", "if", "in",
        "is", "it", "its", "may", "me", "my", "new", "no", "not", "now", "of", "off", "old", "on",
        "one", "or", "our", "out", "own", "per", "put", "run", "saw", "say", "see", "set", "she",
        "so", "the", "to", "too", "two", "up", "us", "use", "was", "way", "we", "who", "why",
        "yes", "yet", "you",
    ]

    static let commonWords: Set<String> = [
        "about", "after", "again", "also", "always", "another", "back", "because", "before", "being",
        "between", "both", "call", "came", "check", "come", "could", "date", "days", "done", "down",
        "draft", "each", "email", "even", "every", "find", "first", "follow", "from", "give", "good",
        "great", "have", "here", "home", "into", "just", "keep", "know", "last", "later", "like",
        "list", "look", "made", "mail", "make", "many", "meeting", "more", "most", "much", "must",
        "name", "near", "need", "never", "next", "none", "note", "notes", "only", "open", "other",
        "over", "parent", "part", "people", "period", "person", "plan", "please", "practice", "present", "private", "product", "project", "protect", "read", "right", "room", "said", "same", "save",
        "schedule", "send", "sent", "should", "show", "since", "some", "soon", "start", "still",
        "such", "take", "talk", "tell", "than", "that", "their", "them", "then", "there", "these",
        "they", "thing", "think", "this", "those", "time", "today", "tomorrow", "under", "very",
        "want", "week", "well", "were", "what", "when", "where", "which", "while", "will", "with",
        "work", "would", "year", "your",
    ]
}
#endif

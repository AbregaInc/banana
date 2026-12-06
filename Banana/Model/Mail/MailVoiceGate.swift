#if !BANANA_PUBLIC
import Foundation

enum MailVoiceGate {
    struct AICliche: Equatable, Sendable {
        let code: String
        let displayLabel: String
        let pattern: String
        let penalty: Double
        let isHard: Bool
        let personalizable: Bool
    }

    struct Violation: Equatable, Sendable {
        let code: String
        let isHard: Bool
        let penalty: Double
    }

    struct Evaluation: Equatable, Sendable {
        let score: Double
        let passedHardChecks: Bool
        let violations: [Violation]
    }

    static let aiCliches: [AICliche] = [
        AICliche(
            code: "leaked_header",
            displayLabel: "email header lines",
            pattern: #"(?m)^\s*(?:subject|cc|bcc|to|from):"#,
            penalty: 1.0,
            isHard: true,
            personalizable: false
        ),
        AICliche(
            code: "template_placeholder",
            displayLabel: "bracketed placeholders",
            pattern: #"\[(?:your |recipient |sender |insert |date|time|name|link|company|details)[^\]]*\]"#,
            penalty: 1.0,
            isHard: true,
            personalizable: false
        ),
        AICliche(
            code: "meta_preamble",
            displayLabel: "draft preamble",
            pattern: #"^(?:(?:sure|certainly|of course)[,!:]*\s+)?here(?:'s|’s| is) (?:a |the |your )?(?:draft|reply|email|response)\b"#,
            penalty: 1.0,
            isHard: true,
            personalizable: false
        ),
        AICliche(
            code: "hope_this_finds_you_well",
            displayLabel: "\"hope this finds you well\"",
            pattern: #"hope this (?:email |message |note )?finds you well|hope you(?:'re|’re| are) doing well|hope your week is going well"#,
            penalty: 0.25,
            isHard: false,
            personalizable: true
        ),
        AICliche(
            code: "thank_you_for_reaching_out",
            displayLabel: "\"thank you for reaching out\"",
            pattern: #"thank(?:s| you) (?:so much )?for reaching out"#,
            penalty: 0.20,
            isHard: false,
            personalizable: true
        ),
        AICliche(
            code: "dont_hesitate",
            displayLabel: "\"don't hesitate to reach out\"",
            pattern: #"please (?:do not|don't|don’t) hesitate to|feel free to reach out if you have any (?:further )?questions|let me know if you need anything else"#,
            penalty: 0.20,
            isHard: false,
            personalizable: true
        ),
        AICliche(
            code: "happy_to_help",
            displayLabel: "\"happy to help\"",
            pattern: #"i(?:'d|’d| would) be (?:more than )?happy to|happy to help with that"#,
            penalty: 0.20,
            isHard: false,
            personalizable: true
        ),
        AICliche(
            code: "circling_back",
            displayLabel: "\"circle back / touch base\"",
            pattern: #"just (?:wanted to )?(?:circle back|touch base)"#,
            penalty: 0.15,
            isHard: false,
            personalizable: true
        ),
        AICliche(
            code: "sycophantic_opener",
            displayLabel: "\"great question / absolutely\"",
            pattern: #"^(?:great question|that(?:'s|’s) a great (?:point|question)|i completely understand|absolutely)[,!.]"#,
            penalty: 0.20,
            isHard: false,
            personalizable: true
        ),
        AICliche(
            code: "ai_antithesis",
            displayLabel: "\"it's not X, it's Y\" framing",
            pattern: #"\b(?:it(?:'s|’s| is)|that(?:'s|’s| is))\s+not\s+[^.!?\n]{2,65}[.,;:\n]+\s*(?:it(?:'s|’s| is)|that(?:'s|’s| is))\b|\bnot\s+just\s+about\s+[^.!?\n]{2,55}[.,;:\n]+\s*(?:it(?:'s|’s| is)\s+)?about\b"#,
            penalty: 0.20,
            isHard: false,
            personalizable: true
        ),
        AICliche(
            code: "ai_buzzword",
            displayLabel: "AI buzzwords",
            pattern: #"\b(?:delve|tapestry|seamlessly|game[- ]changer|paradigm shift|in today(?:'s|’s) fast[- ]paced)\b"#,
            penalty: 0.25,
            isHard: false,
            personalizable: true
        ),
        AICliche(
            code: "self_qa_crutch",
            displayLabel: "rhetorical Q&A / label headers",
            pattern: #"(?:^|\n)\s*why\?\s+because\b|(?:^|\n)\s*(?:verdict|takeaway|tl;?dr)\s*:\s"#,
            penalty: 0.20,
            isHard: false,
            personalizable: true
        ),
        AICliche(
            code: "em_dash",
            displayLabel: "em-dashes (—)",
            pattern: #"—"#,
            penalty: 0.15,
            isHard: false,
            personalizable: true
        ),
    ]

    private static let explicitRecapRegex = try! NSRegularExpression(
        pattern: #"^(?:regarding|re:|about) your (?:question|message|email|note) about\b|you mentioned that\b"#,
        options: [.caseInsensitive]
    )

    private static let formalGreetingRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:dear|hello)\b"#,
        options: [.caseInsensitive]
    )

    private static let stopWords: Set<String> = [
        "about", "after", "again", "already", "also", "been", "before", "being",
        "between", "could", "does", "doing", "from", "have", "here", "into",
        "just", "know", "like", "make", "more", "need", "only", "other", "please",
        "should", "some", "thank", "thanks", "that", "their", "them", "then",
        "there", "these", "they", "this", "time", "very", "want", "were", "what",
        "when", "where", "which", "while", "will", "with", "would", "your",
    ]

    static func hasMetaPreamble(_ draft: String) -> Bool {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let meta = aiCliches.first(where: { $0.code == "meta_preamble" }) else { return false }
        return matches(pattern: meta.pattern, in: trimmed)
    }

    private static let singleCharRunRegex = try! NSRegularExpression(
        pattern: #"([0-9A-Za-z])\1{9,}"#
    )

    private static let shortChunkLoopRegex = try! NSRegularExpression(
        pattern: #"([0-9A-Za-z][^.\n]{1,15})\1{3,}"#
    )

    static func hasWordSaladLoop(_ draft: String) -> Bool {
        let fullRange = NSRange(draft.startIndex..., in: draft)
        if singleCharRunRegex.firstMatch(in: draft, range: fullRange) != nil {
            return true
        }
        if shortChunkLoopRegex.firstMatch(in: draft, range: fullRange) != nil {
            return true
        }
        let tokens = draft
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
        guard tokens.count >= 9 else { return false }
        var counts: [String: Int] = [:]
        for index in 0...(tokens.count - 3) {
            let trigram = "\(tokens[index]) \(tokens[index + 1]) \(tokens[index + 2])"
            let next = counts[trigram, default: 0] + 1
            if next >= 3 { return true }
            counts[trigram] = next
        }
        return false
    }

    static func evaluate(_ draft: String, inboundText: String, profile: MailVoiceProfile?) -> Evaluation {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return Evaluation(score: 0.0, passedHardChecks: false, violations: [
                Violation(code: "empty_draft", isHard: true, penalty: 1.0)
            ])
        }

        var violations: [Violation] = []

        if hasWordSaladLoop(trimmed) {
            violations.append(Violation(code: "word_salad_loop", isHard: true, penalty: 1.0))
        }

        for cliche in aiCliches {
            guard matches(pattern: cliche.pattern, in: trimmed) else { continue }
            if cliche.personalizable, let profile {
                let observed = cliche.code == "em_dash"
                    ? profile.metrics.emDashRate
                    : (profile.metrics.observedClicheRates[cliche.code] ?? 0.0)
                if observed >= 0.05 { continue }
            }
            violations.append(Violation(code: cliche.code, isHard: cliche.isHard, penalty: cliche.penalty))
        }

        let draftWords = MailVoiceProfile.wordCount(trimmed)
        let inboundWords = MailVoiceProfile.wordCount(inboundText)

        if let profile, profile.metrics.medianWordCount <= 45 {
            let threshold = max(profile.metrics.p75WordCount * 2, inboundWords * 2, 75)
            if draftWords > threshold {
                let ratio = Double(draftWords) / Double(max(1, max(profile.metrics.p75WordCount, inboundWords)))
                let penalty = ratio > 3.0 ? 0.40 : 0.25
                violations.append(Violation(code: "length_inflation", isHard: false, penalty: penalty))
            }
        }

        if hasInboundRecap(draft: trimmed, inboundText: inboundText) {
            violations.append(Violation(code: "inbound_recap", isHard: false, penalty: 0.20))
        }

        if let profile, profile.metrics.greetingRate < 0.15 {
            let range = NSRange(trimmed.startIndex..., in: trimmed)
            if formalGreetingRegex.firstMatch(in: trimmed, range: range) != nil {
                violations.append(Violation(code: "formal_greeting_mismatch", isHard: false, penalty: 0.15))
            }
        }

        let passedHard = !violations.contains(where: \.isHard)
        let score = passedHard ? max(0.0, 1.0 - violations.reduce(0.0) { $0 + $1.penalty }) : 0.0
        return Evaluation(score: score, passedHardChecks: passedHard, violations: violations)
    }

    static func retryHint(for evaluation: Evaluation) -> String? {
        let codes = evaluation.violations.map(\.code)
        let directHints: [(String, String)] = [
            ("leaked_header", "omit email header lines like Subject:"),
            ("template_placeholder", "do not use bracketed placeholders"),
            ("meta_preamble", "output only the reply text with no preamble"),
            ("length_inflation", "keep it shorter and closer to the owner's typical length"),
            ("inbound_recap", "answer directly without summarizing the incoming email"),
            ("formal_greeting_mismatch", "omit formal greetings like Dear or Hello"),
        ]
        let nonClicheHardCodes: Set<String> = ["empty_draft", "word_salad_loop"]
        var guidance: [String] = []
        var handled = nonClicheHardCodes
        for (code, hint) in directHints {
            handled.insert(code)
            if codes.contains(code) {
                guidance.append(hint)
            }
        }

        var avoided: [String] = []
        var seenAvoided = Set<String>()
        for code in codes where !handled.contains(code) {
            guard seenAvoided.insert(code).inserted else { continue }
            if let label = aiCliches.first(where: { $0.code == code })?.displayLabel {
                avoided.append(label)
            } else {
                avoided.append(code)
            }
        }
        if !avoided.isEmpty {
            guidance.append("avoid \(avoided.joined(separator: ", "))")
        }
        guard !guidance.isEmpty else { return nil }

        let sentence = "Rewrite so you " + guidance.joined(separator: "; ") + "."
        return MailVoiceProfile.clipAtWordBoundary(sentence, maxCharacters: 220)
    }

    static func selectBest(
        _ candidates: [String],
        inboundText: String,
        profile: MailVoiceProfile?
    ) -> (index: Int, draft: String, evaluation: Evaluation)? {
        var best: (index: Int, draft: String, evaluation: Evaluation)?
        for (index, candidate) in candidates.enumerated() {
            let evaluation = evaluate(candidate, inboundText: inboundText, profile: profile)
            guard evaluation.passedHardChecks else { continue }
            guard let currentBest = best else {
                best = (index, candidate, evaluation)
                continue
            }
            if isBetter(evaluation, than: currentBest.evaluation) {
                best = (index, candidate, evaluation)
            }
        }
        return best
    }

    static func isBetter(_ candidate: Evaluation, than existing: Evaluation) -> Bool {
        if candidate.passedHardChecks != existing.passedHardChecks {
            return candidate.passedHardChecks
        }
        if abs(candidate.score - existing.score) > 1e-9 {
            return candidate.score > existing.score
        }
        return candidate.violations.count < existing.violations.count
    }

    static func matches(pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func hasInboundRecap(draft: String, inboundText: String) -> Bool {
        let openingSentences = Array(sentences(in: draft).prefix(2))
        guard !openingSentences.isEmpty else { return false }
        let inboundOpening = sentences(in: inboundText).prefix(2).joined(separator: " ")
        let inboundWords = distinctiveContentWords(in: inboundOpening)
        for rawSentence in openingSentences {
            let trimmedSentence = rawSentence.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedSentence.isEmpty else { continue }
            let firstRange = NSRange(trimmedSentence.startIndex..., in: trimmedSentence)
            if explicitRecapRegex.firstMatch(in: trimmedSentence, range: firstRange) != nil {
                return true
            }
            let draftWords = distinctiveContentWords(in: trimmedSentence)
            guard draftWords.count >= 5, !inboundWords.isEmpty else { continue }
            let overlap = draftWords.intersection(inboundWords).count
            if overlap >= 5 && Double(overlap) / Double(draftWords.count) >= 0.50 {
                return true
            }
        }
        return false
    }

    private static func sentences(in text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func distinctiveContentWords(in text: String) -> Set<String> {
        Set(
            text.lowercased()
                .split { !$0.isLetter && !$0.isNumber }
                .map(String.init)
                .filter { $0.count >= 4 && !stopWords.contains($0) }
        )
    }
}
#endif

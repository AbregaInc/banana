#if !BANANA_PUBLIC
import Foundation
import GRDB

struct MailVoiceTrainingExample: Codable, Equatable, Sendable {
    let system: String
    let prompt: String
    let completion: String
    let weight: Double
    let register: String
    let createdAtMillis: Int64
}

struct MailVoiceReader: Sendable {
    let stores: MailStores

    static let candidatePoolLimit = 80
    static let blobFetchLimit = 24
    static let trainingCandidatePoolLimit = 600
    static let sftBaseSystemPrompt = (
        "Write the first-person email reply as the user named in the prompt, " +
        "matching their natural tone, brevity, capitalization, and sign-off style. " +
        "Never output email header lines (Subject:, From:, To:), meta preamble, or bracketed placeholders ([Insert ...]). " +
        "When opening with a greeting to a named person, address the recipient by first name (never address the owner's own name and never write bare 'Hi.' or 'Hi,'). " +
        "Output only the reply text with no preamble."
    )
    static let sftCardRules = (
        "Use the voice profile below strictly as tone, capitalization, length, and sign-off style guidance. " +
        "Never copy names, times, dates, dollar amounts, codes, or URLs from guidance."
    )

    static let sentLabelSQL = """
        SELECT l.label_pk FROM account a
        JOIN label l ON l.account_pk = a.account_pk
        WHERE a.email = ? AND l.gmail_id = 'SENT'
        LIMIT 1
        """

    static let sentMessagesSQL = """
        SELECT m.msg_pk, m.gmail_id, m.internal_date, m.flags,
               CASE WHEN length(m.recipients) <= 16384 THEN m.recipients END AS recipients,
               substr(coalesce(m.subject, ''), 1, 160) AS subject
        FROM message_label ml
        JOIN message m ON m.msg_pk = ml.msg_pk
        WHERE ml.label_pk = ?
          AND m.vis = 0
          AND m.fetch_state = 2
          AND (m.flags & ?) != 0
        ORDER BY ml.msg_pk DESC
        LIMIT ?
        """

    static let sentTrainingMessagesSQL = """
        SELECT m.msg_pk, m.gmail_id, m.thread_pk, m.internal_date,
               CASE WHEN length(m.recipients) <= 16384 THEN m.recipients END AS recipients,
               substr(coalesce(m.subject, ''), 1, 160) AS subject
        FROM message_label ml
        JOIN message m ON m.msg_pk = ml.msg_pk
        WHERE ml.label_pk = ?
          AND m.vis = 0
          AND m.fetch_state = 2
          AND (m.flags & ?) != 0
        ORDER BY ml.msg_pk DESC
        LIMIT ?
        """

    static let priorInboundInThreadSQL = """
        SELECT msg_pk, gmail_id, internal_date,
               substr(coalesce(from_name, ''), 1, 120) AS from_name,
               substr(coalesce(from_addr, ''), 1, 160) AS from_addr
        FROM message
        WHERE thread_pk = ?
          AND internal_date < ?
          AND vis = 0
          AND fetch_state = 2
          AND (flags & ?) = 0
        ORDER BY internal_date DESC
        LIMIT 1
        """

    static func preparedBodiesSQL(count: Int) -> String {
        let placeholders = Array(repeating: "?", count: max(1, count)).joined(separator: ",")
        return """
            SELECT p.gmail_id, p.body FROM prepared p
            JOIN content c USING(account, gmail_id)
            WHERE p.account = ?
              AND p.gmail_id IN (\(placeholders))
              AND p.source_rev = c.content_rev
              AND length(p.body) <= 270000
            """
    }

    private struct CandidateRow: Sendable {
        let msgPK: Int64
        let gmailID: String
        let internalDate: Int64
        let recipients: [String]
        let isReply: Bool
    }

    private struct InboundSummary: Sendable {
        let gmailID: String
        let fromName: String
        let fromAddr: String
    }

    private struct TrainingCandidateRow: Sendable {
        let msgPK: Int64
        let gmailID: String
        let internalDate: Int64
        let recipients: [String]
        let subject: String
        let isReply: Bool
        let priorInbound: InboundSummary?
    }

    private static let publicMailDomains: Set<String> = [
        "gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com",
        "outlook.com", "hotmail.com", "live.com", "yahoo.com", "proton.me",
        "protonmail.com", "fastmail.com", "aol.com",
    ]

    func profile(
        account: String,
        recipients: [String],
        ownerDomains: Set<String> = [],
        nowMillis: Int64? = nil
    ) async throws -> MailVoiceProfile? {
        let normalizedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedAccount.isEmpty else { return nil }
        try Task.checkCancellation()

        let candidates = try await stores.index.read { db -> [CandidateRow] in
            guard let labelPK = try Int64.fetchOne(db, sql: Self.sentLabelSQL, arguments: [normalizedAccount]) else {
                return []
            }
            let rows = try Row.fetchAll(
                db,
                sql: Self.sentMessagesSQL,
                arguments: [labelPK, MailMessageFlags.fromMe.rawValue, Self.candidatePoolLimit]
            )
            return rows.map { row in
                let rawRecipients = row["recipients"] as String?
                let decoded = rawRecipients.flatMap {
                    try? JSONDecoder().decode(MailMessageImporter.Recipients.self, from: Data($0.utf8))
                }
                let combined = ((decoded?.to ?? []) + (decoded?.cc ?? []))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { !$0.isEmpty }
                var seen = Set<String>()
                let uniqueRecipients = combined.filter { seen.insert($0).inserted }
                let subject = (row["subject"] as String? ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return CandidateRow(
                    msgPK: row["msg_pk"],
                    gmailID: row["gmail_id"],
                    internalDate: row["internal_date"],
                    recipients: uniqueRecipients,
                    isReply: subject.lowercased().hasPrefix("re:")
                )
            }
        }

        guard !candidates.isEmpty else { return nil }

        let prioritized = Self.prioritizeCandidates(candidates, targetRecipients: recipients, limit: Self.blobFetchLimit)
        guard !prioritized.isEmpty else { return nil }

        try Task.checkCancellation()

        let batchIDs = prioritized.map(\.gmailID)
        let bodiesByID = try await stores.blobs.read { db -> [String: String] in
            try Self.decodeAuthoredBodies(account: normalizedAccount, gmailIDs: batchIDs, in: db)
        }

        let samples: [MailVoiceSample] = prioritized.compactMap { candidate in
            guard let text = bodiesByID[candidate.gmailID] else { return nil }
            return MailVoiceSample(
                text: text,
                recipientAddresses: candidate.recipients,
                sentAtMillis: candidate.internalDate,
                isReply: candidate.isReply
            )
        }

        return MailVoiceProfile.build(
            from: samples,
            targetRecipients: recipients,
            ownerDomains: ownerDomains,
            referenceDateMillis: nowMillis
        )
    }

    func trainingDataset(
        account: String,
        ownerFirstName: String,
        ownerDomains: Set<String> = [],
        maxExamples: Int = MailVoiceAdapterStore.maxTrainingPairs,
        nowMillis: Int64? = nil
    ) async throws -> (cleanSentCount: Int, examples: [MailVoiceTrainingExample]) {
        let normalizedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedAccount.isEmpty else { return (0, []) }
        try Task.checkCancellation()

        let candidates = try await stores.index.read { db -> [TrainingCandidateRow] in
            guard let labelPK = try Int64.fetchOne(db, sql: Self.sentLabelSQL, arguments: [normalizedAccount]) else {
                return []
            }
            let sentRows = try Row.fetchAll(
                db,
                sql: Self.sentTrainingMessagesSQL,
                arguments: [labelPK, MailMessageFlags.fromMe.rawValue, Self.trainingCandidatePoolLimit]
            )
            return try sentRows.map { row in
                let threadPK: Int64 = row["thread_pk"]
                let internalDate: Int64 = row["internal_date"]
                let priorRow = try Row.fetchOne(
                    db,
                    sql: Self.priorInboundInThreadSQL,
                    arguments: [threadPK, internalDate, MailMessageFlags.fromMe.rawValue]
                )
                let inbound: InboundSummary? = priorRow.map {
                    InboundSummary(
                        gmailID: $0["gmail_id"],
                        fromName: $0["from_name"] as String? ?? "",
                        fromAddr: $0["from_addr"] as String? ?? ""
                    )
                }
                let subject = (row["subject"] as String? ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return TrainingCandidateRow(
                    msgPK: row["msg_pk"],
                    gmailID: row["gmail_id"],
                    internalDate: internalDate,
                    recipients: Self.decodeRecipients(row["recipients"] as String?),
                    subject: subject,
                    isReply: subject.lowercased().hasPrefix("re:"),
                    priorInbound: inbound
                )
            }
        }

        guard !candidates.isEmpty else { return (0, []) }
        try Task.checkCancellation()

        var neededIDs: [String] = []
        var seenIDs = Set<String>()
        for row in candidates {
            if seenIDs.insert(row.gmailID).inserted {
                neededIDs.append(row.gmailID)
            }
            if let inbound = row.priorInbound, seenIDs.insert(inbound.gmailID).inserted {
                neededIDs.append(inbound.gmailID)
            }
        }
        let batchNeededIDs = neededIDs
        let bodiesByID = try await stores.blobs.read { db -> [String: String] in
            try Self.decodeAuthoredBodies(account: normalizedAccount, gmailIDs: batchNeededIDs, in: db)
        }

        let chronological = candidates.sorted {
            if $0.internalDate != $1.internalDate { return $0.internalDate < $1.internalDate }
            return $0.msgPK < $1.msgPK
        }
        let effectiveNow = nowMillis ?? chronological.last?.internalDate ?? 0
        let ownerDisplay = ownerFirstName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Me" : ownerFirstName.trimmingCharacters(in: .whitespacesAndNewlines)

        var cleanSentCount = 0
        var priorSamples: [MailVoiceSample] = []
        var examples: [MailVoiceTrainingExample] = []

        for row in chronological {
            guard let replyText = bodiesByID[row.gmailID],
                  MailVoiceProfile.isCleanSample(replyText) else {
                continue
            }
            cleanSentCount += 1
            if let inbound = row.priorInbound,
               let inboundText = bodiesByID[inbound.gmailID],
               !inboundText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let causalRefMillis = row.internalDate > 0 ? row.internalDate - 1 : 0
                let profile = MailVoiceProfile.build(
                    from: priorSamples,
                    targetRecipients: row.recipients,
                    ownerDomains: ownerDomains,
                    referenceDateMillis: causalRefMillis
                )
                let register = profile?.register.rawValue ?? MailVoiceRegister.external.rawValue
                let guidance = profile?.promptGuidance(compact: true, includeExemplars: false)
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let system = guidance.isEmpty
                    ? Self.sftBaseSystemPrompt
                    : "\(Self.sftBaseSystemPrompt)\n\n\(Self.sftCardRules)\n\n\(guidance)"
                let prompt = Self.formatTrainingUserPrompt(
                    ownerFirstName: ownerDisplay,
                    senderName: MailPiReply.normalizedSenderName(inbound.fromName) ?? "",
                    senderEmail: inbound.fromAddr,
                    subject: row.subject,
                    inboundText: inboundText
                )
                let ageDays = Double(MailVoiceProfile.elapsedMillis(from: row.internalDate, to: effectiveNow)) / 86_400_000.0
                let weight = pow(0.5, ageDays / MailVoiceProfile.recencyHalfLifeDays)
                examples.append(
                    MailVoiceTrainingExample(
                        system: system,
                        prompt: prompt,
                        completion: replyText,
                        weight: weight,
                        register: register,
                        createdAtMillis: row.internalDate
                    )
                )
            }
            priorSamples.append(
                MailVoiceSample(
                    text: replyText,
                    recipientAddresses: row.recipients,
                    sentAtMillis: row.internalDate,
                    isReply: row.isReply
                )
            )
        }

        let capped = max(0, maxExamples)
        return (cleanSentCount, Array(examples.suffix(capped)))
    }

    private static let nonPersonFirstTokens: Set<String> = [
        "team", "support", "info", "noreply", "no-reply", "admin", "billing", "hr",
        "sales", "notifications", "alerts", "hello", "help", "contact", "news",
        "newsletter", "digest", "updates", "service", "bot",
    ]

    private static func formatTrainingUserPrompt(
        ownerFirstName: String,
        senderName: String,
        senderEmail: String,
        subject: String,
        inboundText: String
    ) -> String {
        let trimmedName = senderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEmail = senderEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        let senderLabel: String
        if !trimmedName.isEmpty && !trimmedEmail.isEmpty && trimmedName.lowercased() != trimmedEmail.lowercased() {
            senderLabel = "\(trimmedName) <\(trimmedEmail)>"
        } else {
            senderLabel = !trimmedName.isEmpty ? trimmedName : (!trimmedEmail.isEmpty ? trimmedEmail : "the sender")
        }

        let senderFirst = extractHumanFirstName(senderName: trimmedName, ownerFirstName: ownerFirstName)
        let greetingHint = senderFirst.isEmpty ? "" : "If you use a greeting, address \(senderFirst) (e.g. \"Hi \(senderFirst),\").\n"
        let cleanSubject = subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Email reply" : subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let clippedInbound = MailVoiceProfile.clipAtWordBoundary(inboundText, maxCharacters: 700)

        return (
            "You are writing an email reply as \(ownerFirstName) replying to \(senderLabel).\n" +
            "Write strictly in first person as \(ownerFirstName); never address \(ownerFirstName) or adopt \(senderLabel)'s role or signature.\n" +
            greetingHint +
            "Subject: \(cleanSubject)\n\n" +
            "Thread:\n\(senderLabel):\n\(clippedInbound)\n\n" +
            "Write \(ownerFirstName)'s natural reply based strictly on the thread above without inventing private facts or unstated commitments."
        )
    }

    private static func extractHumanFirstName(senderName: String, ownerFirstName: String) -> String {
        guard !senderName.isEmpty, !senderName.contains("@") else { return "" }
        let firstRaw = senderName.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        let token = firstRaw.trimmingCharacters(in: CharacterSet(charactersIn: ",:;!?\"'()"))
        guard token.count >= 2, token.allSatisfy(\.isLetter) else { return "" }
        let lowered = token.lowercased()
        guard !nonPersonFirstTokens.contains(lowered),
              lowered != ownerFirstName.lowercased() else {
            return ""
        }
        return token
    }

    private static func decodeRecipients(_ rawRecipients: String?) -> [String] {
        guard let rawRecipients,
              let decoded = try? JSONDecoder().decode(MailMessageImporter.Recipients.self, from: Data(rawRecipients.utf8)) else {
            return []
        }
        let combined = (decoded.to + decoded.cc)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        return combined.filter { seen.insert($0).inserted }
    }

    private static func decodeAuthoredBodies(account: String, gmailIDs: [String], in db: Database) throws -> [String: String] {
        guard !gmailIDs.isEmpty else { return [:] }
        var result: [String: String] = [:]
        var start = 0
        while start < gmailIDs.count {
            let end = min(start + 48, gmailIDs.count)
            let chunk = Array(gmailIDs[start..<end])
            start = end
            let sql = preparedBodiesSQL(count: chunk.count)
            let args = StatementArguments([account]) + StatementArguments(chunk)
            let rows = try Row.fetchAll(db, sql: sql, arguments: args)
            for row in rows {
                guard let id = row["gmail_id"] as String?,
                      let encoded = row["body"] as Data?,
                      encoded.count >= 8,
                      encoded.dropFirst(4).prefix(4).reduce(0, { ($0 << 8) + Int($1) }) <= 262144,
                      let raw = try? MailBlobCodec.decode(encoded),
                      let prepared = try? JSONDecoder().decode(MailPreparedBody.self, from: raw) else { continue }
                let authoredBlocks: [MailTextBlock]
                if let quoteStart = prepared.quoteStartsAt, quoteStart >= 0, quoteStart <= prepared.text.blocks.count {
                    authoredBlocks = Array(prepared.text.blocks.prefix(quoteStart))
                } else {
                    authoredBlocks = prepared.text.blocks
                }
                let rawText = authoredBlocks.compactMap { block -> String? in
                    switch block.kind {
                    case .quote, .fineprint: return nil
                    default: return block.runs.map(\.text).joined()
                    }
                }.joined(separator: "\n")
                let text = stripResidualQuotedTail(rawText).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    result[id] = text
                }
            }
        }
        return result
    }

    private static func prioritizeCandidates(
        _ rows: [CandidateRow],
        targetRecipients: [String],
        limit: Int
    ) -> [CandidateRow] {
        let sorted = rows.sorted {
            if $0.internalDate != $1.internalDate { return $0.internalDate > $1.internalDate }
            return $0.msgPK > $1.msgPK
        }
        let targetSet = Set(targetRecipients.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        let targetDomains = Set(targetSet.compactMap(domain(of:))).subtracting(publicMailDomains)

        var chosen: [CandidateRow] = []
        var chosenIDs = Set<String>()

        func appendMatching(_ predicate: (CandidateRow) -> Bool, maxCount: Int) {
            var added = 0
            for row in sorted where chosen.count < limit && added < maxCount {
                guard !chosenIDs.contains(row.gmailID), predicate(row) else { continue }
                chosenIDs.insert(row.gmailID)
                chosen.append(row)
                added += 1
            }
        }

        if !targetSet.isEmpty {
            appendMatching({ !targetSet.isDisjoint(with: $0.recipients) }, maxCount: 12)
        }
        if !targetDomains.isEmpty {
            appendMatching({ row in
                let domains = Set(row.recipients.compactMap(domain(of:))).subtracting(publicMailDomains)
                return !targetDomains.isDisjoint(with: domains)
            }, maxCount: 8)
        }
        appendMatching({ _ in true }, maxCount: limit)

        return chosen
    }

    private static let residualWroteTailRegex = try! NSRegularExpression(
        pattern: #"(?:^|\n)\s*On [^\n]{5,160}\bwrote:\s*(?:$|\n[\s\S]*)"#,
        options: [.caseInsensitive]
    )

    private static let residualOriginalTailRegex = try! NSRegularExpression(
        pattern: #"(?:^|\n)\s*-{3,}\s*Original Message\s*-{3,}[\s\S]*$"#,
        options: [.caseInsensitive]
    )

    private static let residualMobileFooterRegex = try! NSRegularExpression(
        pattern: #"(?:^|\n)\s*Sent from (?:Banana|my iPhone|my iPad|Mail for iOS)[^\n]*\s*$"#,
        options: [.caseInsensitive]
    )

    private static func stripResidualQuotedTail(_ text: String) -> String {
        var cleaned = text
        for regex in [residualWroteTailRegex, residualOriginalTailRegex, residualMobileFooterRegex] {
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
        }
        return cleaned
    }

    private static func domain(of address: String) -> String? {
        guard let at = address.lastIndex(of: "@") else { return nil }
        let host = address[address.index(after: at)...].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return host.isEmpty ? nil : host
    }
}
#endif

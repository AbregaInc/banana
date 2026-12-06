#if !BANANA_PUBLIC
import Foundation
import GRDB

struct MailVoiceReader: Sendable {
    let stores: MailStores

    static let candidatePoolLimit = 80
    static let blobFetchLimit = 24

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
            let sql = Self.preparedBodiesSQL(count: batchIDs.count)
            let args = StatementArguments([normalizedAccount]) + StatementArguments(batchIDs)
            let rows = try Row.fetchAll(db, sql: sql, arguments: args)
            var result: [String: String] = [:]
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
                let text = Self.stripResidualQuotedTail(rawText).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    result[id] = text
                }
            }
            return result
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

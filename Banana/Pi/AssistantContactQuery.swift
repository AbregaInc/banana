import Foundation

enum AssistantContactQuery {
    struct Request: Equatable {
        let query: String
        let limit: Int

        static func parse(_ args: [String: Any]) throws -> Request {
            guard let rawQuery = args["query"] as? String else {
                throw AssistantFailure(message: "Tell me a person's name or email address to look up.")
            }
            let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty, query.count <= 100 else {
                throw AssistantFailure(message: "Use a contact name or email between 1 and 100 characters.")
            }

            let rawLimit: Int
            if let value = args["limit"], !(value is NSNull) {
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      floor(number.doubleValue) == number.doubleValue else {
                    throw AssistantFailure(message: "Request between 1 and 20 contacts.")
                }
                rawLimit = number.intValue
            } else {
                rawLimit = 8
            }
            guard (1...20).contains(rawLimit) else {
                throw AssistantFailure(message: "Request between 1 and 20 contacts.")
            }
            return Request(query: query, limit: rawLimit)
        }
    }

    struct Candidate: Equatable, Codable, Sendable {
        let name: String?
        let email: String
        let phone: String?
        let whatsAppJID: String?
        let source: String
        let metCount: Int
        let lastSeen: Date?
        let isPreferredPick: Bool

        init(
            name: String? = nil,
            email: String = "",
            phone: String? = nil,
            whatsAppJID: String? = nil,
            source: String,
            metCount: Int = 0,
            lastSeen: Date? = nil,
            isPreferredPick: Bool = false
        ) {
            self.name = name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            self.email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            self.phone = phone?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            self.whatsAppJID = whatsAppJID?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            self.source = source
            self.metCount = metCount
            self.lastSeen = lastSeen
            self.isPreferredPick = isPreferredPick
        }
    }

    static func rankAndDedupe(query: String, candidates: [Candidate], limit: Int) -> [Candidate] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty, limit > 0 else { return [] }
        let queryTokens = tokens(trimmedQuery)
        let lowerQuery = trimmedQuery.lowercased()

        var mergedByKey: [String: (candidate: Candidate, score: Int)] = [:]
        for candidate in candidates {
            let hasEmail = isPlausibleEmail(candidate.email)
            let hasPhoneOrWhatsApp = candidate.phone != nil || candidate.whatsAppJID != nil
            guard hasEmail || hasPhoneOrWhatsApp else { continue }
            let fit = matchScore(query: lowerQuery, queryTokens: queryTokens, candidate: candidate)
            guard fit > 0 else { continue }
            let dedupeKey: String
            if hasEmail {
                dedupeKey = "e:" + candidate.email
            } else if let jid = candidate.whatsAppJID {
                dedupeKey = "w:" + jid.lowercased()
            } else {
                dedupeKey = "p:" + (candidate.phone ?? "")
            }
            if let existing = mergedByKey[dedupeKey] {
                let winnerName = existing.candidate.name ?? candidate.name
                let combinedSource: String
                if existing.candidate.source == candidate.source {
                    combinedSource = existing.candidate.source
                } else if existing.candidate.source.contains(candidate.source) {
                    combinedSource = existing.candidate.source
                } else if (existing.candidate.source == "calendar" && candidate.source == "mail")
                            || (existing.candidate.source == "mail" && candidate.source == "calendar") {
                    combinedSource = "calendar+mail"
                } else {
                    combinedSource = "\(existing.candidate.source)+\(candidate.source)"
                }
                let merged = Candidate(
                    name: winnerName,
                    email: existing.candidate.email.isEmpty ? candidate.email : existing.candidate.email,
                    phone: existing.candidate.phone ?? candidate.phone,
                    whatsAppJID: existing.candidate.whatsAppJID ?? candidate.whatsAppJID,
                    source: combinedSource,
                    metCount: max(existing.candidate.metCount, candidate.metCount),
                    lastSeen: maxDate(existing.candidate.lastSeen, candidate.lastSeen),
                    isPreferredPick: existing.candidate.isPreferredPick || candidate.isPreferredPick
                )
                mergedByKey[dedupeKey] = (merged, max(existing.score, fit))
            } else {
                mergedByKey[dedupeKey] = (candidate, fit)
            }
        }

        let sorted = mergedByKey.values.sorted { lhs, rhs in
            if lhs.candidate.isPreferredPick != rhs.candidate.isPreferredPick {
                return lhs.candidate.isPreferredPick
            }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.candidate.metCount != rhs.candidate.metCount {
                return lhs.candidate.metCount > rhs.candidate.metCount
            }
            let lhsDate = lhs.candidate.lastSeen ?? .distantPast
            let rhsDate = rhs.candidate.lastSeen ?? .distantPast
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            let lhsLabel = (lhs.candidate.name ?? lhs.candidate.email).lowercased()
            let rhsLabel = (rhs.candidate.name ?? rhs.candidate.email).lowercased()
            if lhsLabel != rhsLabel { return lhsLabel < rhsLabel }
            return lhs.candidate.email < rhs.candidate.email
        }
        return Array(sorted.prefix(limit).map(\.candidate))
    }

    static func isPlausibleEmail(_ email: String) -> Bool {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 254 else { return false }
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !trimmed.contains(" ") else {
            return false
        }
        return !parts[1].hasPrefix(".") && !parts[1].hasSuffix(".")
    }

    private static func matchScore(query: String, queryTokens: [String], candidate: Candidate) -> Int {
        if query.contains("@"), !candidate.email.isEmpty {
            return candidate.email == query ? 4 : (candidate.email.contains(query) ? 2 : 0)
        }
        let nameTokens = candidate.name.map(tokens) ?? []
        if !nameTokens.isEmpty {
            if !queryTokens.isEmpty && (queryTokens == nameTokens || (queryTokens.count == 1 && queryTokens[0] == nameTokens[0])) {
                return 3
            }
            if !queryTokens.isEmpty && queryTokens.allSatisfy({ q in nameTokens.contains { $0.hasPrefix(q) } }) {
                return 2
            }
        }
        if !candidate.email.isEmpty {
            let localPart = String(candidate.email.split(separator: "@").first ?? "")
            let localTokens = tokens(localPart)
            if !queryTokens.isEmpty && queryTokens.allSatisfy({ q in localTokens.contains { $0.hasPrefix(q) } }) {
                return 2
            }
        }
        if let phone = candidate.phone {
            let digits = phone.filter(\.isNumber)
            let queryDigits = query.filter(\.isNumber)
            if queryDigits.count >= 4, digits.contains(queryDigits) {
                return 3
            }
        }
        if (!candidate.email.isEmpty && candidate.email.contains(query))
            || (candidate.name?.lowercased().contains(query) == true)
            || (candidate.whatsAppJID?.lowercased().contains(query) == true) {
            return 1
        }
        return 0
    }

    private static func tokens(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

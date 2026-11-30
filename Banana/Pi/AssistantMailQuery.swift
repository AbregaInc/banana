import Foundation

/// Pure validation, cursor encoding, and request parsing for assistant email read queries.
/// Kept Foundation-only so standalone unit runners can test it directly.
enum AssistantMailQuery {
    enum Mailbox: String, CaseIterable, Codable, Sendable {
        case inbox
        case sent
        case drafts
        case starred
        case important
        case all

        static func parse(_ raw: Any?) throws -> Mailbox? {
            guard let text = cleanString(raw) else { return nil }
            let normalized = text.lowercased()
            if normalized == "draft" { return .drafts }
            guard let box = Mailbox(rawValue: normalized) else {
                throw AssistantFailure(message: "Choose inbox, sent, drafts, starred, important, or all mail.")
            }
            return box
        }
    }

    static let supportedPeriods: Set<String> = [
        "today", "yesterday", "thisWeek", "lastWeek", "thisMonth", "lastMonth", "7days", "30days"
    ]

    struct ListRequest: Equatable {
        let mailbox: Mailbox?
        let query: String?
        let sender: String?
        let period: String?
        let unread: Bool?
        let hasAttachment: Bool?
        let label: String?
        let limit: Int
        let before: (sortKey: Int64, tie: Int64)?

        static func == (lhs: ListRequest, rhs: ListRequest) -> Bool {
            lhs.mailbox == rhs.mailbox
                && lhs.query == rhs.query
                && lhs.sender == rhs.sender
                && lhs.period == rhs.period
                && lhs.unread == rhs.unread
                && lhs.hasAttachment == rhs.hasAttachment
                && lhs.label == rhs.label
                && lhs.limit == rhs.limit
                && lhs.before?.sortKey == rhs.before?.sortKey
                && lhs.before?.tie == rhs.before?.tie
        }

        var summaryDescription: String {
            var parts: [String] = []
            if let mailbox { parts.append("mailbox:\(mailbox.rawValue)") }
            if let label { parts.append("label:\(label)") }
            if let sender { parts.append("from:\(sender)") }
            if let query { parts.append(query) }
            if let period { parts.append("period:\(period)") }
            if let unread { parts.append(unread ? "unread" : "read") }
            if hasAttachment == true { parts.append("has:attachment") }
            return parts.joined(separator: " ")
        }

        static func parseInbox(_ args: [String: Any]) throws -> ListRequest {
            let mailbox = try Mailbox.parse(args["mailbox"]) ?? .inbox
            let unread = try boolValue(args["unread"], message: "The unread filter must be true or false.")
            let rawLimit = try intValue(args["limit"], message: "Request between 1 and 25 email threads.") ?? 12
            guard rawLimit >= 1 else {
                throw AssistantFailure(message: "Request between 1 and 25 email threads.")
            }
            let limit = min(25, rawLimit)
            let before = try decodeKeysetCursor(args["cursor"])
            return ListRequest(
                mailbox: mailbox,
                query: nil,
                sender: nil,
                period: nil,
                unread: unread,
                hasAttachment: nil,
                label: nil,
                limit: limit,
                before: before
            )
        }

        static func parseSearch(_ args: [String: Any]) throws -> ListRequest {
            let mailbox = try Mailbox.parse(args["mailbox"])
            let query = try searchTerm(args["query"], maxLength: 120, message: "Use a shorter email search.")
            let sender = try searchTerm(args["sender"], maxLength: 120, message: "Use a shorter email sender.")
            let label = try searchTerm(args["label"], maxLength: 120, message: "Use a shorter email label.")
            let period = cleanString(args["period"])
            if let period, !supportedPeriods.contains(period) {
                throw AssistantFailure(message: "Use a supported email date range.")
            }
            let unread = try boolValue(args["unread"], message: "The unread filter must be true or false.")
            let hasAttachment = try boolValue(args["hasAttachment"], message: "The attachment filter must be true or false.")
            let rawLimit = try intValue(args["limit"], message: "Request between 1 and 25 email threads.") ?? 10
            guard rawLimit >= 1 else {
                throw AssistantFailure(message: "Request between 1 and 25 email threads.")
            }
            let limit = min(25, rawLimit)
            let before = try decodeKeysetCursor(args["cursor"])

            guard query != nil || sender != nil || period != nil || unread != nil || hasAttachment == true || label != nil || mailbox != nil else {
                throw AssistantFailure(message: "Give me a sender, mailbox, label, keywords, or a date range.")
            }

            return ListRequest(
                mailbox: mailbox,
                query: query,
                sender: sender,
                period: period,
                unread: unread,
                hasAttachment: hasAttachment,
                label: label,
                limit: limit,
                before: before
            )
        }
    }

    struct ThreadRequest: Equatable {
        let query: String?
        let sender: String?
        let selectionKey: String?
        let mailbox: Mailbox?
        let label: String?
        let hasAttachment: Bool?
        let includeDrafts: Bool
        let maxThreads: Int
        let messageLimit: Int
        let messageOffset: Int
        let includeAttachmentsList: Bool

        static func parse(_ args: [String: Any]) throws -> ThreadRequest {
            let selectionKey = try cleanSelectionKey(args["selectionKey"])
            let query = try searchTerm(args["query"], maxLength: 120, message: "Use a shorter email search.")
            let sender = try searchTerm(args["sender"], maxLength: 120, message: "Use a shorter email sender.")
            let mailbox = try Mailbox.parse(args["mailbox"])
            let label = try searchTerm(args["label"], maxLength: 120, message: "Use a shorter email label.")
            let hasAttachment = try boolValue(args["hasAttachment"], message: "The attachment filter must be true or false.")
            let includeDraftsArg = try boolValue(args["includeDrafts"], message: "The drafts option must be true or false.")
            let includeDrafts = includeDraftsArg ?? (mailbox == .drafts)
            let rawMaxThreads = try intValue(args["maxThreads"], message: "Compare between 1 and 4 email threads.") ?? 1
            guard rawMaxThreads >= 1 else {
                throw AssistantFailure(message: "Compare between 1 and 4 email threads.")
            }
            let maxThreads = min(4, rawMaxThreads)
            let rawMessageLimit = try intValue(args["limit"], message: "Read between 1 and 10 messages per thread.") ?? 6
            guard rawMessageLimit >= 1 else {
                throw AssistantFailure(message: "Read between 1 and 10 messages per thread.")
            }
            let messageLimit = min(10, rawMessageLimit)
            let messageOffset = try decodeMessageCursor(args["cursor"])
            let includeAttachmentsList = try boolValue(args["includeAttachmentsList"], message: "Invalid attachment summary option.") ?? true

            guard selectionKey != nil || query != nil || sender != nil || mailbox != nil || label != nil || hasAttachment == true else {
                throw AssistantFailure(message: "Tell me a thread subject, sender, mailbox, or label.")
            }

            return ThreadRequest(
                query: query,
                sender: sender,
                selectionKey: selectionKey,
                mailbox: mailbox,
                label: label,
                hasAttachment: hasAttachment,
                includeDrafts: includeDrafts,
                maxThreads: maxThreads,
                messageLimit: messageLimit,
                messageOffset: messageOffset,
                includeAttachmentsList: includeAttachmentsList
            )
        }
    }

    struct AttachmentRequest: Equatable {
        let selectionKey: String?
        let query: String?
        let sender: String?
        let filename: String?
        let maxChars: Int

        static func parse(_ args: [String: Any]) throws -> AttachmentRequest {
            let selectionKey = try cleanSelectionKey(args["selectionKey"])
            let query = try searchTerm(args["query"], maxLength: 120, message: "Use a shorter email search.")
            let sender = try searchTerm(args["sender"], maxLength: 120, message: "Use a shorter email sender.")
            let filename = try searchTerm(args["filename"], maxLength: 255, message: "Use a shorter attachment filename.")
            let rawMaxChars = try intValue(args["maxChars"], message: "Choose a valid character limit.") ?? 3000
            let maxChars = min(4000, max(500, rawMaxChars))

            guard selectionKey != nil || query != nil || sender != nil || filename != nil else {
                throw AssistantFailure(message: "Tell me which email thread or attachment filename to read.")
            }

            return AttachmentRequest(
                selectionKey: selectionKey,
                query: query,
                sender: sender,
                filename: filename,
                maxChars: maxChars
            )
        }
    }

    static func encodeKeysetCursor(sortKey: Int64, tie: Int64) -> String {
        "k:\(sortKey):\(tie)"
    }

    static func decodeKeysetCursor(_ raw: Any?) throws -> (sortKey: Int64, tie: Int64)? {
        guard let raw, !(raw is NSNull) else { return nil }
        guard let text = raw as? String else {
            throw AssistantFailure(message: "The email cursor is invalid.")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "k",
              let sortKey = Int64(parts[1]), String(sortKey) == parts[1],
              let tie = Int64(parts[2]), String(tie) == parts[2] else {
            throw AssistantFailure(message: "The email cursor is invalid.")
        }
        return (sortKey: sortKey, tie: tie)
    }

    static func encodeMessageCursor(offset: Int) -> String {
        "m:\(offset)"
    }

    static func decodeMessageCursor(_ raw: Any?) throws -> Int {
        guard let raw, !(raw is NSNull) else { return 0 }
        guard let text = raw as? String else {
            throw AssistantFailure(message: "The message cursor is invalid.")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "m",
              let offset = Int(parts[1]), String(offset) == parts[1],
              (0...200).contains(offset) else {
            throw AssistantFailure(message: "The message cursor is invalid.")
        }
        return offset
    }

    static func paginationNote(hasMore: Bool, nextCursor: String?, returnedCount: Int, tool: String) -> String? {
        guard hasMore, let nextCursor, !nextCursor.isEmpty else { return nil }
        return "Showing \(returnedCount) results. Call \(tool) again with cursor \"\(nextCursor)\" to read more."
    }

    // MARK: - Helpers

    private static func cleanString(_ raw: Any?) -> String? {
        guard let raw, !(raw is NSNull) else { return nil }
        guard let text = raw as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func searchTerm(_ raw: Any?, maxLength: Int, message: String) throws -> String? {
        guard let raw, !(raw is NSNull) else { return nil }
        guard let text = raw as? String else { throw AssistantFailure(message: message) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count <= maxLength,
              trimmed.contains(where: { $0.isLetter || $0.isNumber }) else {
            throw AssistantFailure(message: message)
        }
        return trimmed
    }

    private static func cleanSelectionKey(_ raw: Any?) throws -> String? {
        guard let raw, !(raw is NSNull) else { return nil }
        guard let text = raw as? String else {
            throw AssistantFailure(message: "The selected email identifier is invalid.")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count <= 128,
              trimmed.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }) else {
            throw AssistantFailure(message: "The selected email identifier is invalid.")
        }
        return trimmed
    }

    private static func intValue(_ raw: Any?, message: String) throws -> Int? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
           floor(number.doubleValue) == number.doubleValue {
            return number.intValue
        }
        throw AssistantFailure(message: message)
    }

    private static func boolValue(_ raw: Any?, message: String) throws -> Bool? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue
        }
        throw AssistantFailure(message: message)
    }
}

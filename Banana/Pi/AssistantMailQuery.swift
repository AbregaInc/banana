import Foundation

enum AssistantMailQuery {
    static let unsupportedFolderNames: Set<String> = ["spam", "junk", "trash", "bin", "deleted"]
    static let unsupportedFolderMessage =
        "I can’t search or read Spam or Trash folders from chat. Supported mailboxes are inbox, sent, drafts, starred, important, and all."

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
            if AssistantMailQuery.unsupportedFolderNames.contains(normalized) {
                throw AssistantFailure(message: AssistantMailQuery.unsupportedFolderMessage)
            }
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
        let includeRemote: Bool?

        init(
            mailbox: Mailbox?,
            query: String?,
            sender: String?,
            period: String?,
            unread: Bool?,
            hasAttachment: Bool?,
            label: String?,
            limit: Int,
            before: (sortKey: Int64, tie: Int64)?,
            includeRemote: Bool? = nil
        ) {
            self.mailbox = mailbox
            self.query = query
            self.sender = sender
            self.period = period
            self.unread = unread
            self.hasAttachment = hasAttachment
            self.label = label
            self.limit = limit
            self.before = before
            self.includeRemote = includeRemote
        }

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
                && lhs.includeRemote == rhs.includeRemote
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
            if let label, AssistantMailQuery.unsupportedFolderNames.contains(label.lowercased()) {
                throw AssistantFailure(message: AssistantMailQuery.unsupportedFolderMessage)
            }
            let period = cleanString(args["period"])
            if let period, !supportedPeriods.contains(period) {
                throw AssistantFailure(message: "Use a supported email date range.")
            }
            let unread = try boolValue(args["unread"], message: "The unread filter must be true or false.")
            let hasAttachment = try boolValue(args["hasAttachment"], message: "The attachment filter must be true or false.")
            let includeRemote = try boolValue(args["includeRemote"], message: "The remote search option must be true or false.")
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
                before: before,
                includeRemote: includeRemote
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
        let includeRemote: Bool?

        init(
            query: String?,
            sender: String?,
            selectionKey: String?,
            mailbox: Mailbox?,
            label: String?,
            hasAttachment: Bool?,
            includeDrafts: Bool,
            maxThreads: Int,
            messageLimit: Int,
            messageOffset: Int,
            includeAttachmentsList: Bool,
            includeRemote: Bool? = nil
        ) {
            self.query = query
            self.sender = sender
            self.selectionKey = selectionKey
            self.mailbox = mailbox
            self.label = label
            self.hasAttachment = hasAttachment
            self.includeDrafts = includeDrafts
            self.maxThreads = maxThreads
            self.messageLimit = messageLimit
            self.messageOffset = messageOffset
            self.includeAttachmentsList = includeAttachmentsList
            self.includeRemote = includeRemote
        }

        static func parse(_ args: [String: Any]) throws -> ThreadRequest {
            let selectionKey = try cleanSelectionKey(args["selectionKey"])
            let query = try searchTerm(args["query"], maxLength: 120, message: "Use a shorter email search.")
            let sender = try searchTerm(args["sender"], maxLength: 120, message: "Use a shorter email sender.")
            let mailbox = try Mailbox.parse(args["mailbox"])
            let label = try searchTerm(args["label"], maxLength: 120, message: "Use a shorter email label.")
            if let label, AssistantMailQuery.unsupportedFolderNames.contains(label.lowercased()) {
                throw AssistantFailure(message: AssistantMailQuery.unsupportedFolderMessage)
            }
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
            let includeRemote = try boolValue(args["includeRemote"], message: "The remote search option must be true or false.")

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
                includeAttachmentsList: includeAttachmentsList,
                includeRemote: includeRemote
            )
        }
    }

    struct AttachmentRequest: Equatable {
        let selectionKey: String?
        let query: String?
        let sender: String?
        let filename: String?
        let maxChars: Int
        let download: Bool
        let maxFiles: Int
        let maxPages: Int
        let maxExtractBytes: Int
        let maxDownloadBytes: Int
        let frontier: Bool

        init(
            selectionKey: String?,
            query: String?,
            sender: String?,
            filename: String?,
            maxChars: Int,
            download: Bool = false,
            maxFiles: Int = 3,
            maxPages: Int = 6,
            maxExtractBytes: Int = 524_288,
            maxDownloadBytes: Int = 5_242_880,
            frontier: Bool = false
        ) {
            self.selectionKey = selectionKey
            self.query = query
            self.sender = sender
            self.filename = filename
            self.maxChars = maxChars
            self.download = download
            self.maxFiles = maxFiles
            self.maxPages = maxPages
            self.maxExtractBytes = maxExtractBytes
            self.maxDownloadBytes = maxDownloadBytes
            self.frontier = frontier
        }

        static func parse(_ args: [String: Any], frontier: Bool = false) throws -> AttachmentRequest {
            let selectionKey = try cleanSelectionKey(args["selectionKey"])
            let query = try searchTerm(args["query"], maxLength: 120, message: "Use a shorter email search.")
            let sender = try searchTerm(args["sender"], maxLength: 120, message: "Use a shorter email sender.")
            let filename = try searchTerm(args["filename"], maxLength: 255, message: "Use a shorter attachment filename.")
            let defaultChars = frontier ? 16_000 : 3_000
            let upperChars = frontier ? 32_000 : 4_000
            let rawMaxChars = try intValue(args["maxChars"], message: "Choose a valid character limit.") ?? defaultChars
            let maxChars = min(upperChars, max(500, rawMaxChars))
            let explicitDownload = try boolValue(args["download"], message: "The download option must be true or false.")
            let download = explicitDownload ?? frontier

            guard selectionKey != nil || query != nil || sender != nil || filename != nil else {
                throw AssistantFailure(message: "Tell me which email thread or attachment filename to read.")
            }

            return AttachmentRequest(
                selectionKey: selectionKey,
                query: query,
                sender: sender,
                filename: filename,
                maxChars: maxChars,
                download: download,
                maxFiles: frontier ? 6 : 3,
                maxPages: frontier ? 24 : 6,
                maxExtractBytes: frontier ? 10_485_760 : 524_288,
                maxDownloadBytes: frontier ? 10_485_760 : 5_242_880,
                frontier: frontier
            )
        }
    }

    struct MailDraftRequest: Equatable {
        let to: [String]
        let cc: [String]
        let bcc: [String]
        let subject: String
        let body: String
        let account: String?

        static func parse(_ args: [String: Any]) throws -> MailDraftRequest {
            let to = try parseEmailList(args["to"], requiredMessage: "Specify at least one recipient email address.")
            let cc = try parseEmailList(args["cc"], requiredMessage: nil)
            let bcc = try parseEmailList(args["bcc"], requiredMessage: nil)
            guard !to.isEmpty else {
                throw AssistantFailure(message: "Specify at least one recipient email address.")
            }
            guard to.count + cc.count + bcc.count <= 20 else {
                throw AssistantFailure(message: "Use at most 20 total email recipients.")
            }
            let subject = try cleanText(args["subject"], maxLength: 240, message: "Give the email draft a subject (up to 240 characters).")
            let body = try cleanText(args["body"], maxLength: 8000, message: "Give the email draft a message body (up to 8,000 characters).")
            let account = cleanString(args["account"])?.lowercased()
            if let account, !isPlausibleEmail(account) {
                throw AssistantFailure(message: "Choose a valid sender account email address.")
            }
            return MailDraftRequest(to: to, cc: cc, bcc: bcc, subject: subject, body: body, account: account)
        }
    }

    struct MailReplyRequest: Equatable {
        enum ReplyMode: String, Equatable, Codable, Sendable {
            case reply
            case replyAll = "reply_all"
            case forward
        }

        let selectionKey: String?
        let query: String?
        let sender: String?
        let mode: ReplyMode
        let to: [String]
        let cc: [String]
        let body: String

        static func parse(_ args: [String: Any]) throws -> MailReplyRequest {
            let selectionKey = try cleanSelectionKey(args["selectionKey"])
            let query = try searchTerm(args["query"], maxLength: 120, message: "Use a shorter email search.")
            let sender = try searchTerm(args["sender"], maxLength: 120, message: "Use a shorter email sender.")
            guard selectionKey != nil || query != nil || sender != nil else {
                throw AssistantFailure(message: "Tell me which email thread to reply to or forward.")
            }
            let rawMode = cleanString(args["mode"])?.lowercased() ?? "reply"
            guard let mode = ReplyMode(rawValue: rawMode) else {
                throw AssistantFailure(message: "Choose reply, reply_all, or forward.")
            }
            let to = try parseEmailList(args["to"], requiredMessage: nil)
            let cc = try parseEmailList(args["cc"], requiredMessage: nil)
            if mode == .forward && to.isEmpty {
                throw AssistantFailure(message: "Specify at least one recipient email address to forward to.")
            }
            guard to.count + cc.count <= 20 else {
                throw AssistantFailure(message: "Use at most 20 total email recipients.")
            }
            let body = try cleanText(args["body"], maxLength: 8000, message: "Write a reply or forward message body (up to 8,000 characters).")
            return MailReplyRequest(
                selectionKey: selectionKey,
                query: query,
                sender: sender,
                mode: mode,
                to: to,
                cc: cc,
                body: body
            )
        }
    }

    struct MailTriageRequest: Equatable {
        enum Action: String, Equatable, Codable, Sendable {
            case archive, unarchive
            case markRead = "mark_read"
            case markUnread = "mark_unread"
            case star, unstar
            case snooze, unsnooze
            case addLabel = "add_label"
            case removeLabel = "remove_label"
            case trash, unsubscribe
        }

        let action: Action
        let selectionKeys: [String]
        let query: String?
        let sender: String?
        let mailbox: Mailbox?
        let label: String?
        let snoozeUntil: Date?
        let ifNoReply: Bool

        static func parse(
            _ args: [String: Any],
            now: Date = Date(),
            calendar: Calendar = .autoupdatingCurrent
        ) throws -> MailTriageRequest {
            guard let rawAction = cleanString(args["action"])?.lowercased(),
                  let action = Action(rawValue: rawAction) else {
                throw AssistantFailure(message: "Choose a supported email action: archive, mark read/unread, star/unstar, snooze/unsnooze, add/remove label, trash, or unsubscribe.")
            }

            var keys: [String] = []
            if let single = try cleanSelectionKey(args["selectionKey"]) {
                keys.append(single)
            }
            if let rawList = args["selectionKeys"], !(rawList is NSNull) {
                guard let array = rawList as? [Any] else {
                    throw AssistantFailure(message: "The selected email identifiers are invalid.")
                }
                for entry in array {
                    if let key = try cleanSelectionKey(entry), !keys.contains(key) {
                        keys.append(key)
                    }
                }
            }
            guard keys.count <= 10 else {
                throw AssistantFailure(message: "Confirm actions on at most 10 email threads at a time.")
            }

            let query = try searchTerm(args["query"], maxLength: 120, message: "Use a shorter email search.")
            let sender = try searchTerm(args["sender"], maxLength: 120, message: "Use a shorter email sender.")
            let mailbox = try Mailbox.parse(args["mailbox"])
            guard !keys.isEmpty || query != nil || sender != nil || mailbox != nil else {
                throw AssistantFailure(message: "Tell me which email thread or sender to act on.")
            }

            let label = try searchTerm(args["label"], maxLength: 120, message: "Use a shorter email label.")
            if let label, ["spam", "trash", "junk", "bin", "deleted"].contains(label.lowercased()) {
                throw AssistantFailure(message: "Spam and Trash system labels cannot be edited directly with label actions.")
            }
            if (action == .addLabel || action == .removeLabel) && label == nil {
                throw AssistantFailure(message: "Specify which label to apply or remove.")
            }

            let ifNoReply = try boolValue(args["ifNoReply"], message: "Invalid snooze condition.") ?? false
            guard !ifNoReply else {
                throw AssistantFailure(message: "Snooze if no reply is not supported; use a regular snooze instead.")
            }
            var snoozeUntil: Date? = nil
            if action == .snooze {
                if let rawDay = cleanString(args["snoozeUntilDay"]) {
                    let dayKey = AssistantLocalDay.key(rawDay, now: now, calendar: calendar)
                    let baseDay = try AssistantCalendarQuery.parseDay(dayKey, calendar: calendar)
                    let rawTime = cleanString(args["snoozeUntilTime"]) ?? "09:00"
                    let parts = rawTime.split(separator: ":", omittingEmptySubsequences: false)
                    guard parts.count == 2, parts[0].count == 2, parts[1].count == 2,
                          let hour = Int(parts[0]), let minute = Int(parts[1]),
                          (0...23).contains(hour), (0...59).contains(minute),
                          let target = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: baseDay),
                          calendar.component(.hour, from: target) == hour,
                          calendar.component(.minute, from: target) == minute else {
                        throw AssistantFailure(message: "Use a valid snooze time in 24-hour HH:mm format.")
                    }
                    guard target > now else {
                        throw AssistantFailure(message: "Choose a future day and time to snooze this email until.")
                    }
                    snoozeUntil = target
                } else if let rawISO = cleanString(args["snoozeUntil"]),
                          let parsed = try? Date(rawISO, strategy: .iso8601), parsed > now {
                    snoozeUntil = parsed
                } else {
                    throw AssistantFailure(message: "Tell me which day to snooze this email until.")
                }
            }

            return MailTriageRequest(
                action: action,
                selectionKeys: keys,
                query: query,
                sender: sender,
                mailbox: mailbox,
                label: label,
                snoozeUntil: snoozeUntil,
                ifNoReply: ifNoReply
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

    static func disjunctiveClauses(for query: String) -> [[String]] {
        let rawClauses = query.components(separatedBy: " OR ")
        let clauses: [[String]] = rawClauses.compactMap { raw in
            let words = raw
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
            return words.isEmpty ? nil : words
        }
        return clauses
    }

    static func ftsMatch(for query: String) -> String? {
        let clauses = disjunctiveClauses(for: query)
        guard !clauses.isEmpty else { return nil }
        let rendered = clauses.map { words -> String in
            let joined = words.map { "\"" + $0 + "\"*" }.joined(separator: " AND ")
            return clauses.count > 1 && words.count > 1 ? "(" + joined + ")" : joined
        }
        return rendered.joined(separator: " OR ")
    }

    static func gmailQueryExpression(for query: String, sanitizeWord: (String) -> String?) -> String? {
        let rawClauses = query.components(separatedBy: " OR ")
        let clauses: [[String]] = rawClauses.compactMap { raw in
            let words = raw
                .split(whereSeparator: \.isWhitespace)
                .compactMap { sanitizeWord(String($0)) }
            return words.isEmpty ? nil : words
        }
        guard !clauses.isEmpty else { return nil }
        if clauses.count == 1 {
            return clauses[0].joined(separator: " ")
        }
        let rendered = clauses.map { words -> String in
            let joined = words.joined(separator: " ")
            return words.count > 1 ? "(" + joined + ")" : joined
        }
        return rendered.joined(separator: " OR ")
    }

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

    private static func cleanText(_ raw: Any?, maxLength: Int, message: String) throws -> String {
        guard let text = cleanString(raw), text.count <= maxLength else {
            throw AssistantFailure(message: message)
        }
        return text
    }

    private static func parseEmailList(_ raw: Any?, requiredMessage: String?) throws -> [String] {
        guard let raw, !(raw is NSNull) else { return [] }
        let items: [String]
        if let list = raw as? [Any] {
            var collected: [String] = []
            for entry in list {
                guard let value = cleanString(entry) else {
                    throw AssistantFailure(message: "Each email recipient must be a valid email address.")
                }
                collected.append(value.lowercased())
            }
            items = collected
        } else if let single = cleanString(raw) {
            items = [single.lowercased()]
        } else {
            throw AssistantFailure(message: requiredMessage ?? "Each email recipient must be a valid email address.")
        }
        var seen = Set<String>()
        var result: [String] = []
        for email in items {
            guard isPlausibleEmail(email) else {
                throw AssistantFailure(message: "Use valid email addresses (not just display names) for recipients.")
            }
            if seen.insert(email).inserted {
                result.append(email)
            }
        }
        return result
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
}

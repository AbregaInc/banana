#if !BANANA_PUBLIC
import Foundation

enum GmailDecodeLimit: Error, Equatable {
    case partsTooDeep
}

extension KeyedDecodingContainer {

    func gmail<T: Decodable>(_ type: T.Type, _ key: Key) throws -> T? {
        do {
            return try decodeIfPresent(type, forKey: key)
        } catch let limit as GmailDecodeLimit {
            throw limit
        } catch {
            return nil
        }
    }

    func gmailUInt64(_ key: Key) -> UInt64? {
        if let text = try? decodeIfPresent(String.self, forKey: key) { return GmailNumber.unsigned(text) }
        return try? decodeIfPresent(UInt64.self, forKey: key)
    }

    func gmailInt64(_ key: Key) -> Int64? {
        if let text = try? decodeIfPresent(String.self, forKey: key) { return GmailNumber.signed(text) }
        return try? decodeIfPresent(Int64.self, forKey: key)
    }

    func gmailInt(_ key: Key) -> Int? {
        if let number = try? decodeIfPresent(Int.self, forKey: key) { return number }
        if let text = try? decodeIfPresent(String.self, forKey: key), let value = GmailNumber.signed(text) {
            return Int(exactly: value)
        }
        return nil
    }
}

enum GmailNumber {
    static func unsigned(_ text: String) -> UInt64? {
        guard !text.isEmpty, text.utf8.count <= 20, text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 })
        else { return nil }
        return UInt64(text)
    }

    static func signed(_ text: String) -> Int64? {
        let digits = text.hasPrefix("-") ? text.dropFirst() : Substring(text)
        guard !digits.isEmpty, digits.utf8.count <= 19, digits.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 })
        else { return nil }
        return Int64(text)
    }
}

enum GmailFormat: String, Equatable, Hashable, Sendable {
    case minimal, header, full

    var apiValue: String {
        switch self {
        case .minimal: return "minimal"
        case .header: return "metadata"
        case .full: return "full"
        }
    }
}

struct GmailProfile: Codable, Equatable, Sendable {
    var emailAddress: String?
    var messagesTotal: Int?
    var threadsTotal: Int?
    var historyId: UInt64?

    private enum CodingKeys: String, CodingKey {
        case emailAddress, messagesTotal, threadsTotal, historyId
    }

    init(emailAddress: String? = nil, messagesTotal: Int? = nil, threadsTotal: Int? = nil,
         historyId: UInt64? = nil) {
        self.emailAddress = emailAddress
        self.messagesTotal = messagesTotal
        self.threadsTotal = threadsTotal
        self.historyId = historyId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        emailAddress = try c.gmail(String.self, .emailAddress)
        messagesTotal = c.gmailInt(.messagesTotal)
        threadsTotal = c.gmailInt(.threadsTotal)
        historyId = c.gmailUInt64(.historyId)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(emailAddress, forKey: .emailAddress)
        try c.encodeIfPresent(messagesTotal, forKey: .messagesTotal)
        try c.encodeIfPresent(threadsTotal, forKey: .threadsTotal)
        try c.encodeIfPresent(historyId.map { String($0) }, forKey: .historyId)
    }
}

struct GmailLabelColor: Codable, Equatable, Sendable {
    var textColor: String?
    var backgroundColor: String?

    init(textColor: String? = nil, backgroundColor: String? = nil) {
        self.textColor = textColor
        self.backgroundColor = backgroundColor
    }

    private enum CodingKeys: String, CodingKey { case textColor, backgroundColor }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        textColor = try c.gmail(String.self, .textColor)
        backgroundColor = try c.gmail(String.self, .backgroundColor)
    }
}

struct GmailLabel: Codable, Equatable, Sendable {
    var id: String?
    var name: String?
    var type: String?
    var messageListVisibility: String?
    var labelListVisibility: String?
    var messagesTotal: Int?
    var messagesUnread: Int?
    var threadsTotal: Int?
    var threadsUnread: Int?
    var color: GmailLabelColor?

    init(id: String? = nil, name: String? = nil, type: String? = nil,
         messageListVisibility: String? = nil, labelListVisibility: String? = nil,
         messagesTotal: Int? = nil, messagesUnread: Int? = nil, threadsTotal: Int? = nil,
         threadsUnread: Int? = nil, color: GmailLabelColor? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.messageListVisibility = messageListVisibility
        self.labelListVisibility = labelListVisibility
        self.messagesTotal = messagesTotal
        self.messagesUnread = messagesUnread
        self.threadsTotal = threadsTotal
        self.threadsUnread = threadsUnread
        self.color = color
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, type, messageListVisibility, labelListVisibility
        case messagesTotal, messagesUnread, threadsTotal, threadsUnread, color
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.gmail(String.self, .id)
        name = try c.gmail(String.self, .name)
        type = try c.gmail(String.self, .type)
        messageListVisibility = try c.gmail(String.self, .messageListVisibility)
        labelListVisibility = try c.gmail(String.self, .labelListVisibility)
        messagesTotal = c.gmailInt(.messagesTotal)
        messagesUnread = c.gmailInt(.messagesUnread)
        threadsTotal = c.gmailInt(.threadsTotal)
        threadsUnread = c.gmailInt(.threadsUnread)
        color = try c.gmail(GmailLabelColor.self, .color)
    }
}

struct GmailHeader: Codable, Equatable, Sendable {
    var name: String?
    var value: String?

    init(name: String? = nil, value: String? = nil) {
        self.name = name
        self.value = value
    }

    private enum CodingKeys: String, CodingKey { case name, value }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.gmail(String.self, .name)
        value = try c.gmail(String.self, .value)
    }
}

struct GmailPartBody: Codable, Equatable, Sendable {
    var attachmentId: String?
    var size: Int?
    var data: String?

    init(attachmentId: String? = nil, size: Int? = nil, data: String? = nil) {
        self.attachmentId = attachmentId
        self.size = size
        self.data = data
    }

    private enum CodingKeys: String, CodingKey { case attachmentId, size, data }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        attachmentId = try c.gmail(String.self, .attachmentId)
        size = c.gmailInt(.size)
        data = try c.gmail(String.self, .data)
    }
}

struct GmailPart: Codable, Equatable, Sendable {
    var partId: String?
    var mimeType: String?
    var filename: String?
    var headers: [GmailHeader]?
    var body: GmailPartBody?
    var parts: [GmailPart]?

    init(partId: String? = nil, mimeType: String? = nil, filename: String? = nil,
         headers: [GmailHeader]? = nil, body: GmailPartBody? = nil, parts: [GmailPart]? = nil) {
        self.partId = partId
        self.mimeType = mimeType
        self.filename = filename
        self.headers = headers
        self.body = body
        self.parts = parts
    }

    private enum CodingKeys: String, CodingKey {
        case partId, mimeType, filename, headers, body, parts
    }

    static let maxDepth = 64

    init(from decoder: Decoder) throws {
        let depth = decoder.codingPath.reduce(0) { $0 + ($1.stringValue == "parts" ? 1 : 0) }
        if depth > Self.maxDepth { throw GmailDecodeLimit.partsTooDeep }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        partId = try c.gmail(String.self, .partId)
        mimeType = try c.gmail(String.self, .mimeType)
        filename = try c.gmail(String.self, .filename)
        headers = try c.gmail([GmailHeader].self, .headers)
        body = try c.gmail(GmailPartBody.self, .body)
        parts = try c.gmail([GmailPart].self, .parts)
    }
}

struct GmailMessage: Codable, Equatable, Sendable {
    var id: String?
    var threadId: String?
    var labelIds: [String]?
    var snippet: String?
    var historyId: UInt64?
    var internalDate: Int64?
    var sizeEstimate: Int?
    var payload: GmailPart?

    init(id: String? = nil, threadId: String? = nil, labelIds: [String]? = nil,
         snippet: String? = nil, historyId: UInt64? = nil, internalDate: Int64? = nil,
         sizeEstimate: Int? = nil, payload: GmailPart? = nil) {
        self.id = id
        self.threadId = threadId
        self.labelIds = labelIds
        self.snippet = snippet
        self.historyId = historyId
        self.internalDate = internalDate
        self.sizeEstimate = sizeEstimate
        self.payload = payload
    }

    private enum CodingKeys: String, CodingKey {
        case id, threadId, labelIds, snippet, historyId, internalDate, sizeEstimate, payload
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.gmail(String.self, .id)
        threadId = try c.gmail(String.self, .threadId)
        labelIds = try c.gmail([String].self, .labelIds)
        snippet = try c.gmail(String.self, .snippet)
        historyId = c.gmailUInt64(.historyId)
        internalDate = c.gmailInt64(.internalDate)
        sizeEstimate = c.gmailInt(.sizeEstimate)
        payload = try c.gmail(GmailPart.self, .payload)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encodeIfPresent(threadId, forKey: .threadId)
        try c.encodeIfPresent(labelIds, forKey: .labelIds)
        try c.encodeIfPresent(snippet, forKey: .snippet)
        try c.encodeIfPresent(historyId.map { String($0) }, forKey: .historyId)
        try c.encodeIfPresent(internalDate.map { String($0) }, forKey: .internalDate)
        try c.encodeIfPresent(sizeEstimate, forKey: .sizeEstimate)
        try c.encodeIfPresent(payload, forKey: .payload)
    }
}

struct GmailThread: Codable, Equatable, Sendable {
    var id: String?
    var historyId: UInt64?
    var messages: [GmailMessage]?

    init(id: String? = nil, historyId: UInt64? = nil, messages: [GmailMessage]? = nil) {
        self.id = id
        self.historyId = historyId
        self.messages = messages
    }

    private enum CodingKeys: String, CodingKey { case id, historyId, messages }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.gmail(String.self, .id)
        historyId = c.gmailUInt64(.historyId)
        messages = try c.decodeIfPresent([GmailMessage].self, forKey: .messages)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encodeIfPresent(historyId.map { String($0) }, forKey: .historyId)
        try c.encodeIfPresent(messages, forKey: .messages)
    }
}

struct GmailMessageRef: Codable, Equatable, Sendable {
    var id: String?
    var threadId: String?

    init(id: String? = nil, threadId: String? = nil) {
        self.id = id
        self.threadId = threadId
    }

    private enum CodingKeys: String, CodingKey { case id, threadId }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.gmail(String.self, .id)
        threadId = try c.gmail(String.self, .threadId)
    }
}

struct GmailIDPage: Codable, Equatable, Sendable {
    var messages: [GmailMessageRef]?
    var nextPageToken: String?
    var resultSizeEstimate: Int?

    init(messages: [GmailMessageRef]? = nil, nextPageToken: String? = nil,
         resultSizeEstimate: Int? = nil) {
        self.messages = messages
        self.nextPageToken = nextPageToken
        self.resultSizeEstimate = resultSizeEstimate
    }

    private enum CodingKeys: String, CodingKey { case messages, nextPageToken, resultSizeEstimate }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messages = try c.decodeIfPresent([GmailMessageRef].self, forKey: .messages)
        nextPageToken = try c.decodeIfPresent(String.self, forKey: .nextPageToken)
        resultSizeEstimate = c.gmailInt(.resultSizeEstimate)
    }
}

struct GmailHistoryChange: Codable, Equatable, Sendable {
    var message: GmailMessage?
    var labelIds: [String]?

    init(message: GmailMessage? = nil, labelIds: [String]? = nil) {
        self.message = message
        self.labelIds = labelIds
    }

    private enum CodingKeys: String, CodingKey { case message, labelIds }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        message = try c.gmail(GmailMessage.self, .message)
        labelIds = try c.gmail([String].self, .labelIds)
    }
}

struct GmailHistoryRecord: Codable, Equatable, Sendable {
    var id: UInt64?
    var messagesAdded: [GmailHistoryChange]?
    var messagesDeleted: [GmailHistoryChange]?
    var labelsAdded: [GmailHistoryChange]?
    var labelsRemoved: [GmailHistoryChange]?

    init(id: UInt64? = nil, messagesAdded: [GmailHistoryChange]? = nil,
         messagesDeleted: [GmailHistoryChange]? = nil, labelsAdded: [GmailHistoryChange]? = nil,
         labelsRemoved: [GmailHistoryChange]? = nil) {
        self.id = id
        self.messagesAdded = messagesAdded
        self.messagesDeleted = messagesDeleted
        self.labelsAdded = labelsAdded
        self.labelsRemoved = labelsRemoved
    }

    private enum CodingKeys: String, CodingKey {
        case id, messagesAdded, messagesDeleted, labelsAdded, labelsRemoved
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.gmailUInt64(.id)
        messagesAdded = try c.decodeIfPresent([GmailHistoryChange].self, forKey: .messagesAdded)
        messagesDeleted = try c.decodeIfPresent([GmailHistoryChange].self, forKey: .messagesDeleted)
        labelsAdded = try c.decodeIfPresent([GmailHistoryChange].self, forKey: .labelsAdded)
        labelsRemoved = try c.decodeIfPresent([GmailHistoryChange].self, forKey: .labelsRemoved)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(id.map { String($0) }, forKey: .id)
        try c.encodeIfPresent(messagesAdded, forKey: .messagesAdded)
        try c.encodeIfPresent(messagesDeleted, forKey: .messagesDeleted)
        try c.encodeIfPresent(labelsAdded, forKey: .labelsAdded)
        try c.encodeIfPresent(labelsRemoved, forKey: .labelsRemoved)
    }
}

struct GmailHistoryPage: Codable, Equatable, Sendable {
    var history: [GmailHistoryRecord]?
    var nextPageToken: String?
    var historyId: UInt64?

    init(history: [GmailHistoryRecord]? = nil, nextPageToken: String? = nil,
         historyId: UInt64? = nil) {
        self.history = history
        self.nextPageToken = nextPageToken
        self.historyId = historyId
    }

    private enum CodingKeys: String, CodingKey { case history, nextPageToken, historyId }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        history = try c.decodeIfPresent([GmailHistoryRecord].self, forKey: .history)
        nextPageToken = try c.decodeIfPresent(String.self, forKey: .nextPageToken)
        historyId = c.gmailUInt64(.historyId)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(history, forKey: .history)
        try c.encodeIfPresent(nextPageToken, forKey: .nextPageToken)
        try c.encodeIfPresent(historyId.map { String($0) }, forKey: .historyId)
    }
}

struct GmailDraft: Codable, Equatable, Sendable {
    var id: String?
    var message: GmailMessage?

    init(id: String? = nil, message: GmailMessage? = nil) {
        self.id = id
        self.message = message
    }

    private enum CodingKeys: String, CodingKey { case id, message }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.gmail(String.self, .id)
        message = try c.gmail(GmailMessage.self, .message)
    }
}

struct GmailDraftPage: Codable, Equatable, Sendable {
    var drafts: [GmailDraft]?
    var nextPageToken: String?

    init(drafts: [GmailDraft]? = nil, nextPageToken: String? = nil) {
        self.drafts = drafts
        self.nextPageToken = nextPageToken
    }

    private enum CodingKeys: String, CodingKey { case drafts, nextPageToken }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        drafts = try c.decodeIfPresent([GmailDraft].self, forKey: .drafts)
        nextPageToken = try c.gmail(String.self, .nextPageToken)
    }
}

struct GmailSendAs: Codable, Equatable, Sendable {
    var sendAsEmail: String?
    var displayName: String?
    var replyToAddress: String?
    var signature: String?
    var isPrimary: Bool?
    var isDefault: Bool?
    var verificationStatus: String?

    init(sendAsEmail: String? = nil, displayName: String? = nil, replyToAddress: String? = nil,
         signature: String? = nil, isPrimary: Bool? = nil, isDefault: Bool? = nil,
         verificationStatus: String? = nil) {
        self.sendAsEmail = sendAsEmail
        self.displayName = displayName
        self.replyToAddress = replyToAddress
        self.signature = signature
        self.isPrimary = isPrimary
        self.isDefault = isDefault
        self.verificationStatus = verificationStatus
    }

    private enum CodingKeys: String, CodingKey {
        case sendAsEmail, displayName, replyToAddress, signature, isPrimary, isDefault
        case verificationStatus
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sendAsEmail = try c.gmail(String.self, .sendAsEmail)
        displayName = try c.gmail(String.self, .displayName)
        replyToAddress = try c.gmail(String.self, .replyToAddress)
        signature = try c.gmail(String.self, .signature)
        isPrimary = try c.gmail(Bool.self, .isPrimary)
        isDefault = try c.gmail(Bool.self, .isDefault)
        verificationStatus = try c.gmail(String.self, .verificationStatus)
    }
}

struct GmailLabelList: Codable, Equatable, Sendable {
    var labels: [GmailLabel]?

    init(labels: [GmailLabel]? = nil) { self.labels = labels }

    private enum CodingKeys: String, CodingKey { case labels }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        labels = try c.decodeIfPresent([GmailLabel].self, forKey: .labels)
    }
}

struct GmailSendAsList: Codable, Equatable, Sendable {
    var sendAs: [GmailSendAs]?

    init(sendAs: [GmailSendAs]? = nil) { self.sendAs = sendAs }

    private enum CodingKeys: String, CodingKey { case sendAs }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sendAs = try c.decodeIfPresent([GmailSendAs].self, forKey: .sendAs)
    }
}

extension GmailSendAsList {
    func identities(account: String) -> [MailIdentity] {
        let owner = account.lowercased()
        var seen: Set<String> = [owner]
        let aliases = (sendAs ?? []).compactMap { alias -> MailIdentity? in
            guard let address = alias.sendAsEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
                  MailAddressRules.isValid(address), alias.verificationStatus == nil || alias.verificationStatus == "accepted",
                  seen.insert(address.lowercased()).inserted else { return nil }
            let name = alias.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
            return MailIdentity(account: account, address: address, name: name?.isEmpty == false ? name : nil,
                                isDefault: false, hasSignature: false)
        }
        return [MailIdentity(account: account, address: account, name: nil, isDefault: true, hasSignature: true)] + aliases
    }
}

struct MIMEStructure: Codable, Equatable, Sendable {

    struct Part: Codable, Equatable, Sendable {
        var partID: String
        var mimeType: String
        var filename: String?
        var size: Int?
        var attachmentID: String?
        var contentID: String?
        var isInline: Bool
        var children: [Part]

        init(partID: String, mimeType: String, filename: String? = nil, size: Int? = nil,
             attachmentID: String? = nil, contentID: String? = nil, isInline: Bool = false,
             children: [Part] = []) {
            self.partID = partID
            self.mimeType = mimeType
            self.filename = filename
            self.size = size
            self.attachmentID = attachmentID
            self.contentID = contentID
            self.isInline = isInline
            self.children = children
        }
    }

    struct Attachment: Codable, Equatable, Sendable {
        var partID: String
        var name: String
        var mimeType: String
        var size: Int?
        var attachmentID: String?
        var contentID: String?
        var isInline: Bool
        var isInvite: Bool
        var contentSHA256: String?
        var isBodyImage: Bool?

        var isCalendarFile: Bool {
            mimeType == "text/calendar" || (name.lowercased().hasSuffix(".ics") &&
                ["application/ics", "application/octet-stream"].contains(mimeType))
        }

        init(partID: String, name: String, mimeType: String, size: Int? = nil,
             attachmentID: String? = nil, contentID: String? = nil, isInline: Bool = false,
             isInvite: Bool = false) {
            self.partID = partID
            self.name = name
            self.mimeType = mimeType
            self.size = size
            self.attachmentID = attachmentID
            self.contentID = contentID
            self.isInline = isInline
            self.isInvite = isInvite
        }
    }

    struct Invite: Codable, Equatable, Sendable {
        var partID: String
        var method: String?
        var uid: String?
        var proposedStart: Date? = nil
        var proposedEnd: Date? = nil
        var start: Date? = nil
        var end: Date? = nil
        var isAllDay: Bool? = nil
        var summary: String? = nil
        var comment: String? = nil
        var organizer: Party? = nil
        var attendees: [Party]? = nil
        var sequence: Int? = nil
        var stamp: String? = nil
        var recurrenceID: String? = nil
        var recurrence: [String]? = nil
        var location: String? = nil
        var notes: String? = nil
        var timeZone: String? = nil
        var startDay: String? = nil
        var endDay: String? = nil
        var timesUncertain: Bool? = nil
        var event: String? = nil
        var detailsVersion: Int? = nil

        static let currentDetailsVersion = 2

        struct Party: Codable, Equatable, Sendable {
            var address: String
            var name: String? = nil
            var status: String? = nil
            var role: String? = nil
        }

        var needsDetails: Bool {
            method?.uppercased() == "REQUEST" && (detailsVersion ?? 0) < Self.currentDetailsVersion
        }

        init(partID: String, method: String? = nil, uid: String? = nil,
             proposedStart: Date? = nil, proposedEnd: Date? = nil,
             start: Date? = nil, end: Date? = nil, isAllDay: Bool? = nil,
             summary: String? = nil, comment: String? = nil) {
            self.partID = partID
            self.method = method
            self.uid = uid
            self.proposedStart = proposedStart
            self.proposedEnd = proposedEnd
            self.start = start
            self.end = end
            self.isAllDay = isAllDay
            self.summary = summary
            self.comment = comment
        }
    }

    enum Cut: String, Codable, Sendable { case depth, parts }

    var root: Part
    var attachments: [Attachment]
    var htmlPartID: String?
    var plainPartID: String?
    var invite: Invite?
    var calendarInvitationChecked: Bool? = nil
    var cut: Cut?

    init(root: Part, attachments: [Attachment] = [], htmlPartID: String? = nil,
         plainPartID: String? = nil, invite: Invite? = nil, cut: Cut? = nil) {
        self.root = root
        self.attachments = attachments
        self.htmlPartID = htmlPartID
        self.plainPartID = plainPartID
        self.invite = invite
        self.cut = cut
    }
}

#endif

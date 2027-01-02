#if SWIFT_PACKAGE || BANANA_FEATURE_WHATSAPP
import Foundation

public struct WhatsAppChat: Codable, Identifiable, Equatable, Sendable {
    public let jid: String
    public let name: String
    public let kind: String
    public let last_message_ts: Date
    public let archived: Bool
    public var unread: Bool
    public var unread_count: Int? = nil
    public var id: String { jid }
    public var title: String { WhatsAppNames().title(self) }
    public static func nativeChatURL(jid: String) -> URL? {
        guard jid.hasSuffix("@s.whatsapp.net") else { return nil }
        let number = jid.dropLast("@s.whatsapp.net".count)
        guard (1...15).contains(number.count), number.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        return URL(string: "whatsapp://send?phone=" + number)
    }
}

enum WhatsAppInspectorContent {
    static func members(_ roster: [String], names: WhatsAppNames) -> [String] {
        Set(roster.map(names.key).filter(WhatsAppMention.isValidJID)).sorted { lhs, rhs in
            let order = names.person(lhs, suggested: "").localizedStandardCompare(names.person(rhs, suggested: ""))
            return order == .orderedSame ? lhs < rhs : order == .orderedAscending
        }
    }

    static func recentPhotos(_ messages: [WhatsAppText]) -> [WhatsAppText] {
        var seen = Set<String>()
        let ids = Set(messages.map(\.id))
        let photos = messages.reversed().filter { message in
            message.isPhoto && message.dualUploadParent.map { !ids.contains($0) } != false && seen.insert(message.id).inserted
        }
        return Array(photos.prefix(6))
    }
}

public struct WhatsAppPoll: Codable, Equatable, Sendable {
    public let question: String
    public let options: [String]
    public let limit: Int
    public let ballots: [String: [String]]
    public let incomplete: Bool

    public init(question: String, options: [String], limit: Int, ballots: [String: [String]], incomplete: Bool) {
        self.question = question
        self.options = options
        self.limit = limit
        self.ballots = ballots
        self.incomplete = incomplete
    }

    public func count(for option: String) -> Int { ballots.values.filter { $0.contains(option) }.count }

    public func selection(names: WhatsAppNames) -> Set<String> {
        guard let owner = names.linkedJID else { return [] }
        return Set(ballots.first { names.key($0.key) == names.key(owner) }?.value ?? [])
    }
}

public struct WhatsAppText: Codable, Identifiable, Equatable, Sendable {
    public let ChatJID: String
    public struct Location: Codable, Equatable, Sendable {
        public let latitude, longitude: Double
        public let name, address: String
        public let live: Bool

        public init(latitude: Double, longitude: Double, name: String, address: String, live: Bool) {
            self.latitude = latitude
            self.longitude = longitude
            self.name = name
            self.address = address
            self.live = live
        }
        public var mapsURL: URL? {
            guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
            var components = URLComponents(string: "https://maps.apple.com/")
            components?.queryItems = [URLQueryItem(name: "ll", value: String(latitude) + "," + String(longitude)),
                                      URLQueryItem(name: "q", value: name.isEmpty ? "Shared location" : name)]
            return components?.url
        }
    }
    public let BananaLocation: Location?
    public let BananaPollTarget: String?
    public let BananaPoll: WhatsAppPoll?
    public let BananaArchiveNotice: String?
    public let PayloadKind: String?

    var hasMissingPayload: Bool {
        !Revoked && !DeletedForMe && Text.isEmpty && MediaType.isEmpty && (MediaCaption ?? "").isEmpty &&
            (Filename ?? "").isEmpty && (ReactionToID ?? "").isEmpty && (DisplayText.isEmpty || DisplayText == "(message)")
    }

    static let unclassifiedKinds: Set<String> = ["", "empty", "messageContextInfo"]

    public var isUnclassifiedBlank: Bool {
        hasMissingPayload && BananaArchiveNotice == nil && BananaPoll == nil && BananaLocation == nil &&
            (Buttons ?? []).isEmpty && Self.unclassifiedKinds.contains(PayloadKind ?? "")
    }

    private var missingPayloadKind: String? {
        guard hasMissingPayload, let kind = PayloadKind, !Self.unclassifiedKinds.contains(kind) else { return nil }
        return kind
    }

    public var isProtocolOnly: Bool {
        if PayloadKind == "pollUpdateApplied" || isUnclassifiedBlank { return true }
        guard BananaArchiveNotice == nil, let kind = missingPayloadKind else { return false }
        return kind == "senderKeyDistributionMessage" || (kind.hasPrefix("protocolMessage:") && !Self.shownProtocolKinds.contains(kind))
    }

    static let shownProtocolKinds: Set<String> = ["protocolMessage:EPHEMERAL_SETTING"]

    public var BananaNotice: String? {
        if let BananaArchiveNotice { return BananaArchiveNotice }
        if PayloadKind == "viewOnce", !Revoked, !DeletedForMe { return "Open this view-once message in WhatsApp on your phone" }
        guard let kind = missingPayloadKind else { return nil }
        switch kind {
        case "stub:GROUP_PARTICIPANT_ADD": return "Group member added"
        case "stub:GROUP_PARTICIPANT_INVITE", "stub:GROUP_PARTICIPANT_ADD_REQUEST_JOIN", "stub:GROUP_PARTICIPANT_LINKED_GROUP_JOIN": return "A member joined the group"
        case "stub:GROUP_PARTICIPANT_CHANGE_NUMBER", "stub:INDIVIDUAL_CHANGE_NUMBER": return "Phone number changed"
        case "stub:E2E_ENCRYPTED", "stub:E2E_ENCRYPTED_NOW": return "Messages are end-to-end encrypted"
        case "stub:CHANGE_LIMIT_SHARING": return "Chat sharing settings changed"
        case "stub:COMMUNITY_LINK_SUB_GROUP", "stub:COMMUNITY_LINK_SIBLING_GROUP": return "Group linked to the community"
        case "stub:COMMUNITY_UNLINK_SUB_GROUP", "stub:COMMUNITY_UNLINK_SIBLING_GROUP": return "Group unlinked from the community"
        case "stub:COMMUNITY_PARTICIPANT_PROMOTE": return "Community admin added"
        case "stub:CAG_MASKED_THREAD_CREATED": return "Community chat created"
        case "stub:CONTACT_INFO": return "Contact information updated"
        case "desktopNotice": return "Chat settings updated"
        case "desktopAlbum": return "Photo album"
        case "desktopCall": return "WhatsApp call"
        case "desktopPoll": return "Poll"
        case "desktopContact": return "Shared contact"
        case "desktopLocation": return "Shared location"
        case "desktopUnavailable": return "View in WhatsApp"
        case "messageHistoryNotice": return "Chat history update"
        case "stub:CHANGE_USERNAME": return "Username changed"
        case "stub:PINNED_MESSAGE_IN_CHAT": return "Message pinned"
        case "stub:GROUP_PARTICIPANT_REMOVE": return "Group member removed"
        case "stub:GROUP_PARTICIPANT_LEAVE": return "A member left the group"
        case "stub:GROUP_CREATE": return "Group created"
        case _ where kind.hasPrefix("stub:GROUP_"): return "Group update"
        case "stub:REVOKE": return "Message deleted"
        case "stub:CIPHERTEXT": return "Message could not be decrypted"
        case "scheduledCallCreationMessage": return "Scheduled WhatsApp call"
        case "scheduledCallEditMessage": return "Scheduled call updated"
        case "keepInChatMessage": return "Disappearing message retention updated"
        case "statusMentionMessage": return "Mentioned in a WhatsApp status"
        case "requestPhoneNumberMessage": return "Phone number requested"
        case "stickerPackMessage": return "Shared sticker pack"
        case "pollResultSnapshotMessage": return "Poll results"
        case "orderMessage": return "Shared order"
        case "invoiceMessage": return "Shared invoice"
        case "encEventResponseMessage": return "Event response received"
        case "newsletterAdminInviteMessage": return "Channel admin invitation"
        case "protocolMessage:EPHEMERAL_SETTING": return "Disappearing-message timer changed"
        default: return "Unsupported WhatsApp message"
        }
    }
    public let BananaMediaFile: String?
    public let MsgID: String
    public struct ButtonChoice: Codable, Equatable, Sendable {
        public let type, display_text: String
        public let id: String?

        public init(type: String, display_text: String, id: String?) {
            self.type = type
            self.display_text = display_text
            self.id = id
        }
    }
    public let Buttons: [ButtonChoice]?
    public let ReadBy, DeliveredTo: Int?
    public let Edited, IsForwarded: Bool?
    public let MimeType: String?
    public var canInteract: Bool { !Revoked && !DeletedForMe && PayloadKind != "viewOnce" && BananaNotice == nil }
    public var canOpenAttachment: Bool {
        canInteract &&
            ["document","audio","video","gif"].contains(MediaType)
    }
    public struct MediaDisplay: Equatable, Sendable {
        public let title: String
        public let symbol: String

        public init(title: String, symbol: String) {
            self.title = title
            self.symbol = symbol
        }
    }

    public var mediaDisplay: MediaDisplay {
        let trimmedFilename = Filename?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let mime = (MimeType ?? "").lowercased()
        switch MediaType.lowercased() {
        case "image":
            return MediaDisplay(title: trimmedFilename.isEmpty ? "Photo" : trimmedFilename, symbol: "photo")
        case "sticker":
            return MediaDisplay(title: "Sticker", symbol: "face.smiling")
        case "video":
            return MediaDisplay(title: trimmedFilename.isEmpty ? "Video" : trimmedFilename, symbol: "play.circle.fill")
        case "gif":
            return MediaDisplay(title: "GIF", symbol: "play.circle.fill")
        case "audio":
            if mime.contains("ogg") || mime.contains("opus") {
                return MediaDisplay(title: "Voice message", symbol: "waveform")
            }
            return MediaDisplay(title: trimmedFilename.isEmpty ? "Audio" : trimmedFilename, symbol: "play.circle.fill")
        case "document":
            return MediaDisplay(title: trimmedFilename.isEmpty ? "Document" : trimmedFilename, symbol: "doc")
        default:
            let fallback = trimmedFilename.isEmpty ? (MediaType.isEmpty ? "Attachment" : MediaType.capitalized) : trimmedFilename
            return MediaDisplay(title: fallback, symbol: "paperclip")
        }
    }

    public var isInboundReadBoundary: Bool {
        let trimmedDisplay = DisplayText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSubstantiveContent = (!trimmedDisplay.isEmpty && trimmedDisplay != "(message)")
            || !Text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !MediaType.isEmpty
            || !(MediaCaption?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || !(Filename?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || BananaPoll != nil
            || BananaLocation != nil
        return !FromMe && !Revoked && !DeletedForMe && !isProtocolOnly && !id.isEmpty &&
            (ReactionToID ?? "").isEmpty && (ReactionEmoji ?? "").isEmpty && hasSubstantiveContent
    }

    public var countsAsUnread: Bool { isInboundReadBoundary && BananaNotice == nil && albumPhotoCount == nil }

    public var receiptLabel: String? {
        guard FromMe, !Revoked, !DeletedForMe else { return nil }
        if let read = ReadBy, read > 0 { return ChatJID.hasSuffix("@g.us") ? "Read by " + String(read) : "Read" }
        if let delivered = DeliveredTo, delivered > 0 { return ChatJID.hasSuffix("@g.us") ? "Delivered to " + String(delivered) : "Delivered" }
        return nil
    }
    public let SenderName: String
    public let SenderJID: String
    public let Timestamp: Date?
    public let ChatName: String?
    public let quoted_msg_id: String?
    public let quoted_sender_jid: String?
    public fileprivate(set) var MediaCaption: String?
    public let Filename: String?
    public let ReactionToID: String?
    public let ReactionEmoji: String?
    public fileprivate(set) var FromMe: Bool
    public fileprivate(set) var DisplayText: String
    public fileprivate(set) var Text: String
    public let MediaType: String
    public let Revoked: Bool
    public let DeletedForMe: Bool
    public fileprivate(set) var mentions: [WhatsAppMention]?

    public init(
        ChatJID: String,
        MsgID: String,
        SenderName: String,
        SenderJID: String,
        Timestamp: Date?,
        ChatName: String?,
        quoted_msg_id: String?,
        quoted_sender_jid: String?,
        MediaCaption: String?,
        Filename: String?,
        ReactionToID: String?,
        ReactionEmoji: String?,
        FromMe: Bool,
        DisplayText: String,
        Text: String,
        MediaType: String,
        Revoked: Bool,
        DeletedForMe: Bool,
        BananaLocation: Location?,
        BananaPollTarget: String?,
        BananaPoll: WhatsAppPoll?,
        BananaArchiveNotice: String?,
        PayloadKind: String?,
        BananaMediaFile: String?,
        Buttons: [ButtonChoice]?,
        ReadBy: Int?,
        DeliveredTo: Int?,
        Edited: Bool?,
        IsForwarded: Bool?,
        mentions: [WhatsAppMention]?,
        MimeType: String? = nil
    ) {
        self.ChatJID = ChatJID
        self.MsgID = MsgID
        self.SenderName = SenderName
        self.SenderJID = SenderJID
        self.Timestamp = Timestamp
        self.ChatName = ChatName
        self.quoted_msg_id = quoted_msg_id
        self.quoted_sender_jid = quoted_sender_jid
        self.MediaCaption = MediaCaption
        self.Filename = Filename
        self.ReactionToID = ReactionToID
        self.ReactionEmoji = ReactionEmoji
        self.FromMe = FromMe
        self.DisplayText = DisplayText
        self.Text = Text
        self.MediaType = MediaType
        self.Revoked = Revoked
        self.DeletedForMe = DeletedForMe
        self.BananaLocation = BananaLocation
        self.BananaPollTarget = BananaPollTarget
        self.BananaPoll = BananaPoll
        self.BananaArchiveNotice = BananaArchiveNotice
        self.PayloadKind = PayloadKind
        self.BananaMediaFile = BananaMediaFile
        self.Buttons = Buttons
        self.ReadBy = ReadBy
        self.DeliveredTo = DeliveredTo
        self.Edited = Edited
        self.IsForwarded = IsForwarded
        self.mentions = mentions
        self.MimeType = MimeType
    }
    public var id: String { MsgID }
    fileprivate var embeddedReply: (quote: Substring, response: Substring)? {
        guard let quoted_msg_id, !quoted_msg_id.isEmpty, DisplayText.hasPrefix("> ") else { return nil }
        let display = DisplayText.dropFirst(2)
        let raw = Text.trimmingCharacters(in: .whitespacesAndNewlines)
        if MediaType.isEmpty, !raw.isEmpty, display.hasSuffix("\n" + raw) {
            return (display.dropLast(raw.count + 1), raw[...])
        }
        guard let boundary = display.lastIndex(of: "\n") else { return nil }
        return (display[..<boundary], display[display.index(after: boundary)...])
    }

    public var albumPhotoCount: Int? {
        guard !Revoked, !DeletedForMe, MediaType.isEmpty, Text.hasPrefix("[Album: "), Text.hasSuffix(" images]"),
              let count = Int(Text.dropFirst(8).dropLast(8)), count > 0,
              Text == "[Album: \(count) images]", DisplayText == Text else { return nil }
        return count
    }

    public var albumTitle: String? {
        albumPhotoCount.map { $0 == 1 ? "1 photo" : "\($0) photos" }
    }

    public var isPhoto: Bool { MediaType == "image" && canInteract }
    public var isSticker: Bool { MediaType == "sticker" && canInteract }

    public var content: String? {
        if Revoked { return "Message deleted" }
        if let BananaNotice { return BananaNotice }
        if let poll = BananaPoll { return "Poll: " + poll.question }
        if isSticker { return "Sticker" }
        if let albumTitle { return albumTitle }
        let display = embeddedReply.map { String($0.response) } ?? DisplayText
        if let caption = MediaCaption, !caption.isEmpty { return caption }
        if !display.isEmpty && display != "(message)" { return display }
        if !Text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return Text }
        if let filename = Filename, !filename.isEmpty { return filename }
        return MediaType.isEmpty ? nil : MediaType.capitalized
    }

    fileprivate func resolvingMentions(_ names: WhatsAppNames) -> Self {
        var row = self
        guard [Text, DisplayText, MediaCaption ?? ""].contains(where: { $0.contains("@") }) else { return row }
        let body = content ?? ""
        let resolved = names.mentionText(body)
        row.mentions = resolved.mentions
        row.Text = Text == body ? resolved.text : names.resolvingMentions(in: Text)
        row.DisplayText = DisplayText == Text ? row.Text : names.resolvingMentions(in: DisplayText)
        row.MediaCaption = MediaCaption.map { $0 == body ? resolved.text : names.resolvingMentions(in: $0) }
        return row
    }

    public var body: String { content ?? "Message content missing from Banana’s history" }

    public var dualUploadParent: String? {
        guard let kind = PayloadKind, kind.hasPrefix("dualUpload:") else { return nil }
        let parent = String(kind.dropFirst("dualUpload:".count))
        return parent.isEmpty ? nil : parent
    }

    public var listText: String? {
        guard !DeletedForMe, !isProtocolOnly, BananaNotice == nil, (ReactionToID ?? "").isEmpty else { return nil }
        if Revoked || BananaPoll != nil || isSticker || albumPhotoCount != nil { return content }
        if let caption = MediaCaption, !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return caption }
        if let location = BananaLocation { return location.live ? "Live location" : location.name.isEmpty ? "Location" : location.name }
        if let label = mediaLabel { return label }
        return content
    }

    private var mediaLabel: String? {
        switch MediaType {
        case "": return nil
        case "image": return "Photo"
        case "video": return "Video"
        case "gif": return "GIF"
        case "audio": return (MimeType ?? "").contains("ogg") || (MimeType ?? "").contains("opus") ? "Voice message" : "Audio"
        case "document": return (Filename ?? "").isEmpty ? "Document" : Filename
        case "location": return "Location"
        case "live_location": return "Live location"
        case "contact": return "Contact"
        default: return MediaType.capitalized
        }
    }
}

public struct WhatsAppChatPreview: Codable, Equatable, Sendable {
    public let text: String
    public let date: Date?

    public init(text: String, date: Date?) {
        self.text = text
        self.date = date
    }

    public static func latest(_ stored: WhatsAppChatPreview?, pending: [WhatsAppPendingMessage]) -> WhatsAppChatPreview? {
        guard let item = pending.filter({ $0.status != .failed && !$0.previewText.isEmpty }).max(by: { $0.createdAt < $1.createdAt }),
              stored?.date.map({ $0 < item.createdAt }) ?? true else { return stored }
        return WhatsAppChatPreview(text: "You: " + item.previewText, date: item.createdAt)
    }
}

public struct WhatsAppPreviewBook: Equatable, Sendable {
    public static let historyReadsPerRefresh = 50
    public static let historyReadConcurrency = 4
    public static let historyBatchSize = 4

    private struct Entry: Equatable, Sendable {
        let stamp: Date
        let preview: WhatsAppChatPreview?
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }

    public func preview(for chat: WhatsAppChat, names: WhatsAppNames) -> WhatsAppChatPreview? {
        entries[names.key(chat.jid)]?.preview
    }

    public func previews(_ chats: [WhatsAppChat], names: WhatsAppNames) -> [String: WhatsAppChatPreview] {
        var result: [String: WhatsAppChatPreview] = [:]
        for chat in chats {
            let key = names.key(chat.jid)
            if let preview = entries[key]?.preview { result[key] = preview }
        }
        return result
    }

    public func unresolved(_ chats: [WhatsAppChat], names: WhatsAppNames) -> [WhatsAppChat] {
        var seen = Set<String>()
        return chats.filter { chat in
            let key = names.key(chat.jid)
            guard seen.insert(key).inserted else { return false }
            return entries[key].map { $0.stamp < chat.last_message_ts } ?? true
        }
    }

    public mutating func absorb(recent records: [WhatsAppText], complete: Bool, chats: [WhatsAppChat], names: WhatsAppNames) {
        let found = WhatsAppInbox.previews(records, names: names)
        for chat in chats {
            let key = names.key(chat.jid)
            if let preview = found[key] {
                entries[key] = Entry(stamp: max(chat.last_message_ts, preview.date ?? .distantPast), preview: preview)
            } else if complete {
                entries[key] = Entry(stamp: chat.last_message_ts, preview: nil)
            }
        }
    }

    public mutating func absorb(history records: [WhatsAppText], for chat: WhatsAppChat, names: WhatsAppNames) {
        let key = names.key(chat.jid)
        let preview = WhatsAppInbox.previews(records, names: names)[key]
        let stamp = max(chat.last_message_ts, preview?.date ?? .distantPast)
        if let held = entries[key], held.stamp > stamp { return }
        entries[key] = Entry(stamp: stamp, preview: preview)
    }

    public mutating func absorb(_ histories: [ChatHistory], names: WhatsAppNames) {
        for history in histories { absorb(history: history.records, for: history.chat, names: names) }
    }

    public struct ChatHistory: Sendable {
        public let chat: WhatsAppChat
        public let records: [WhatsAppText]

        public init(chat: WhatsAppChat, records: [WhatsAppText]) {
            self.chat = chat
            self.records = records
        }
    }

    public func histories(
        _ chats: [WhatsAppChat],
        names: WhatsAppNames,
        limit: Int = historyReadsPerRefresh,
        concurrency: Int = historyReadConcurrency,
        read: @escaping @Sendable (WhatsAppChat) async throws -> [WhatsAppText]
    ) async -> [ChatHistory] {
        var found: [(Int, ChatHistory)] = []
        await readHistories(chats, names: names, limit: limit, concurrency: concurrency, read: read) { index, history in
            found.append((index, history))
        }
        return found.sorted { $0.0 < $1.0 }.map { $0.1 }
    }

    public func histories(
        _ chats: [WhatsAppChat],
        names: WhatsAppNames,
        limit: Int = historyReadsPerRefresh,
        concurrency: Int = historyReadConcurrency,
        batchSize: Int = historyBatchSize,
        read: @escaping @Sendable (WhatsAppChat) async throws -> [WhatsAppText],
        onBatch: @Sendable ([ChatHistory]) async -> Void
    ) async {
        let flushSize = max(1, batchSize)
        var batch: [ChatHistory] = []
        await readHistories(chats, names: names, limit: limit, concurrency: concurrency, read: read) { _, history in
            batch.append(history)
            if batch.count == flushSize {
                await onBatch(batch)
                batch.removeAll(keepingCapacity: true)
            }
        }
        if !batch.isEmpty, !Task.isCancelled { await onBatch(batch) }
    }

    private func readHistories(
        _ chats: [WhatsAppChat],
        names: WhatsAppNames,
        limit: Int,
        concurrency: Int,
        read: @escaping @Sendable (WhatsAppChat) async throws -> [WhatsAppText],
        receive: (Int, ChatHistory) async -> Void
    ) async {
        let pending = Array(unresolved(chats, names: names).prefix(max(0, limit)))
        guard !pending.isEmpty else { return }
        let workers = max(1, min(concurrency, pending.count))
        await withTaskGroup(of: (Int, ChatHistory)?.self) { group in
            var next = 0
            var active = 0
            while !Task.isCancelled {
                while next < pending.count, active < workers, !Task.isCancelled {
                    let index = next
                    next += 1
                    active += 1
                    group.addTask {
                        guard !Task.isCancelled, let records = try? await read(pending[index]) else { return nil }
                        return (index, ChatHistory(chat: pending[index], records: records))
                    }
                }
                guard let result = await group.next() else { break }
                active -= 1
                if let (index, history) = result, !Task.isCancelled { await receive(index, history) }
            }
        }
    }
}

public enum WhatsAppInbox {
    private struct Result<T: Decodable>: Decodable { let success: Bool; let data: T? }
    private struct History: Decodable {
        struct Page: Decodable { let next_cursor: String? }
        let messages: [WhatsAppText]?
        let page: Page?
    }
    private struct Receipt: Decodable { let sent: Bool; let to: String; let id: String; let target, reaction: String? }
    public enum Failure: Error { case invalidResponse }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let result = try decoder.decode(Result<T>.self, from: data)
        guard result.success else { throw Failure.invalidResponse }
        return result.data
    }

    public static func chats(_ data: Data, includingArchived: Bool = false) throws -> [WhatsAppChat] {
        try chatPage(data, limit: .max, includingArchived: includingArchived).chats
    }

    public static func chatPage(_ data: Data, limit: Int, includingArchived: Bool = false) throws -> (chats: [WhatsAppChat], hasMore: Bool) {
        let rows = try decode([WhatsAppChat].self, data) ?? []
        let visible = rows.prefix(max(0, limit)).filter { (includingArchived || !$0.archived) && ["dm", "group"].contains($0.kind) }
        return (visible, rows.count > limit)
    }

    static func refreshChatPage(requested: Int, limit: Int, previous: [WhatsAppChat]?, hasMore: Bool,
                                fetch: (Int) async throws -> Data) async throws -> (chats: [WhatsAppChat], hasMore: Bool) {
        if limit < requested, let previous, previous.count > limit {
            let leading = try chatPage(await fetch(limit + 1), limit: limit)
            guard leading.hasMore else { return leading }
            if leading.chats.count == limit && previous.starts(with: leading.chats) { return (previous, hasMore) }
            try Task.checkCancellation()
        }
        return try chatPage(await fetch(requested + 1), limit: requested)
    }

    struct ContactRefresh: Sendable {
        let owner: String
        let identities: Set<String>
        let checkedAt: ContinuousClock.Instant
        var expandedAt: ContinuousClock.Instant?

        func covers(owner: String, identities: Set<String>, at now: ContinuousClock.Instant) -> Bool {
            self.owner == owner && identities.isSubset(of: self.identities) && checkedAt.duration(to: now) < .seconds(60)
        }

        func pollLimit(owner: String, requested: Int, limit: Int, at now: ContinuousClock.Instant) -> Int {
            guard self.owner == owner, let expandedAt, expandedAt.duration(to: now) < .seconds(60) else { return requested }
            return min(requested, limit)
        }
    }

    public static func cursor(_ data: Data) throws -> String? {
        try decode(History.self, data)?.page?.next_cursor
    }

    public static func previews(_ data: Data, names: WhatsAppNames = .init()) throws -> [String: WhatsAppChatPreview] {
        previews(try records(data), names: names)
    }

    public static func previews(_ records: [WhatsAppText], names: WhatsAppNames) -> [String: WhatsAppChatPreview] {
        var result: [String: WhatsAppChatPreview] = [:]
        let byID = Dictionary(records.map { (names.key($0.ChatJID) + " " + $0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var settledReactions = Set<String>()
        for message in records where !message.DeletedForMe && !message.isProtocolOnly {
            let chat = names.key(message.ChatJID)
            guard result[chat] == nil else { continue }
            if let parent = message.dualUploadParent, byID[chat + " " + parent] != nil { continue }
            let direct = message.ChatJID.hasSuffix("@lid") || message.ChatJID.hasSuffix("@s.whatsapp.net")
            let outgoing = names.isOutgoing(message)
            let suggestion = WhatsAppNames.human(message.SenderName) ?? (direct ? message.ChatName : nil) ?? ""
            let sender = outgoing ? "You" : names.person(direct ? message.ChatJID : message.SenderJID, suggested: suggestion)
            if let target = message.ReactionToID, !target.isEmpty {
                guard !message.Revoked else { continue }
                let actor = outgoing ? WhatsAppReactionSummary.mine : names.key(message.SenderJID)
                guard settledReactions.insert(chat + " " + target + " " + actor).inserted,
                      let emoji = message.ReactionEmoji, !emoji.isEmpty else { continue }
                let original = byID[chat + " " + target]
                let excerpt = original?.resolvingMentions(names).listText.map { "“" + $0 + "”" } ?? "a message"
                if outgoing {
                    result[chat] = WhatsAppChatPreview(text: "You reacted \(emoji) to \(excerpt)", date: message.Timestamp)
                } else if let original, names.isOutgoing(original) {
                    let text = direct ? "Reacted \(emoji) to \(excerpt)" : "\(sender) reacted \(emoji) to \(excerpt)"
                    result[chat] = WhatsAppChatPreview(text: text, date: message.Timestamp)
                }
            } else if let text = message.resolvingMentions(names).listText {
                result[chat] = WhatsAppChatPreview(text: direct && !outgoing ? text : sender + ": " + text, date: message.Timestamp)
            }
        }
        return result
    }

    public static func messages(_ data: Data, in jid: String, names: WhatsAppNames = .init()) throws -> [WhatsAppText] {
        guard let page = try decode(History.self, data) else { throw Failure.invalidResponse }
        return (page.messages ?? []).reversed().filter {
            ($0.ChatJID == jid || names.key($0.ChatJID) == names.key(jid)) && !$0.DeletedForMe && !$0.isProtocolOnly
        }
    }

    public static func records(_ data: Data) throws -> [WhatsAppText] { try decode(History.self, data)?.messages ?? [] }

    public static func identities(_ rows: [WhatsAppText]) -> Set<String> {
        var ids = Set(rows.flatMap { [$0.ChatJID, $0.SenderJID, $0.quoted_sender_jid ?? ""] }.filter { $0.hasSuffix("@lid") || $0.hasSuffix("@s.whatsapp.net") }.map(WhatsAppNames.userIdentity))
        for row in rows where !row.DeletedForMe && !row.Revoked {
            for field in Set([row.Text, row.DisplayText, row.MediaCaption ?? ""]) {
                for (_, digits) in WhatsAppNames.mentions(in: field) {
                    ids.insert(digits + "@lid")
                    ids.insert(digits + "@s.whatsapp.net")
                }
            }
        }
        return ids
    }

    public struct Quote: Equatable, Sendable {
        public let messageID: String
        public let author: String?
        public let excerpt: String
        public var mentions: [WhatsAppMention] = []

        public init(messageID: String = "", author: String?, excerpt: String, mentions: [WhatsAppMention] = []) {
            self.messageID = messageID
            self.author = author
            self.excerpt = excerpt
            self.mentions = mentions
        }
    }

    public struct Timeline: Sendable {
        public var quotes: [String: Quote] = [:]
        public var messages: [WhatsAppText] = []
        public var reactions: [String: [String: String]] = [:]
        public var cursor: String?
    }

    struct HistoryReader: Sendable {
        private struct Cache: Sendable {
            let data: Data
            let names: WhatsAppNames
            let time: ContinuousClock.Instant
            let repair: WhatsAppHistoryRepair.Fingerprint?
            let timeline: Timeline
        }

        let owner: String
        let chat: String
        let limit: Int
        let anchor: String?
        private var last: Cache?

        var cachedTimeline: Timeline? { last?.timeline }

        init(owner: String, chat: String, limit: Int, anchor: String?) {
            self.owner = owner
            self.chat = chat
            self.limit = limit
            self.anchor = anchor
        }

        mutating func update(_ data: Data, names: WhatsAppNames, repair: WhatsAppHistoryRepair,
                             at now: ContinuousClock.Instant = .now,
                             resolve: (inout WhatsAppNames, Set<String>) throws -> Bool) throws -> Timeline? {
            if let last, last.time.duration(to: now) < .seconds(60), last.names == names, last.data == data {
                if let stored = last.repair {
                    if repair.fingerprint() == stored { return nil }
                } else {
                    return nil
                }
            }
            last = nil
            guard let page = try decode(History.self, data) else { throw Failure.invalidResponse }
            let rows = page.messages ?? []
            var directory = names
            let resolved = try resolve(&directory, identities(rows))
            directory.rememberSenders(rows, history: true)
            let needsRepair = rows.contains(where: WhatsAppHistoryRepair.needsLookup)
            let result: Timeline
            let fingerprint: WhatsAppHistoryRepair.Fingerprint?
            if needsRepair {
                fingerprint = repair.fingerprint()
                let classified = repair.applying(to: data, owner: names.linkedJID)
                result = try timeline(repair.withMessageDetails(classified, names: directory), in: chat, names: directory)
            } else {
                fingerprint = nil
                result = timeline(records: rows, cursor: page.page?.next_cursor, in: chat, names: directory)
            }
            if resolved, data.count <= 1_048_576, !needsRepair || fingerprint != nil {
                last = Cache(data: data, names: names, time: now, repair: fingerprint, timeline: result)
            }
            return result
        }
    }

    struct ReadBoundary: Sendable {
        private var acknowledged: String?
        private var sending: String?
        private var retry: (id: String, after: ContinuousClock.Instant)?

        mutating func begin(_ id: String, at now: ContinuousClock.Instant = .now) -> Bool {
            guard sending == nil, id != acknowledged else { return false }
            if let retry, id == retry.id, now < retry.after { return false }
            sending = id
            return true
        }

        mutating func finish(_ id: String, accepted: Bool, at now: ContinuousClock.Instant = .now) {
            guard sending == id else { return }
            sending = nil
            if accepted { acknowledged = id; retry = nil }
            else { retry = (id, now + .seconds(15)) }
        }
    }

    struct ReadingHold: Equatable, Sendable {
        enum Target: Equatable, Sendable { case latest, message(String), top(String), unread(String) }
        private(set) var target: Target?
        private var unreadOffered: Bool

        init(anchor: String?) {
            target = anchor.map(Target.message) ?? .latest
            unreadOffered = anchor != nil
        }

        mutating func show(anchor: String?) {
            target = anchor.map(Target.message) ?? .latest
            unreadOffered = true
        }

        mutating func showUnread(_ band: UnreadBand?) {
            guard !unreadOffered, let band else { return }
            unreadOffered = true
            if target == .latest { target = .unread(band.item) }
        }

        mutating func keepAtTop(_ id: String?) {
            if let id { target = .top(id) }
        }

        mutating func userMoved() { target = nil }

        mutating func userStopped(atLatest: Bool) {
            if target == nil && atLatest { target = .latest }
        }
    }

    struct UnreadBand: Equatable, Sendable {
        let item: String
        let count: Int
        var label: String { count == 1 ? "1 unread message" : "\(count) unread messages" }
        static let identifier = "whatsapp.unread"
        static let contextAbove = 0.15

        static func runFits(bandTop: Double, contentHeight: Double, visibleHeight: Double) -> Bool {
            visibleHeight > 0 && contentHeight - bandTop <= visibleHeight + 1
        }
    }

    struct UnreadDivider: Equatable, Sendable {
        enum Step: Equatable, Sendable { case done, earlier }
        static let longestPage = 250

        let run: Int
        let through: Date?
        private(set) var band: UnreadBand?
        private(set) var settled = false

        init?(chat: WhatsAppChat, shownRead: Bool?) {
            switch shownRead {
            case true?: return nil
            case false?: run = max(chat.unread_count ?? 0, 1)
            case nil:
                guard chat.unread, let count = chat.unread_count else { return nil }
                run = max(count, 1)
            }
            through = chat.last_message_ts.timeIntervalSince1970 > 0 ? chat.last_message_ts : nil
        }

        static func grown(_ limit: Int) -> Int { min(longestPage, max(limit, 1) * 2) }

        mutating func place(in items: [ChatItem], hasEarlier: Bool, canGrow: Bool) -> Step {
            guard !settled else { return .done }
            let rows = items.enumerated().flatMap { index, item in item.allMessages.map { (item: index, message: $0) } }
            var remaining = run
            var start: Int?
            for position in rows.indices.reversed() where rows[position].message.isInboundReadBoundary && within(rows[position].message) {
                remaining -= 1
                if remaining == 0 { start = position; break }
            }
            if start == nil && hasEarlier && canGrow { return .earlier }
            settled = true
            let unread = rows[(start ?? rows.startIndex)...].filter(\.message.countsAsUnread)
            guard let first = unread.first else { return .done }
            band = UnreadBand(item: items[first.item].id, count: unread.count + (start == nil && hasEarlier ? remaining : 0))
            return .done
        }

        private func within(_ message: WhatsAppText) -> Bool {
            guard let through, let time = message.Timestamp else { return true }
            return time <= through
        }
    }

    public struct ChatItem: Identifiable, Equatable, Sendable {
        public let message: WhatsAppText
        public var photos: [WhatsAppText] = []
        public var startsSenderRun = true
        public var endsSenderRun = true
        public var startsDay = false
        public var id: String { message.id }

        public var allMessages: [WhatsAppText] {
            guard !photos.isEmpty else { return [message] }
            if photos.first?.id == message.id { return photos }
            return [message] + photos
        }

        public func contains(messageID: String) -> Bool {
            id == messageID || photos.contains { $0.id == messageID }
        }
    }

    public static func chatItems(_ messages: [WhatsAppText], names: WhatsAppNames) -> [ChatItem] {
        var items: [ChatItem] = []
        var latestPollUpdate = [String: String]()
        for message in messages {
            if let target = message.BananaPollTarget { latestPollUpdate[target] = message.id }
        }
        let shown = Set(messages.map { names.key($0.ChatJID) + " " + $0.id })
        let visible = messages.filter { message in
            if let target = message.BananaPollTarget, latestPollUpdate[target] != message.id { return false }
            if let parent = message.dualUploadParent, shown.contains(names.key(message.ChatJID) + " " + parent) { return false }
            return true
        }
        var index = visible.startIndex
        while index < visible.endIndex {
            let message = visible[index]
            index += 1
            var item = ChatItem(message: message)
            if let count = message.albumPhotoCount {
                while index < visible.endIndex && item.photos.count < count {
                    let photo = visible[index]
                    guard photo.isPhoto, photo.ChatJID == message.ChatJID, photo.FromMe == message.FromMe,
                          names.key(photo.SenderJID) == names.key(message.SenderJID) else { break }
                    if let start = message.Timestamp, let sent = photo.Timestamp,
                       !(-5.0...60.0).contains(sent.timeIntervalSince(start)) { break }
                    item.photos.append(photo)
                    index += 1
                }
            } else if message.isPhoto, (message.quoted_msg_id ?? "").isEmpty {
                var burst: [WhatsAppText] = []
                while index < visible.endIndex {
                    let photo = visible[index]
                    let caption = photo.MediaCaption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard photo.isPhoto, (photo.quoted_msg_id ?? "").isEmpty, caption.isEmpty,
                          photo.ChatJID == message.ChatJID, photo.FromMe == message.FromMe,
                          names.key(photo.SenderJID) == names.key(message.SenderJID) else { break }
                    if let previousTime = (burst.last ?? message).Timestamp, let sent = photo.Timestamp,
                       !(-5.0...60.0).contains(sent.timeIntervalSince(previousTime)) { break }
                    burst.append(photo)
                    index += 1
                }
                if !burst.isEmpty {
                    item.photos = [message] + burst
                }
            }
            if let date = message.Timestamp {
                item.startsDay = items.last?.message.Timestamp.map { !Calendar.current.isDate($0, inSameDayAs: date) } ?? true
            }
            if let previous = items.last?.allMessages.last, message.BananaNotice == nil, previous.BananaNotice == nil,
               !message.SenderJID.isEmpty, names.key(previous.SenderJID) == names.key(message.SenderJID),
               previous.ChatJID == message.ChatJID, previous.FromMe == message.FromMe,
               let start = previous.Timestamp, let end = message.Timestamp,
               (0..<300).contains(end.timeIntervalSince(start)), Calendar.current.isDate(start, inSameDayAs: end) {
                items[items.count - 1].endsSenderRun = false
                item.startsSenderRun = false
            }
            items.append(item)
        }
        return items
    }

    public static func timeline(_ data: Data, in chat: String, names: WhatsAppNames,
                                newer: [String: [String: String]] = [:]) throws -> Timeline {
        guard let history = try decode(History.self, data) else { throw Failure.invalidResponse }
        return timeline(records: history.messages ?? [], cursor: history.page?.next_cursor, in: chat, names: names, newer: newer)
    }

    public static func timeline(records: [WhatsAppText], cursor: String?, in chat: String, names: WhatsAppNames,
                                newer: [String: [String: String]] = [:]) -> Timeline {
        var result = Timeline(reactions: newer, cursor: cursor)
        var seen = Set<String>()
        let rows = records.compactMap { record -> WhatsAppText? in
            guard names.key(record.ChatJID) == names.key(chat), seen.insert(record.id).inserted else { return nil }
            var row = record
            row.FromMe = names.isOutgoing(row)
            return row
        }
        let originals = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for row in rows where !row.DeletedForMe && !row.isProtocolOnly {
            if let target = row.ReactionToID, !target.isEmpty {
                let actor = row.FromMe ? "me" : names.key(row.SenderJID)
                if !row.Revoked && !actor.isEmpty && result.reactions[target]?[actor] == nil {
                    result.reactions[target, default: [:]][actor] = row.ReactionEmoji ?? ""
                }
            } else {
                result.messages.append(row.resolvingMentions(names))
                if !row.Revoked, let id = row.quoted_msg_id, !id.isEmpty {
                    let original = originals[id]
                    let sender = original?.SenderJID ?? row.quoted_sender_jid ?? ""
                    let author: String?
                    if original?.FromMe == true || (!sender.isEmpty && names.key(sender) == names.linkedJID) { author = "You" }
                    else if !sender.isEmpty || !(original?.SenderName ?? "").isEmpty {
                        author = names.person(sender, suggested: original?.SenderName ?? "")
                    } else { author = nil }
                    let snapshot = row.embeddedReply.map { String($0.quote) }
                    let excerpt: String
                    if original?.DeletedForMe == true || original?.Revoked == true { excerpt = "Message deleted" }
                    else if let original, let notice = original.BananaNotice { excerpt = notice }
                    else if let snapshot, !snapshot.isEmpty, snapshot != "message", snapshot != "(message)" { excerpt = snapshot }
                    else { excerpt = original?.content ?? "Original message unavailable" }
                    let resolved = names.mentionText(excerpt)
                    result.quotes[row.id] = Quote(messageID: id, author: author, excerpt: resolved.text, mentions: resolved.mentions)
                }
            }
        }
        result.messages.reverse()
        return result
    }

    public static func merged(archive: Timeline?, live: Timeline?, complete: Bool) -> Timeline {
        func chronological(_ rows: [WhatsAppText]) -> [WhatsAppText] {
            rows.enumerated().sorted { left, right in
                let earlier = left.element.Timestamp ?? .distantPast
                let later = right.element.Timestamp ?? .distantPast
                return earlier != later ? earlier < later : left.offset < right.offset
            }.map(\.element)
        }
        guard let archive, !archive.messages.isEmpty else {
            var result = live ?? Timeline()
            result.messages = chronological(result.messages)
            return result
        }
        guard let live, !live.messages.isEmpty else { return archive }
        let known = Set(archive.messages.map(\.id))
        if live.cursor != nil, !live.messages.contains(where: { known.contains($0.id) }),
           let oldest = live.messages.compactMap(\.Timestamp).min(),
           let newest = archive.messages.compactMap(\.Timestamp).max(), newest < oldest {
            var result = live
            result.messages = chronological(live.messages)
            return result
        }
        let fresh = Dictionary(live.messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = archive.messages.map { fresh[$0.id] ?? $0 } + live.messages.filter { !known.contains($0.id) }
        var result = Timeline(quotes: archive.quotes.merging(live.quotes) { _, current in current },
                              messages: chronological(rows), reactions: archive.reactions,
                              cursor: archive.cursor ?? (complete ? nil : live.cursor))
        for (target, actors) in live.reactions {
            result.reactions[target, default: [:]].merge(actors) { _, current in current }
        }
        return result
    }

    public static func isReactionEmoji(_ value: String) -> Bool {
        value.count == 1 && value.unicodeScalars.contains { $0.properties.isEmoji && ($0.value > 127 || value.unicodeScalars.contains("\u{20E3}")) }
    }

    public static func acceptedVote(_ data: Data, in chat: String, target: String, options: [String], names: WhatsAppNames) throws -> Bool {
        struct Vote: Decodable { let sent: Bool; let to, target, id: String; let selected: [String]? }
        guard let result = try decode(Vote.self, data) else { return false }
        return result.sent && !result.id.isEmpty && names.key(result.to) == names.key(chat) && result.target == target && Set(result.selected ?? []) == Set(options)
    }

    public static func receiptDestination(_ data: Data) -> String? {
        guard let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              envelope["success"] as? Bool == true,
              let receipt = envelope["data"] as? [String: Any] else { return nil }
        if let to = receipt["to"] as? String, !to.isEmpty { return to }
        if let chat = receipt["chat"] as? String, !chat.isEmpty { return chat }
        return nil
    }

    public static func acceptedReaction(_ data: Data, in chat: String, target: String, emoji: String, names: WhatsAppNames = .init()) throws -> Bool {
        guard let receipt = try decode(Receipt.self, data) else { return false }
        return receipt.sent && !receipt.id.isEmpty && (receipt.to == chat || names.key(receipt.to) == names.key(chat)) && receipt.target == target && receipt.reaction == emoji
    }

    public static func acceptedMessageID(_ data: Data, in jid: String, names: WhatsAppNames = .init()) throws -> String? {
        guard let receipt = try decode(Receipt.self, data),
              receipt.sent, !receipt.id.isEmpty,
              receipt.to == jid || names.key(receipt.to) == names.key(jid) else { return nil }
        return receipt.id
    }

    public static func accepted(_ data: Data, in jid: String, names: WhatsAppNames = .init()) throws -> Bool {
        try acceptedMessageID(data, in: jid, names: names) != nil
    }

    public static func acceptedChat(_ data: Data, in jid: String, names: WhatsAppNames) throws -> String? {
        guard let receipt = try decode(Receipt.self, data),
              receipt.sent, !receipt.id.isEmpty, !receipt.to.isEmpty,
              receipt.to == jid || names.key(receipt.to) == names.key(jid) else { return nil }
        return names.key(receipt.to)
    }

    public static func errorMessage(from data: Data) -> String? {
        struct FailureEnvelope: Decodable {
            let success: Bool
            let error: String?
        }
        guard let envelope = try? JSONDecoder().decode(FailureEnvelope.self, from: data),
              !envelope.success,
              let message = envelope.error?.trimmingCharacters(in: .whitespacesAndNewlines),
              !message.isEmpty else { return nil }
        return message
    }
}

public struct WhatsAppReadReport: Equatable, Sendable {
    public enum Receipts: Equatable, Sendable {
        case sent(Int, hidden: Bool)
        case failed(String)
    }

    public let receipts: Receipts
    public let chatStateFailure: String?
    public let milliseconds: Int

    public init(receipts: Receipts, chatStateFailure: String?, milliseconds: Int) {
        self.receipts = receipts
        self.chatStateFailure = chatStateFailure
        self.milliseconds = milliseconds
    }

    public var reachedWhatsApp: Bool {
        if case .sent = receipts { return true }
        return chatStateFailure == nil
    }

    public var failure: String {
        var parts: [String] = []
        if case .failed(let message) = receipts { parts.append(message) }
        if let chatStateFailure { parts.append(chatStateFailure) }
        return parts.joined(separator: "; ")
    }

    public var journal: String {
        let sent: String
        switch receipts {
        case .sent(let count, let hidden): sent = "receipts \(count)" + (count == 0 ? "" : hidden ? " read-self" : " read")
        case .failed(let message): sent = "receipts failed (\(Self.withoutIdentities(message)))"
        }
        let chat = chatStateFailure.map { "chat not marked (\(Self.withoutIdentities($0)))" } ?? "chat marked read"
        return (reachedWhatsApp ? "" : "not taken: ") + sent + ", " + chat + ", \(milliseconds) ms"
    }

    public static func withoutIdentities(_ message: String) -> String {
        message.replacingOccurrences(of: #"[0-9][0-9:.\-]*@(s\.whatsapp\.net|lid|g\.us|newsletter|broadcast)"#,
                                     with: "<jid>", options: .regularExpression)
    }
}

public enum WhatsAppRead {
    public static func perform(chat: String, names: WhatsAppNames,
                               receipts: () async throws -> Data,
                               chatState: () async throws -> Void) async -> WhatsAppReadReport {
        let clock = ContinuousClock()
        let started = clock.now
        let sent: WhatsAppReadReport.Receipts
        do { sent = try receiptsSent(await receipts(), in: chat, names: names) }
        catch { sent = .failed(error.localizedDescription) }
        var chatStateFailure: String?
        do { try await chatState() } catch { chatStateFailure = error.localizedDescription }
        let elapsed = started.duration(to: clock.now).components
        let milliseconds = Int(elapsed.seconds) * 1_000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
        return WhatsAppReadReport(receipts: sent, chatStateFailure: chatStateFailure, milliseconds: max(0, milliseconds))
    }

    public static func receiptsSent(_ data: Data, in chat: String, names: WhatsAppNames) throws -> WhatsAppReadReport.Receipts {
        struct Result: Decodable { let ok: Bool; let action: String; let chat: String; let receipts: Int?; let receipt: String? }
        struct Envelope: Decodable { let success: Bool; let data: Result? }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.success,
              let result = envelope.data, result.ok, result.action == "mark-read",
              result.chat == chat || names.key(result.chat) == names.key(chat),
              let count = result.receipts, count >= 0 else { throw WhatsAppInbox.Failure.invalidResponse }
        return .sent(count, hidden: result.receipt == "read-self")
    }
}

public struct WhatsAppReply {
    public enum ActionKind: String, CaseIterable, Codable, Equatable, Sendable {
        case send
        case edit
        case forward
        case timer
        case poll
        case addOption
        case delete
        case cardAction

        public var unconfirmedBannerMessage: String {
            switch self {
            case .send:
                return "Send unconfirmed. Check the conversation before sending again."
            case .edit:
                return "Edit unconfirmed. Check the conversation before saving again."
            case .forward:
                return "Forward unconfirmed. Check the conversation before forwarding again."
            case .timer:
                return "Disappearing messages update unconfirmed. Check the conversation before trying again."
            case .poll:
                return "Poll unconfirmed. Check the conversation before sending again."
            case .addOption:
                return "Poll option unconfirmed. Check the conversation before adding again."
            case .delete:
                return "Delete unconfirmed. Check the conversation before trying again."
            case .cardAction:
                return "Action unconfirmed. Check the conversation before trying again."
            }
        }

        public var unlockButtonTitle: String {
            "Check conversation & unlock"
        }
    }

    public let draftKey: String
    public let pendingKey: String
    public let pendingActionKey: String
    private let defaults: UserDefaults

    public init(account: String, jid: String, defaults: UserDefaults = .standard) {
        draftKey = "whatsAppDraft:" + account + ":" + jid
        pendingKey = "whatsAppPending:" + account + ":" + jid
        pendingActionKey = "whatsAppPendingAction:" + account + ":" + jid
        self.defaults = defaults
    }

    public var pendingActionKind: ActionKind? {
        guard defaults.bool(forKey: pendingKey) else { return nil }
        return Self.actionKind(from: defaults.string(forKey: pendingActionKey))
    }

    public static func actionKind(from rawValue: String?) -> ActionKind {
        rawValue.flatMap(ActionKind.init(rawValue:)) ?? .send
    }

    @MainActor public func begin(_ kind: ActionKind = .send) -> Bool {
        guard !defaults.bool(forKey: pendingKey) else { return false }
        defaults.set(true, forKey: pendingKey)
        defaults.set(kind.rawValue, forKey: pendingActionKey)
        return true
    }

    @MainActor public func accepted(text: String) -> Bool {
        let matches = defaults.string(forKey: draftKey) == text
        if matches { defaults.removeObject(forKey: draftKey) }
        defaults.removeObject(forKey: pendingKey)
        defaults.removeObject(forKey: pendingActionKey)
        return matches
    }

    @MainActor public func clearCheckedAction(_ kind: ActionKind) {
        guard pendingActionKind == kind else { return }
        clearPending()
    }

    @MainActor public func clearPending() {
        defaults.removeObject(forKey: pendingKey)
        defaults.removeObject(forKey: pendingActionKey)
    }
}

public struct WhatsAppPendingMessage: Identifiable, Equatable, Codable, Sendable {
    public enum Status: String, Codable, Equatable, Sendable {
        case sending, sent, failed, unconfirmed
    }

    public let id: String
    public let account: String
    public let chatJID: String
    public let text: String
    public let wireText: String
    public let createdAt: Date
    public let quoteID: String
    public let quoteSender: String
    public let quoteAuthor: String?
    public let quoteExcerpt: String?
    public let attachmentPath: String?
    public let attachmentName: String?
    public let mentionJIDs: [String]
    public let mentions: [WhatsAppMention]
    public var status: Status
    public var serverID: String?
    public var errorMessage: String?

    public init(
        id: String = "pending:" + UUID().uuidString.lowercased(),
        account: String,
        chatJID: String,
        text: String,
        wireText: String? = nil,
        createdAt: Date = Date(),
        quoteID: String = "",
        quoteSender: String = "",
        quoteAuthor: String? = nil,
        quoteExcerpt: String? = nil,
        attachmentPath: String? = nil,
        attachmentName: String? = nil,
        mentionJIDs: [String] = [],
        mentions: [WhatsAppMention] = [],
        status: Status = .sending,
        serverID: String? = nil,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.account = account
        self.chatJID = chatJID
        self.text = text
        self.wireText = wireText ?? text
        self.createdAt = createdAt
        self.quoteID = quoteID
        self.quoteSender = quoteSender
        self.quoteAuthor = quoteAuthor
        self.quoteExcerpt = quoteExcerpt
        self.attachmentPath = attachmentPath
        self.attachmentName = attachmentName
        self.mentionJIDs = mentionJIDs
        self.mentions = mentions
        self.status = status
        self.serverID = serverID
        self.errorMessage = errorMessage
    }

    public var isProcessing: Bool { status == .sending }
    public var canRetry: Bool { status == .failed }

    public var previewText: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let attachmentName, !attachmentName.isEmpty { return attachmentName }
        return ""
    }

    public var quote: WhatsAppInbox.Quote? {
        guard !quoteID.isEmpty, let excerpt = quoteExcerpt, !excerpt.isEmpty else { return nil }
        return WhatsAppInbox.Quote(messageID: quoteID, author: quoteAuthor, excerpt: excerpt, mentions: [])
    }

    public static func mediaType(of name: String) -> String {
        let ext = URL(filePath: name).pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "heic", "webp"].contains(ext) { return "image" }
        if ["mp4", "mov", "m4v", "3gp"].contains(ext) { return "video" }
        return "document"
    }

    public var isVideo: Bool { attachmentName.map { Self.mediaType(of: $0) == "video" } ?? false }

    public func asWhatsAppText(senderJID: String) -> WhatsAppText {
        let mediaType: String
        let mediaCaption: String?
        if let attachmentPath {
            mediaType = Self.mediaType(of: attachmentPath)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            mediaCaption = trimmed.isEmpty ? nil : text
        } else if let attachmentName, !attachmentName.isEmpty {
            mediaType = Self.mediaType(of: attachmentName)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            mediaCaption = trimmed.isEmpty ? nil : text
        } else {
            mediaType = ""
            mediaCaption = nil
        }
        return WhatsAppText(
            ChatJID: chatJID,
            MsgID: id,
            SenderName: "You",
            SenderJID: senderJID,
            Timestamp: createdAt,
            ChatName: nil,
            quoted_msg_id: quoteID.isEmpty ? nil : quoteID,
            quoted_sender_jid: quoteSender.isEmpty ? nil : quoteSender,
            MediaCaption: mediaCaption,
            Filename: attachmentName,
            ReactionToID: nil,
            ReactionEmoji: nil,
            FromMe: true,
            DisplayText: text,
            Text: text,
            MediaType: mediaType,
            Revoked: false,
            DeletedForMe: false,
            BananaLocation: nil,
            BananaPollTarget: nil,
            BananaPoll: nil,
            BananaArchiveNotice: nil,
            PayloadKind: nil,
            BananaMediaFile: attachmentPath,
            Buttons: nil,
            ReadBy: nil,
            DeliveredTo: nil,
            Edited: nil,
            IsForwarded: nil,
            mentions: mentions.isEmpty ? nil : mentions
        )
    }
}

public struct WhatsAppPendingReaction: Identifiable, Equatable, Codable, Sendable {
    public static let confirmationWindow: TimeInterval = 300

    public let id: String
    public let account: String
    public let chatJID: String
    public let messageID: String
    public let senderJID: String
    public let emoji: String
    public let createdAt: Date
    public var status: WhatsAppPendingMessage.Status
    public var sentAt: Date?
    public var errorMessage: String?
    public var relayActionID: String?

    public init(
        id: String = "reaction:" + UUID().uuidString.lowercased(),
        account: String,
        chatJID: String,
        messageID: String,
        senderJID: String,
        emoji: String,
        createdAt: Date = Date(),
        status: WhatsAppPendingMessage.Status = .sending,
        sentAt: Date? = nil,
        errorMessage: String? = nil,
        relayActionID: String? = nil
    ) {
        self.id = id
        self.account = account
        self.chatJID = chatJID
        self.messageID = messageID
        self.senderJID = senderJID
        self.emoji = emoji
        self.createdAt = createdAt
        self.status = status
        self.sentAt = sentAt
        self.errorMessage = errorMessage
        self.relayActionID = relayActionID
    }

    public var canRetry: Bool { status == .failed || status == .unconfirmed }
    public var isQueued: Bool { status == .sent && sentAt == nil && relayActionID != nil }

    public func isShown(at now: Date) -> Bool {
        guard status == .sent, let sentAt else { return true }
        return now.timeIntervalSince(sentAt) < Self.confirmationWindow
    }
}

public struct WhatsAppReactionSummary: Equatable, Sendable {
    public static let quick = ["👍", "❤️", "😂", "😮", "😢", "🙏"]
    public static let mine = "me"

    public static func choices(mine: String?, room: Int = .max) -> [String] {
        guard let mine, !mine.isEmpty, !quick.contains(mine) else { return Array(quick.prefix(room)) }
        return Array(quick.prefix(max(room - 1, 0))) + [mine]
    }

    public struct Group: Equatable, Sendable {
        public let emoji: String
        public let count: Int
        public let includesMine: Bool
    }

    public struct Reactor: Equatable, Sendable {
        public let actor: String
        public let emoji: String
        public var isMine: Bool { actor == WhatsAppReactionSummary.mine }
    }

    public let groups: [Group]
    public let reactors: [Reactor]

    public init(_ reactions: [String: String]) {
        let given = reactions.filter { !$0.value.isEmpty }
        var counts: [String: Int] = [:]
        for emoji in given.values { counts[emoji, default: 0] += 1 }
        let mine = given[Self.mine]
        groups = counts.map { Group(emoji: $0.key, count: $0.value, includesMine: $0.key == mine) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.emoji < $1.emoji }
        reactors = given.map { Reactor(actor: $0.key, emoji: $0.value) }
            .sorted { $0.isMine != $1.isMine ? $0.isMine : $0.actor < $1.actor }
    }

    public var isEmpty: Bool { groups.isEmpty }
    public var total: Int { reactors.count }
    public var mine: String? { reactors.first(where: \.isMine)?.emoji }
    public var shown: [String] { groups.prefix(3).map(\.emoji) }

    public var spoken: String {
        let parts = groups.map { "\($0.emoji) \($0.count)" }
        guard let mine else { return parts.joined(separator: ", ") }
        return (parts + ["yours \(mine)"]).joined(separator: ", ")
    }
}

public struct WhatsAppOutbox: Equatable, Codable, Sendable {
    public private(set) var items: [WhatsAppPendingMessage]
    public private(set) var reactions: [WhatsAppPendingReaction]

    private enum CodingKeys: String, CodingKey { case items, reactions }

    public init(items: [WhatsAppPendingMessage] = [], reactions: [WhatsAppPendingReaction] = []) {
        self.items = items
        self.reactions = reactions
    }

    public var isEmpty: Bool { items.isEmpty && reactions.isEmpty }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decode([WhatsAppPendingMessage].self, forKey: .items)
        reactions = try container.decodeIfPresent([WhatsAppPendingReaction].self, forKey: .reactions) ?? []
    }

    @discardableResult
    public mutating func react(_ emoji: String, to messageID: String, sender: String, in chatJID: String,
                               account: String, names: WhatsAppNames, at now: Date = Date()) -> WhatsAppPendingReaction {
        let canonical = names.key(chatJID)
        reactions.removeAll { $0.account == account && $0.messageID == messageID && names.key($0.chatJID) == canonical }
        let item = WhatsAppPendingReaction(account: account, chatJID: chatJID, messageID: messageID,
                                           senderJID: sender, emoji: emoji, createdAt: now)
        reactions.append(item)
        return item
    }

    public func reactions(in chatJID: String, account: String, names: WhatsAppNames) -> [WhatsAppPendingReaction] {
        let canonical = names.key(chatJID)
        return reactions.filter { $0.account == account && names.key($0.chatJID) == canonical }
    }

    public func reaction(to messageID: String, in chatJID: String, account: String, names: WhatsAppNames,
                         at now: Date = Date()) -> WhatsAppPendingReaction? {
        reactions(in: chatJID, account: account, names: names).last { $0.messageID == messageID && $0.isShown(at: now) }
    }

    public func showing(_ confirmed: [String: [String: String]], in chatJID: String, account: String,
                        names: WhatsAppNames, at now: Date = Date()) -> [String: [String: String]] {
        var shown = confirmed
        for item in reactions(in: chatJID, account: account, names: names) where item.isShown(at: now) {
            shown[item.messageID, default: [:]][WhatsAppReactionSummary.mine] = item.emoji
        }
        return shown
    }

    public var resumableReactions: [WhatsAppPendingReaction] { reactions.filter { $0.status == .sending } }

    public mutating func markReactionSending(id: String) {
        guard let index = reactions.firstIndex(where: { $0.id == id }) else { return }
        reactions[index].status = .sending
        reactions[index].errorMessage = nil
        reactions[index].relayActionID = nil
    }

    public mutating func markReactionSent(id: String, at now: Date = Date(), relayActionID: String? = nil) {
        guard let index = reactions.firstIndex(where: { $0.id == id }) else { return }
        reactions[index].status = .sent
        reactions[index].sentAt = now
        reactions[index].errorMessage = nil
        reactions[index].relayActionID = relayActionID
    }

    public mutating func markReactionQueued(id: String, relayActionID: String) {
        guard let index = reactions.firstIndex(where: { $0.id == id }) else { return }
        reactions[index].status = .sent
        reactions[index].sentAt = nil
        reactions[index].errorMessage = nil
        reactions[index].relayActionID = relayActionID
    }

    public mutating func markReactionFailed(id: String, message: String?) {
        guard let index = reactions.firstIndex(where: { $0.id == id }) else { return }
        reactions[index].status = .failed
        reactions[index].errorMessage = message
    }

    public mutating func removeReaction(id: String) {
        reactions.removeAll { $0.id == id }
    }

    @discardableResult
    public mutating func reconcileReactions(with confirmed: [String: [String: String]], in chatJID: String,
                                            account: String, names: WhatsAppNames, at now: Date = Date()) -> Bool {
        let canonical = names.key(chatJID)
        let before = reactions.count
        reactions.removeAll { item in
            guard item.status == .sent, item.account == account, names.key(item.chatJID) == canonical else { return false }
            let held = confirmed[item.messageID]?[WhatsAppReactionSummary.mine] ?? ""
            return held == item.emoji || !item.isShown(at: now)
        }
        return reactions.count != before
    }

    public mutating func markInterruptedAsUnconfirmed() {
        for index in items.indices where items[index].status == .sending {
            items[index].status = .unconfirmed
            items[index].errorMessage = nil
        }
    }

    public func items(in chatJID: String, account: String, names: WhatsAppNames) -> [WhatsAppPendingMessage] {
        let canonical = names.key(chatJID)
        return items.filter { $0.account == account && names.key($0.chatJID) == canonical }
    }

    public mutating func enqueue(_ item: WhatsAppPendingMessage) {
        items.append(item)
    }

    public mutating func markSending(id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].status = .sending
        items[index].errorMessage = nil
    }

    public mutating func markSent(id: String, serverID: String?, localCopySaved: Bool = true) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].status = .sent
        items[index].serverID = serverID
        items[index].errorMessage = localCopySaved ? nil : "Sent. Local copy unavailable."
    }

    public mutating func markFailed(id: String, message: String?) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].status = .failed
        items[index].errorMessage = message
    }

    public mutating func markUnconfirmed(id: String, message: String? = nil) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].status = .unconfirmed
        items[index].errorMessage = message
    }

    public mutating func remove(id: String) {
        items.removeAll { $0.id == id }
    }

    public static let echoLead: TimeInterval = 10
    public static let echoWindow: TimeInterval = 180

    public static func unechoed(_ pending: [WhatsAppPendingMessage], in messages: [WhatsAppText],
                                names: WhatsAppNames) -> [WhatsAppPendingMessage] {
        let echoed = echoes(of: pending.filter { $0.status != .failed }, in: messages, names: names)
        return pending.filter { echoed[$0.id] == nil }
    }

    static func echoes(of pending: [WhatsAppPendingMessage], in messages: [WhatsAppText],
                       names: WhatsAppNames) -> [String: String] {
        let outgoing = messages.filter { $0.FromMe && !$0.DeletedForMe && !$0.Revoked }
        let outgoingIDs = Set(outgoing.map(\.id))
        var claimed = Set<String>()
        var result: [String: String] = [:]
        for item in pending {
            guard let sid = item.serverID, !sid.isEmpty else { continue }
            if outgoingIDs.contains(sid) {
                claimed.insert(sid)
                result[item.id] = sid
            }
        }
        let unmatched = pending.filter { $0.serverID?.isEmpty != false }.sorted { $0.createdAt < $1.createdAt }
        for item in unmatched {
            let chat = names.key(item.chatJID)
            guard let match = outgoing.first(where: { candidate in
                guard !claimed.contains(candidate.id), names.key(candidate.ChatJID) == chat,
                      let sent = candidate.Timestamp else { return false }
                let offset = sent.timeIntervalSince(item.createdAt)
                return offset >= -echoLead && offset <= echoWindow && carries(item, candidate)
            }) else { continue }
            claimed.insert(match.id)
            result[item.id] = match.id
        }
        return result
    }

    private static func carries(_ item: WhatsAppPendingMessage, _ candidate: WhatsAppText) -> Bool {
        let expected = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name = item.attachmentName, !name.isEmpty {
            if candidate.Filename == name { return true }
            return !expected.isEmpty &&
                (candidate.MediaCaption ?? candidate.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == expected
        }
        let actual = (candidate.content ?? candidate.Text).trimmingCharacters(in: .whitespacesAndNewlines)
        return !expected.isEmpty && actual == expected
    }

    @discardableResult
    public mutating func reconcile(
        with messages: [WhatsAppText],
        in chatJID: String,
        account: String,
        names: WhatsAppNames
    ) -> Bool {
        let canonicalChat = names.key(chatJID)
        let inChat = messages.filter { names.key($0.ChatJID) == canonicalChat }
        let candidates = items.filter { item in
            guard item.account == account, names.key(item.chatJID) == canonicalChat else { return false }
            return item.serverID?.isEmpty == false || item.status == .sent || item.status == .unconfirmed
        }
        let echoed = Self.echoes(of: candidates, in: inChat, names: names)
        guard !echoed.isEmpty else { return false }
        items.removeAll { echoed[$0.id] != nil }
        return true
    }
}

@MainActor
public final class WhatsAppOutboxQueue {
    private struct Lane: Hashable {
        let account: String
        let chat: String
    }

    private var tails: [Lane: UUID] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var reactionDeliveries: [String: UUID] = [:]

    public init() {}

    public func scheduleSend(
        account: String,
        chatJID: String,
        names: WhatsAppNames,
        deliver: @escaping @MainActor () async -> Void
    ) {
        enqueue(Lane(account: account, chat: names.key(chatJID)), reaction: nil, deliver: deliver)
    }

    public func scheduleReaction(
        id: String,
        account: String,
        chatJID: String,
        names: WhatsAppNames,
        deliver: @escaping @MainActor () async -> Void
    ) {
        guard reactionDeliveries[id] == nil else { return }
        enqueue(Lane(account: account, chat: names.key(chatJID)), reaction: id, deliver: deliver)
    }

    private func enqueue(_ lane: Lane, reaction: String?, deliver: @escaping @MainActor () async -> Void) {
        let token = UUID()
        let previous = tails[lane].flatMap { tasks[$0] }
        tails[lane] = token
        if let reaction { reactionDeliveries[reaction] = token }
        tasks[token] = Task { @MainActor [weak self] in
            _ = await previous?.value
            if !Task.isCancelled || reaction != nil { await deliver() }
            guard let self else { return }
            tasks[token] = nil
            if tails[lane] == token { tails[lane] = nil }
            if let reaction, reactionDeliveries[reaction] == token { reactionDeliveries[reaction] = nil }
        }
    }

    public func resumeReactions(
        in outbox: WhatsAppOutbox,
        account: String,
        names: WhatsAppNames,
        deliver: @escaping @MainActor (WhatsAppPendingReaction) async -> Void
    ) {
        for item in outbox.resumableReactions where item.account == account {
            scheduleReaction(id: item.id, account: item.account, chatJID: item.chatJID, names: names) {
                await deliver(item)
            }
        }
    }

    public func cancelAll() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        tails.removeAll()
        reactionDeliveries.removeAll()
    }
}
#endif

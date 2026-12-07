#if SWIFT_PACKAGE || BANANA_FEATURE_WHATSAPP
import Foundation

public enum MessagesAccountScope: Equatable {
    case all, email, whatsApp

    public func showsMailList(whatsAppLinked: Bool) -> Bool {
        self == .email || (self == .all && !whatsAppLinked)
    }

    public func title(email: String?) -> String {
        switch self {
        case .all: "All accounts"
        case .email: email ?? "All Mail"
        case .whatsApp: "WhatsApp"
        }
    }
}

public struct WhatsAppChat: Codable, Identifiable, Equatable, Sendable {
    public let jid: String
    public let name: String
    public let kind: String
    public let last_message_ts: Date
    public let archived: Bool
    public let unread: Bool
    public var id: String { jid }
    public var title: String { name.isEmpty ? jid : name }
}

public struct WhatsAppText: Decodable, Identifiable, Equatable, Sendable {
    public let ChatJID: String
    public let MsgID: String
    public let SenderName: String
    public let SenderJID: String
    public let FromMe: Bool
    public let DisplayText: String
    public let Text: String
    public let MediaType: String
    public let Revoked: Bool
    public let DeletedForMe: Bool
    public var id: String { MsgID }
    public var body: String {
        if Revoked { return "Message deleted" }
        if !DisplayText.isEmpty { return DisplayText }
        if !Text.isEmpty { return Text }
        return MediaType.isEmpty ? "Message" : MediaType.capitalized
    }
}

public enum WhatsAppInbox {
    private struct Result<T: Decodable>: Decodable { let success: Bool; let data: T? }
    private struct History: Decodable {
        struct Page: Decodable { let next_cursor: String? }
        let messages: [WhatsAppText]?
        let page: Page?
    }
    private struct Receipt: Decodable { let sent: Bool; let to: String; let id: String }
    public enum Failure: Error { case invalidResponse }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let result = try decoder.decode(Result<T>.self, from: data)
        guard result.success else { throw Failure.invalidResponse }
        return result.data
    }

    public static func chats(_ data: Data) throws -> [WhatsAppChat] {
        try (decode([WhatsAppChat].self, data) ?? []).filter { !$0.archived && ["dm", "group"].contains($0.kind) }
    }

    public static func cursor(_ data: Data) throws -> String? {
        try decode(History.self, data)?.page?.next_cursor
    }

    public static func previews(_ data: Data) throws -> [String: String] {
        var result: [String: String] = [:]
        for message in try decode(History.self, data)?.messages ?? [] where !message.DeletedForMe && result[message.ChatJID] == nil {
            let sender = message.FromMe ? "You" : message.SenderName
            result[message.ChatJID] = sender.isEmpty ? message.body : sender + ": " + message.body
        }
        return result
    }

    public static func messages(_ data: Data, in jid: String) throws -> [WhatsAppText] {
        guard let page = try decode(History.self, data) else { throw Failure.invalidResponse }
        return (page.messages ?? []).reversed().filter { $0.ChatJID == jid && !$0.DeletedForMe }
    }

    public static func accepted(_ data: Data, in jid: String) throws -> Bool {
        guard let receipt = try decode(Receipt.self, data) else { return false }
        return receipt.sent && receipt.to == jid && !receipt.id.isEmpty
    }
}

public struct WhatsAppReply {
    public let draftKey: String
    public let pendingKey: String
    private let defaults: UserDefaults

    public init(account: String, jid: String, defaults: UserDefaults = .standard) {
        draftKey = "whatsAppDraft:" + account + ":" + jid
        pendingKey = "whatsAppPending:" + account + ":" + jid
        self.defaults = defaults
    }

    @MainActor public func begin() -> Bool {
        guard !defaults.bool(forKey: pendingKey) else { return false }
        defaults.set(true, forKey: pendingKey)
        return true
    }

    @MainActor public func accepted(text: String) -> Bool {
        let matches = defaults.string(forKey: draftKey) == text
        if matches { defaults.removeObject(forKey: draftKey) }
        defaults.removeObject(forKey: pendingKey)
        return matches
    }
}
#endif

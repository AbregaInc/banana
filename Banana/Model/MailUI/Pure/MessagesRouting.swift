#if !BANANA_PUBLIC
import Foundation

enum MessagesInboxLane: String, CaseIterable {
    case main, secondary

    var title: String { self == .main ? "Main" : "Secondary" }
    var other: Self { self == .main ? .secondary : .main }
}

enum MessagesConversationKey: Codable, Hashable {
    case mail(account: String, thread: String)
    case whatsApp(account: String, chat: String)

    func requiresUnread(mail: Bool, whatsApp: Bool) -> Bool {
        switch self {
        case .mail: mail
        case .whatsApp: whatsApp
        }
    }
}

struct MessagesInboxRouting: Codable, Equatable {
    private(set) var secondary = Set<MessagesConversationKey>()
    private(set) var snoozed: [MessagesConversationKey: Date]?

    mutating func snooze(_ key: MessagesConversationKey, until: Date) {
        var dates = snoozed ?? [:]
        dates = dates.filter { $0.value > Date() }
        dates[key] = until
        snoozed = dates
    }

    var nextWake: Date? { snoozed?.values.min() }

    mutating func wake(at date: Date) {
        snoozed = snoozed?.filter { $0.value > date }
    }

    func includes(_ key: MessagesConversationKey, in lane: MessagesInboxLane, now: Date = Date()) -> Bool {
        if let until = snoozed?[key], until > now { return false }
        return secondary.contains(key) == (lane == .secondary)
    }

    mutating func move(_ key: MessagesConversationKey, to lane: MessagesInboxLane) {
        if lane == .secondary { secondary.insert(key) }
        else { secondary.remove(key) }
    }
}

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
#endif

#if !BANANA_PUBLIC
import Foundation

enum MessagesInboxRefresh: Equatable {
    case direct, relay

    static func mode(active: Bool, visible: Bool, enabled: Bool, scope: MessagesAccountScope,
                     direct: @autoclosure () -> Bool, paired: @autoclosure () -> Bool) -> Self? {
        guard active, visible, enabled, scope != .email else { return nil }
        if direct() { return .direct }
        return paired() ? .relay : nil
    }

    var interval: Duration { .seconds(self == .direct ? 3 : 10) }
}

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

    mutating func unsnooze(_ key: MessagesConversationKey) {
        snoozed?.removeValue(forKey: key)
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

struct MessagesInboxFilter: Codable, Equatable {
    var isEnabled = false
    var unreadMail = false
    var unreadWhatsApp = true

    var hasRules: Bool { unreadMail || unreadWhatsApp }

    func hidesReadMail(scopeHasUnread: Bool) -> Bool {
        scopeHasUnread || (isEnabled && unreadMail)
    }

    func hidesReadWhatsApp(scopeHasUnread: Bool) -> Bool {
        scopeHasUnread || (isEnabled && unreadWhatsApp)
    }

    func isActive(for accountScope: MessagesAccountScope, scopeHasUnread: Bool) -> Bool {
        switch accountScope {
        case .email: hidesReadMail(scopeHasUnread: scopeHasUnread)
        case .whatsApp: hidesReadWhatsApp(scopeHasUnread: scopeHasUnread)
        case .all: hidesReadMail(scopeHasUnread: scopeHasUnread) || hidesReadWhatsApp(scopeHasUnread: scopeHasUnread)
        }
    }

    var summary: String {
        switch (unreadMail, unreadWhatsApp) {
        case (true, true): "Unread email & WhatsApp"
        case (true, false): "Unread email"
        case (false, true): "Unread WhatsApp"
        case (false, false): "No rules"
        }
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

struct WhatsAppDirectLinkTransition: Equatable {
    let keepDirectLinking: Bool
    let endBackgroundTask: Bool
    let shouldResume: Bool
    let shouldAdoptStatus: Bool

    static func evaluate(
        linked: Bool,
        online: Bool,
        phase: String,
        hasSavedSession: Bool,
        wasDirectLinking: Bool,
        allowResume: Bool
    ) -> Self {
        let completed = hasSavedSession && linked
        let failedUnlinked = !linked && phase == "failed"
        let keepDirectLinking = wasDirectLinking && !completed && !failedUnlinked
        let endBackgroundTask = completed || failedUnlinked
        let inProgress = phase == "connecting" || phase == "qr" || phase == "code"
        let shouldResume = allowResume && linked && !online && !inProgress
        let shouldAdoptStatus = hasSavedSession || keepDirectLinking || linked
        return Self(
            keepDirectLinking: keepDirectLinking,
            endBackgroundTask: endBackgroundTask,
            shouldResume: shouldResume,
            shouldAdoptStatus: shouldAdoptStatus
        )
    }
}
#endif

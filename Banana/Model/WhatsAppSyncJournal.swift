import Foundation

enum WhatsAppSyncJournal {
    struct Census: Equatable, Sendable {
        var chats = 0
        var named = 0
        var unread = 0

        var numbered: Int { chats - named }
    }

    static func titledByNumber(_ title: String) -> Bool {
        !title.unicodeScalars.contains { !CharacterSet.decimalDigits.contains($0) && !" +-().\u{00A0}".unicodeScalars.contains($0) }
    }

    static func census(titles: [(title: String, unread: Bool)]) -> Census {
        var census = Census()
        for chat in titles {
            census.chats += 1
            if !titledByNumber(chat.title) { census.named += 1 }
            if chat.unread { census.unread += 1 }
        }
        return census
    }

    static func milliseconds(_ duration: Duration) -> Int {
        let parts = duration.components
        return max(0, Int(parts.seconds) * 1_000 + Int(parts.attoseconds / 1_000_000_000_000_000))
    }

    static func rate(_ count: Int, over duration: Duration) -> Int {
        let elapsed = milliseconds(duration)
        guard count > 0, elapsed > 0 else { return 0 }
        return Int((Double(count) * 1_000 / Double(elapsed)).rounded())
    }

    static func state(_ census: Census) -> String {
        "state adopted: \(census.chats) chats, \(census.named) named, \(census.numbered) by number, \(census.unread) unread"
    }

    static func thread(messages: Int, duration: Duration, waited: Bool) -> String {
        "thread \(waited ? "fetched" : "topped up"): \(messages) messages in \(milliseconds(duration)) ms"
    }

    static func threadFailed(duration: Duration) -> String {
        "thread fetch failed after \(milliseconds(duration)) ms"
    }

    static func portrait(outcome: String, duration: Duration, saved: Int) -> String {
        "portrait request: \(outcome) in \(milliseconds(duration)) ms, \(saved) saved"
    }

    static func recentPass(chats: Int, messages: Int, requests: Int, left: Int, duration: Duration) -> String {
        "recent: \(messages) messages for \(chats) chats in \(requests) requests, \(left) chats left, \(pace(delivered: messages, duration: duration))"
    }

    static func recentComplete(chats: Int, messages: Int, sinceState: Duration?, sinceStart: Duration?) -> String {
        "recent complete: \(chats) chats, \(messages) messages"
            + (sinceState.map { ", \(milliseconds($0)) ms since state" } ?? "")
            + (sinceStart.map { ", \(milliseconds($0)) ms since start" } ?? "")
    }

    static func pace(delivered: Int, duration: Duration) -> String {
        "\(rate(delivered, over: duration)) messages/s over \(milliseconds(duration)) ms"
    }
}

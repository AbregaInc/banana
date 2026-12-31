#if !BANANA_PUBLIC
import Foundation
import Combine

extension MailScope {
    var mailbox: MailMailbox? {
        if case .mailbox(let mailbox) = place { return mailbox }
        return nil
    }

    var isWriting: Bool { mailbox == .drafts || mailbox == .outbox }
    var isDrafts: Bool { mailbox == .drafts }
}

@MainActor
final class MailPlacesModel: ObservableObject {

    struct Place: Equatable, Identifiable, Sendable {
        var mailbox: MailMailbox
        var title: String
        var symbol: String
        var id: MailMailbox { mailbox }
    }

    static let all: [Place] = [
        Place(mailbox: .inbox, title: "Inbox", symbol: "tray"),
        Place(mailbox: .starred, title: "Starred", symbol: "star"),
        Place(mailbox: .drafts, title: "Drafts", symbol: "square.and.pencil"),
        Place(mailbox: .snoozed, title: "Snoozed", symbol: "moon.zzz"),
        Place(mailbox: .outbox, title: "Scheduled", symbol: "calendar.badge.clock"),
        Place(mailbox: .done, title: "Archive", symbol: "archivebox"),
        Place(mailbox: .sent, title: "Sent", symbol: "paperplane"),
        Place(mailbox: .all, title: "All mail", symbol: "mail.stack"),
        Place(mailbox: .spam, title: "Spam", symbol: "exclamationmark.octagon"),
        Place(mailbox: .trash, title: "Trash", symbol: "trash"),
    ]

    static func title(of scope: MailScope) -> String {
        if case .search(let expression) = scope.place { return searchTitle(expression) }
        if case .mailbox(let mailbox) = scope.place, let place = all.first(where: { $0.mailbox == mailbox }) {
            return place.title
        }
        return "Mail"
    }

    static func searchWords(_ expression: String, typed: String?) -> String {
        if let typed, !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return typed }
        guard let filter = LiveFilter.fromSearchExpression(expression, scope: "mail") else {
            let words = expression.trimmingCharacters(in: .whitespacesAndNewlines)
            return words.isEmpty ? searchTitle(expression) : words
        }
        return filter.issues.isEmpty && !filter.text.isEmpty && filter.terms.allSatisfy({ $0.field == "text" })
            ? filter.text : searchTitle(expression)
    }

    static func searchTitle(_ expression: String) -> String {
        guard let filter = LiveFilter.fromSearchExpression(expression, scope: "mail") else {
            let words = expression.trimmingCharacters(in: .whitespacesAndNewlines)
            return words.isEmpty ? "Search results" : "“" + words + "”"
        }
        guard filter.issues.isEmpty else { return "Search results" }
        var parts = filter.text.isEmpty ? [] : ["“" + filter.text + "”"]
        parts += filter.terms.filter { $0.field != "text" }.map(\.title)
        return parts.isEmpty ? "Search results" : parts.joined(separator: " · ")
    }

    @Published private(set) var counts: [MailMailbox: MailPlaceCount] = [:]
    private var observation: MailObservation?

    init(source: MailSource) {
        observation = source.observePlaces { [weak self] places in
            guard let self, self.counts != places.mailboxCounts else { return }
            self.counts = places.mailboxCounts
        }
    }

    func total(of mailbox: MailMailbox) -> Int? {
        counts[mailbox]?.total.value
    }
}

#endif

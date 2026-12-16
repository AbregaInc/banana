import Foundation

struct ReportedConversation: Equatable {
    static let mostMessageIDs = 50

    var service: String
    var kind: String
    var transport: String
    var online: Bool
    var messageIDs: [String]
    var waiting: [String]

    var context: [String: ProblemReport.Value] {
        [
            "conversation": .text(service),
            "chatKind": .text(kind),
            "transport": .text(transport),
            "online": .flag(online),
            "messagesShown": .number(Double(messageIDs.count)),
            "messageIds": .list(Array(messageIDs.suffix(Self.mostMessageIDs))),
            "waiting": .list(waiting),
        ]
    }

    static func waiting(_ kind: String, status: String, error: String?) -> String {
        guard let error, !error.isEmpty else { return kind + " " + status }
        return kind + " " + status + ": " + error
    }
}

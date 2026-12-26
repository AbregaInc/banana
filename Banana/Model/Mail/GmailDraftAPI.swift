#if !BANANA_PUBLIC
import Foundation

struct GmailDraftReference: Codable, Equatable, Sendable {
    struct Message: Codable, Equatable, Sendable { var id: String; var threadId: String? }
    var id: String
    var message: Message
    var requiresReview: Bool? = nil
}
struct GmailDraftValue: Decodable, Sendable {
    var id: String
    var message: GmailMessage
    var confirmedOvernight = false
    init(id: String, message: GmailMessage) { self.id = id; self.message = message }
    private enum CodingKeys: String, CodingKey { case id, message }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        message = try fields.decode(GmailReadMessage.self, forKey: .message).value
    }
}
struct GmailDraftComposition: Codable, Equatable, Sendable {
    struct Person: Codable, Equatable, Sendable { var address: String; var name: String? }
    struct Attachment: Codable, Equatable, Sendable {
        var name: String; var mimeType: String; var bytes: Int; var chunks: [String]
        var contentID: String? = nil
    }
    var from: Person
    var to: [Person]; var cc: [Person]; var bcc: [Person]
    var subject: String; var plain: String; var html: String
    var attachments: [Attachment]
    var inReplyTo: String?; var references: [String]?; var threadID: String?
    struct CalendarPart: Codable, Equatable, Sendable { var method: String; var content: String }
    var calendar: CalendarPart? = nil
    var replyTo: [Person]? = nil
}
extension GmailDraftComposition {
    init(snapshot: MailDraftRecord.Snapshot) throws {
        guard snapshot.format == .banana, snapshot.signature?.complete != false,
              snapshot.quote?.complete != false else { throw MailDraftDriver.Failure.attachmentsNotReady }
        let rendered = MailBodyHTML.message(body: snapshot.body, signature: snapshot.signature?.value, quote: snapshot.quote?.value)
        let person: (MailPerson) -> Person = { .init(address: $0.address, name: $0.name) }
        self.init(from: .init(address: snapshot.from.address, name: snapshot.from.name),
                  to: snapshot.to.map(person), cc: snapshot.cc.map(person), bcc: snapshot.bcc.map(person),
                  subject: snapshot.subject, plain: snapshot.originalPlain ?? rendered.plain,
                  html: snapshot.originalHTML ?? rendered.html, attachments: [],
                  inReplyTo: snapshot.inReplyTo, references: snapshot.references ?? snapshot.inReplyTo.map { [$0] },
                  threadID: snapshot.isReply ? snapshot.conversation.thread : nil,
                  replyTo: snapshot.replyTo.flatMap { $0.isEmpty ? nil : $0.map(person) })
    }
}
struct GmailDraftMutation: Codable, Equatable, Sendable {
    enum Action: String, Codable, Sendable { case create, update, delete, send }
    var operationID: String
    var email: String
    var action: Action
    var id: String?
    var expectedMessageID: String?
    var content: GmailDraftComposition?
    var overnight: Bool? = nil
}
enum GmailDraftValidationFailure: Error, Sendable {
    case requestTooLarge, badRequest
}
struct GmailDraftRejection: Error, Sendable {
    var status: Int
    var body: Data
    var badRequest: Bool {
        struct Envelope: Decodable { var error: String }
        return status == 400 && (try? JSONDecoder().decode(Envelope.self, from: body).error) == "bad_request"
    }
    var terminal: Bool {
        struct Envelope: Decodable { struct Operation: Decodable { var state: String }; var bananaOperation: Operation? }
        return (try? JSONDecoder().decode(Envelope.self, from: body).bananaOperation?.state) == "done"
    }
}
protocol GmailDraftAPI: Sendable {
    func uploadDraftPart(token: String, operationID: String, hash: String, data: Data) async throws
    func drafts(token: String, pageToken: String?) async throws -> GmailDraftPage
    func draft(token: String, id: String) async throws -> GmailDraftValue
    func mutateDraft(token: String, request: GmailDraftMutation) async throws -> Data
}
extension GmailDraftAPI {
    func uploadDraftPart(token: String, operationID: String, hash: String, data: Data) async throws { throw GmailError.networkDisabled }
}
#endif

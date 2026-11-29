#if !BANANA_PUBLIC
import Foundation

/// What the mail assistant produced for one reply request.
enum MailAIOutcome: Equatable {
    case draft(String)
    /// Questions only the owner can answer, already checked against the email.
    case questions(MailReplyPicker.Picker)
    /// A private note to the owner instead of a reply.
    case note(String)
    /// The email needs no reply; the reason is for the owner.
    case noReply(String)
}

enum MailAIThinking: String { case off, low }

struct MailAIFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The model Pi generates with: a native request JSON in, a native result JSON out.
struct MailAIModel {
    var provider: String
    var modelId: String?
    var contextWindow: Int?
    var maxTokens: Int?
    var generate: (String) async throws -> String

    /// A same-device model given as a request-dictionary closure (tests, injected providers).
    static func wrapping(_ generate: @escaping ([String: Any]) async throws -> String) -> MailAIModel {
        MailAIModel(provider: "apple-foundation", generate: { raw in
            guard let request = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
                throw MailAIFailure(message: "Invalid model request")
            }
            return try await generate(request)
        })
    }
}

/// Runs one mail reply on Banana's bundled Pi (pi-mail.js). Pi owns the step loop; Banana supplies the
/// banana-mail tools (read_thread, search_mail, read_attachments, check_time, find_free_time, check_reply,
/// check_picker) and a model.
enum MailPiReply {
    typealias Failure = MailAIFailure

    /// The native side of the banana-mail tools for one reply.
    struct Tools {
        /// Earlier messages in this thread plus audience-checked mail with the same correspondent.
        var readThread: () async throws -> [MailDraftWorkflow.Evidence]
        /// Other threads with this correspondent that match a short literal phrase.
        var search: (String) async throws -> [MailDraftWorkflow.Evidence]
        var attachments: () async throws -> [MailDraftWorkflow.Evidence]
        /// Throws when the body states something the supplied text and the passages read do not support.
        var checkReply: (_ body: String, _ passages: [String]) throws -> Void
        /// The email text the picker's quotes and options must come from.
        var selectedText: String
        /// The owner's calendar: check_time and find_free_time, each a JSON result. Nil when no calendar is available.
        var calendar: ((_ name: String, _ arguments: [String: Any]) async throws -> String)? = nil
        /// Optional sanitizing validator that returns a normalized body or throws a specific Failure / GroundingIssue.
        var sanitizeReply: ((_ body: String, _ passages: [String]) throws -> String)? = nil
        /// Optional validator receiving both requested passages and explicitly tracked owner texts.
        var sanitizeReplyWithOwnerTexts: ((_ body: String, _ passages: [String], _ ownerTexts: [String]) throws -> String)? = nil
        /// Optional validator also receiving whether a native calendar lookup authorized availability claims.
        var sanitizeReplyWithContext: ((_ body: String, _ passages: [String], _ ownerTexts: [String], _ calendarAuthorized: Bool) throws -> String)? = nil
    }

    static let calendarTools: Set<String> = ["check_time", "find_free_time", "list_calendar_events"]

    struct Email {
        var subject: String
        var from: String
        var fromName: String?
        var account: String
        var to: [String]
        var cc: [String]
        var text: String
        var mode: MailDraftPrompt.Envelope.Mode = .reply
    }

    static let maxRecords = 8

    /// Passages the model has read in this reply; check_reply accepts facts from explicitly requested tools.
    final class Passages {
        var requested: [String] = []
        var ownerTexts: [String] = []
        var calendarAuthorized = false
        var texts: [String] {
            get { requested }
            set { requested = newValue }
        }
    }

    private static let trailingSignoffPattern = #"(?i)(?:\n+|(?<=[.!?]) +)(?:best regards|kind regards|warm regards|regards|sincerely|best wishes|best|thanks again|thank you|thanks)[,!]?\s*\n[ \t]*[\p{L}][\p{L} .’'-]{0,60}\s*$|(?:\n+|(?<=[.!?]) +)(?:best regards|kind regards|warm regards|regards|sincerely|best wishes),[ \t]+[\p{L}][\p{L} .’'-]{0,60}\s*$"#
    private static let headerOrPlaceholderPattern = #"(?im)^\s*(?:subject|cc|bcc|to|from):|\[(?:your name|recipient name|insert [^\]]+)\]"#
    private static let unfinishedTailPattern = #"(?i)\b(?:at|to|on|in|from|by|under|inside|beside|with|about|of|for|through|near|into|over|behind|between|across|around|along|before|after|above|below|against|within|without)\s+(?:the|an|a)$"#

    /// Normalize and verify a proposed draft body before returning control to the model.
    static func validateDraft(body: String, selectedText: String, from: String, fromName: String?,
                              mode: MailDraftPrompt.Envelope.Mode, suppliedText: String,
                              authorInstruction: String, requestedPassages: [String],
                              outgoingAttachmentCount: Int?, ownerTexts: [String] = [],
                              calendarAuthorized: Bool = false) throws -> String {
        var cleaned = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw Failure(message: "The reply body cannot be empty.")
        }
        let strippedSignoff = cleaned.replacingOccurrences(of: trailingSignoffPattern, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !strippedSignoff.isEmpty else {
            throw Failure(message: "Write the email body, not just a sign-off.")
        }
        cleaned = strippedSignoff
        if mode != .new, !from.isEmpty {
            let selectedMessage: [String: Any] = ["from": ["address": from, "name": fromName as Any]]
            let trimmedOpening = MailDraftWorkflow.withoutEchoedOpening(cleaned, selectedText: selectedText, selectedMessage: selectedMessage)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedOpening.isEmpty {
                throw Failure(message: "Do not repeat the sender’s message verbatim; write the reply body.")
            }
            cleaned = trimmedOpening
        }
        if cleaned.range(of: headerOrPlaceholderPattern, options: .regularExpression) != nil {
            throw Failure(message: "Write only the email body; omit Subject, To, From, Cc lines and bracketed placeholders.")
        }
        if cleaned.range(of: unfinishedTailPattern, options: .regularExpression) != nil {
            throw Failure(message: "The reply ends mid-phrase; complete the sentence.")
        }
        if (mode == .reply || mode == .replyAll), !from.isEmpty,
           MailDraftWorkflow.reversesRole(draft: cleaned, selectedText: selectedText, from: from, ownerTexts: ownerTexts + [authorInstruction]) {
            throw Failure(message: "Write from the owner’s perspective replying to the sender, not as the sender.")
        }
        if let claim = MailDraftWorkflow.ownerOnlyClaim(in: cleaned, task: authorInstruction),
           !(claim == "availability" && calendarAuthorized) {
            throw Failure(message: "Only the owner can confirm this (\(claim)). Ask the owner or leave it out.")
        }
        if MailOutgoingFileClaim.contradicts(body: cleaned, outgoingCount: outgoingAttachmentCount) {
            throw Failure(message: "The reply refers to a file on this email, but none is attached. Don’t mention one.")
        }
        try MailDraftPrompt.checkGroundingDetailed(in: cleaned, suppliedText: suppliedText,
                                                 authorInstruction: authorInstruction,
                                                 requestedPassages: requestedPassages)
        return cleaned
    }

    /// One native tool call from pi-mail.js: {name, arguments} → result object.
    static func handle(_ raw: String, tools: Tools, passages: Passages, provider: String = "mac-local") async throws -> [String: Any] {
        let apple = provider == "apple-foundation"
        let recordCap = apple ? 3 : maxRecords
        let charCap = apple ? 500 : 1500
        guard let request = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let name = request["name"] as? String else { return ["error": "bad request"] }
        let arguments = request["arguments"] as? [String: Any] ?? [:]
        if calendarTools.contains(name) {
            guard let calendar = tools.calendar else { return ["error": "The calendar is unavailable. Ask the owner about the time instead."] }
            do {
                let raw = try await calendar(name, arguments)
                guard let result = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
                    return ["error": "Banana couldn’t read the calendar."]
                }
                // The reply may state the times the calendar returned: they are grounded like mail passages.
                passages.requested.append(raw)
                if result["available"] as? Bool == true || !(result["windows"] as? [Any] ?? []).isEmpty {
                    passages.calendarAuthorized = true
                }
                return result
            } catch is CancellationError {
                throw CancellationError()
            } catch let failure as LocalizedError {
                return ["error": failure.errorDescription ?? "Banana couldn’t read the calendar."]
            } catch {
                return ["error": "Banana couldn’t read the calendar."]
            }
        }
        let items: [MailDraftWorkflow.Evidence]
        do {
            switch name {
            case "read_thread": items = try await tools.readThread()
            case "search_mail":
                let query = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard (2...80).contains(query.count) else { return ["error": "query must be 2-80 characters"] }
                items = try await tools.search(query)
            case "read_attachments": items = try await tools.attachments()
            case "check_reply":
                let draft = arguments["body"] as? String ?? ""
                do {
                    if let sanitizeWithContext = tools.sanitizeReplyWithContext {
                        let cleaned = try sanitizeWithContext(draft, passages.requested, passages.ownerTexts, passages.calendarAuthorized)
                        return ["ok": true, "body": cleaned]
                    }
                    if let sanitizeWithOwner = tools.sanitizeReplyWithOwnerTexts {
                        let cleaned = try sanitizeWithOwner(draft, passages.requested, passages.ownerTexts)
                        return ["ok": true, "body": cleaned]
                    }
                    if let sanitize = tools.sanitizeReply {
                        let cleaned = try sanitize(draft, passages.requested)
                        return ["ok": true, "body": cleaned]
                    }
                    try tools.checkReply(draft, passages.texts)
                    return ["ok": true, "body": draft]
                } catch let failure as Failure {
                    return ["ok": false, "problem": failure.message]
                } catch let issue as MailDraftPrompt.GroundingIssue {
                    return ["ok": false, "problem": issue.message]
                } catch {
                    return ["ok": false, "problem": "The reply states a number, date, link, amount or commitment that is not in the email, the mail you read, or the owner's words."]
                }
            case "check_picker":
                // Banana's picker validator: quotes and options must come from the email; ungrounded ones are dropped.
                let rawQuestions = arguments["questions"] as? [[String: Any]] ?? []
                let reply = arguments["reply"] as? String ?? "needed"
                let payload = try JSONSerialization.data(withJSONObject: ["reply": reply, "questions": rawQuestions])
                let wrapped = try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": String(decoding: payload, as: UTF8.self)]]])
                do {
                    let picker = try MailReplyPicker.parse(String(decoding: wrapped, as: UTF8.self), selectedText: tools.selectedText)
                    if picker.reply == .needed && picker.questions.isEmpty {
                        return ["ok": false, "problem": MailReplyPicker.rejectionReason(for: rawQuestions, selectedText: tools.selectedText)]
                    }
                    return ["ok": true, "picker": encode(picker)]
                } catch {
                    return ["ok": false, "problem": "Each question needs question, control, options and an exact quote from the email."]
                }
            default: return ["error": "unknown tool"]
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let issue as MailDraftWorkflow.NeedsInput {
            return ["error": issue.message]
        } catch {
            return ["error": "Banana couldn’t read that mail."]
        }
        let read = items.prefix(recordCap)
        passages.requested += read.map { String($0.text.prefix(charCap)) }
        passages.ownerTexts += read.filter { $0.source.hasPrefix("Outgoing") }.map { String($0.text.prefix(charCap)) }
        return ["records": read.map { record($0, charLimit: charCap) }]
    }

    static func record(_ item: MailDraftWorkflow.Evidence, charLimit: Int = 1500) -> [String: Any] {
        let outgoing = item.source.hasPrefix("Outgoing")
        return ["kind": item.kind, "from": outgoing ? "owner" : "correspondent", "about": item.source, "text": String(item.text.prefix(charLimit))]
    }

    static func encode(_ picker: MailReplyPicker.Picker) -> [String: Any] {
        ["reply": picker.reply.rawValue, "questions": picker.questions.map {
            ["question": $0.question, "control": $0.control.rawValue, "options": $0.options, "quote": $0.quote]
        }]
    }

    static func decode(_ object: [String: Any]) throws -> MailAIOutcome {
        if let body = object["body"] as? String, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .draft(body) }
        if object["noReply"] as? Bool == true { return .noReply(object["reason"] as? String ?? "") }
        if let items = object["questions"] as? [[String: Any]] {
            let questions = items.compactMap { item -> MailReplyPicker.Question? in
                guard let question = item["question"] as? String, let control = (item["control"] as? String).flatMap(MailReplyPicker.Control.init),
                      let quote = item["quote"] as? String else { return nil }
                return .init(question: question, control: control, options: item["options"] as? [String] ?? [], quote: quote)
            }
            if !questions.isEmpty { return .questions(.init(reply: .needed, questions: questions)) }
        }
        if let note = object["note"] as? String, !note.isEmpty { return .note(note) }
        throw Failure(message: object["error"] as? String ?? "Banana couldn’t write that")
    }

}

#endif

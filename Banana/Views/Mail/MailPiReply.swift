#if !BANANA_PUBLIC
import Foundation

enum MailAIOutcome: Equatable {
    case draft(String)
    case questions(MailReplyPicker.Picker)
    case note(String)
    case noReply(String)

    func presentation(overnight: Bool) -> String {
        let prefix = overnight ? "overnight" : "manual"
        switch self {
        case .draft: return prefix + "DraftShown"
        case .questions: return prefix + "QuestionsShown"
        case .note: return prefix + "NoteShown"
        case .noReply: return prefix + "NoReplyShown"
        }
    }
}

enum MailAIThinking: String { case off, low }

struct MailAIFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct MailAIModel {
    var provider: String
    var modelId: String?
    var contextWindow: Int?
    var maxTokens: Int?
    var includeVoiceExemplars: Bool = true
    var generate: (String) async throws -> String

    func classify(_ request: [String: Any]) async throws -> String {
        var payload = request
        if provider == "mac-local", let modelId {
            payload["backend"] = provider
            payload["modelId"] = modelId
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try await generate(String(decoding: data, as: UTF8.self))
    }

    static func selecting(local: MailAIModel?, denied: MailModelResourceFailure?,
                          overnight: Bool, fallback: MailAIModel) -> MailAIModel {
        guard var local else { return fallback }
        if let denied {
            guard overnight else { return fallback }
            local.generate = { _ in throw denied }
        }
        return local
    }

    static func wrapping(_ generate: @escaping ([String: Any]) async throws -> String) -> MailAIModel {
        MailAIModel(provider: "apple-foundation", includeVoiceExemplars: false, generate: { raw in
            guard let request = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
                throw MailAIFailure(message: "Invalid model request")
            }
            return try await generate(request)
        })
    }
}

protocol MailModelResourceFailure: Error {}

enum MailPiReply {
    @MainActor
    final class AccessGate {
        private(set) var denied: Error?
        private let check: @MainActor () throws -> Void

        init(_ check: @escaping @MainActor () throws -> Void) {
            self.check = check
        }

        func generate(_ raw: String, using model: MailAIModel) async throws -> String {
            try verify()
            do {
                let answer = try await model.generate(raw)
                try verify()
                return answer
            } catch {
                if error is MailModelResourceFailure { denied = error }
                throw error
            }
        }

        func verify() throws {
            if let denied { throw denied }
            do {
                try check()
            } catch {
                denied = error
                throw error
            }
        }
    }

    typealias Failure = MailAIFailure

    struct Tools {
        var readThread: () async throws -> [MailDraftWorkflow.Evidence]
        var search: (String) async throws -> [MailDraftWorkflow.Evidence]
        var attachments: () async throws -> [MailDraftWorkflow.Evidence]
        var checkReply: (_ body: String, _ passages: [String]) throws -> Void
        var selectedText: String
        var calendar: ((_ name: String, _ arguments: [String: Any]) async throws -> String)? = nil
        var sanitizeReply: ((_ body: String, _ passages: [String]) throws -> String)? = nil
        var sanitizeReplyWithOwnerTexts: ((_ body: String, _ passages: [String], _ ownerTexts: [String]) throws -> String)? = nil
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

    static func normalizedSenderName(_ raw: String?) -> String? {
        MailVoiceReader.normalizedSenderName(raw)
    }

    final class Passages: @unchecked Sendable {
        private let lock = NSLock()
        private var _requested: [String] = []
        private var _ownerTexts: [String] = []
        private var _calendarAuthorized = false

        var requested: [String] {
            get { lock.withLock { _requested } }
            set { lock.withLock { _requested = newValue } }
        }

        var ownerTexts: [String] {
            get { lock.withLock { _ownerTexts } }
            set { lock.withLock { _ownerTexts = newValue } }
        }

        var calendarAuthorized: Bool {
            get { lock.withLock { _calendarAuthorized } }
            set { lock.withLock { _calendarAuthorized = newValue } }
        }

        var texts: [String] {
            get { lock.withLock { _requested } }
            set { lock.withLock { _requested = newValue } }
        }

        func appendCalendar(_ raw: String, authorizes: Bool) {
            lock.withLock {
                _requested.append(raw)
                if authorizes { _calendarAuthorized = true }
            }
        }

        func appendRecords(requested newRequested: [String], ownerTexts newOwnerTexts: [String]) {
            lock.withLock {
                _requested += newRequested
                _ownerTexts += newOwnerTexts
            }
        }

        func snapshot() -> (requested: [String], ownerTexts: [String], calendarAuthorized: Bool) {
            lock.withLock { (_requested, _ownerTexts, _calendarAuthorized) }
        }
    }

    private static let trailingSignoffPattern = #"(?i)(?:\n+|(?<=[.!?]) +)(?:best regards|kind regards|warm regards|regards|sincerely|best wishes|best|thanks again|thank you|thanks)[,!]?\s*\n[ \t]*[\p{L}][\p{L} .’'-]{0,60}\s*$|(?:\n+|(?<=[.!?]) +)(?:best regards|kind regards|warm regards|regards|sincerely|best wishes),[ \t]+[\p{L}][\p{L} .’'-]{0,60}\s*$"#
    private static let headerOrPlaceholderPattern = #"(?im)^\s*(?:subject|cc|bcc|to|from):|\[(?:your name|recipient name|insert [^\]]+)\]"#
    private static let unfinishedTailPattern = #"(?i)\b(?:at|to|on|in|from|by|under|inside|beside|with|about|of|for|through|near|into|over|behind|between|across|around|along|before|after|above|below|against|within|without)\s+(?:the|an|a)$"#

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
        if MailVoiceGate.hasMetaPreamble(cleaned) {
            throw Failure(message: "Write only the email body; omit any draft preamble.")
        }
        if MailVoiceGate.hasWordSaladLoop(cleaned) {
            throw Failure(message: "The reply repeats a phrase; rewrite it clearly.")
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
        if let missingLiteral = MailDraftPrompt.missingRequiredOwnerLiterals(in: cleaned, authorInstruction: authorInstruction) {
            throw Failure(message: missingLiteral)
        }
        try MailDraftPrompt.checkGroundingDetailed(in: cleaned, suppliedText: suppliedText,
                                                 authorInstruction: authorInstruction,
                                                 requestedPassages: requestedPassages)
        return cleaned
    }

    static func handle(_ raw: String, tools: Tools, passages: Passages, provider: String = "mac-local") async throws -> [String: Any] {
        let apple = provider == "apple-foundation"
        let recordCap = apple ? 3 : maxRecords
        let charCap = apple ? 500 : 1500
        guard let request = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let name = request["name"] as? String else { return ["error": "bad request"] }
        let arguments = request["arguments"] as? [String: Any] ?? [:]
        if calendarTools.contains(name) {
            guard let calendar = tools.calendar else { return ["error": "The calendar is unavailable. Do not claim or confirm specific free slots; if the owner's notes already give a day/time proposal or ask the recipient about their availability, draft that reply directly without blocking on ask_owner, otherwise ask the owner."] }
            do {
                let raw = try await calendar(name, arguments)
                guard let result = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
                    return ["error": "Banana couldn’t read the calendar."]
                }
                let authorizes = result["available"] as? Bool == true || !(result["windows"] as? [Any] ?? []).isEmpty
                passages.appendCalendar(raw, authorizes: authorizes)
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
                let state = passages.snapshot()
                do {
                    if let sanitizeWithContext = tools.sanitizeReplyWithContext {
                        let cleaned = try sanitizeWithContext(draft, state.requested, state.ownerTexts, state.calendarAuthorized)
                        return ["ok": true, "body": cleaned]
                    }
                    if let sanitizeWithOwner = tools.sanitizeReplyWithOwnerTexts {
                        let cleaned = try sanitizeWithOwner(draft, state.requested, state.ownerTexts)
                        return ["ok": true, "body": cleaned]
                    }
                    if let sanitize = tools.sanitizeReply {
                        let cleaned = try sanitize(draft, state.requested)
                        return ["ok": true, "body": cleaned]
                    }
                    try tools.checkReply(draft, state.requested)
                    return ["ok": true, "body": draft]
                } catch let failure as Failure {
                    return ["ok": false, "problem": failure.message]
                } catch let issue as MailDraftPrompt.GroundingIssue {
                    return ["ok": false, "problem": issue.message]
                } catch {
                    return ["ok": false, "problem": "The reply states a number, date, link, amount or commitment that is not in the email, the mail you read, or the owner's words."]
                }
            case "check_picker":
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
        passages.appendRecords(
            requested: read.map { String($0.text.prefix(charCap)) },
            ownerTexts: read.filter { $0.source.hasPrefix("Outgoing") }.map { String($0.text.prefix(charCap)) }
        )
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

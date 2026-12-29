#if !BANANA_PUBLIC
import Foundation
import GRDB

struct MailAIRun: Equatable {
    var outcome: MailAIOutcome
    var model: String?
    var thinking: MailAIThinking
    var tools: [String: Int] = [:]
    var voiceRegister: String? = nil
}

struct MailAIPicture: Equatable {
    var run: MailAIRun
    var noting = false

    static func named(_ state: String) -> MailAIPicture? {
        let picker = MailReplyPicker.Picker(reply: .needed, questions: [
            .init(question: "Cancel the Friday pickup too?", control: .yesNo, options: [], quote: ""),
            .init(question: "Which day works for the swap?", control: .pickOne,
                  options: ["Tuesday morning before the market opens", "Thursday after lunch"], quote: ""),
            .init(question: "Which address should they use?", control: .text, options: [], quote: ""),
        ])
        let tools = ["read_thread": 1, "check_reply": 1]
        switch state {
        case "ai-picker": return .init(run: .init(outcome: .questions(picker), model: "sample", thinking: .off, tools: tools))
        case "ai-note": return .init(run: .init(outcome: .note("They already paid the invoice on Monday."), model: "sample", thinking: .off))
        case "ai-noreply": return .init(run: .init(outcome: .noReply("A shipping notice; nothing to answer."), model: "sample", thinking: .off))
        case "ai-scheduling-draft":
            return .init(run: .init(outcome: .draft("2 PM works for me, Jane. See you at the design review!"),
                                    model: "sample", thinking: .off, tools: tools))
        case "ai-draft", "ai-draft-down":
            return .init(run: .init(outcome: .draft("Yes, please cancel Friday too. Thursday after lunch works for the swap."),
                                    model: "sample", thinking: .off, tools: tools), noting: state == "ai-draft-down")
        default: return nil
        }
    }
}

final class MailAIToolTally: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    func add(_ name: String) { lock.withLock { counts[name, default: 0] += 1 } }
    var snapshot: [String: Int] { lock.withLock { counts } }
}

enum MailAIDisplay: Equatable {
    case draft(String)
    case picker(MailReplyPicker.Picker)
    case line(String)

    static let noReplyDefault = "This email doesn’t need a reply."

    var isDraft: Bool { if case .draft = self { true } else { false } }

    init(_ outcome: MailAIOutcome) {
        switch outcome {
        case .draft(let text): self = .draft(text)
        case .questions(let picker): self = .picker(picker)
        case .note(let note): self = .line(note)
        case .noReply(let reason):
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            self = .line(trimmed.isEmpty ? Self.noReplyDefault : trimmed)
        }
    }
}

struct MailPickerForm: Equatable {
    let picker: MailReplyPicker.Picker
    var choices: [Int: [String]] = [:]
    var dates: [Int: Date] = [:]
    var texts: [Int: String] = [:]
    var other = ""

    init(_ picker: MailReplyPicker.Picker) { self.picker = picker }

    static let yes = "Yes", no = "No"

    func options(_ index: Int) -> [String] {
        let question = picker.questions[index]
        return question.control == .yesNo ? [Self.yes, Self.no] : question.options
    }

    func isChosen(_ option: String, at index: Int) -> Bool { choices[index]?.contains(option) == true }

    mutating func choose(_ option: String, at index: Int) {
        var current = choices[index] ?? []
        if picker.questions[index].control == .pickMany {
            if let at = current.firstIndex(of: option) { current.remove(at: at) } else { current.append(option) }
            let order = options(index)
            current.sort { (order.firstIndex(of: $0) ?? 0) < (order.firstIndex(of: $1) ?? 0) }
        } else {
            current = current == [option] ? [] : [option]
        }
        choices[index] = current.isEmpty ? nil : current
    }

    func answer(_ index: Int, formatDate: (Date) -> String = MailPickerForm.dateText) -> String? {
        switch picker.questions[index].control {
        case .yesNo, .pickOne, .pickMany:
            guard let chosen = choices[index], !chosen.isEmpty else { return nil }
            return chosen.joined(separator: ", ")
        case .dateTime:
            return dates[index].map(formatDate)
        case .amount, .text:
            let text = (texts[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
    }

    func answers(formatDate: (Date) -> String = MailPickerForm.dateText) -> [(MailReplyPicker.Question, String)] {
        picker.questions.indices.compactMap { index in answer(index, formatDate: formatDate).map { (picker.questions[index], $0) } }
    }

    var canWrite: Bool { !answers().isEmpty || !other.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func instruction(formatDate: (Date) -> String = MailPickerForm.dateText) -> String {
        var text = MailReplyPicker.instruction(answers(formatDate: formatDate))
        let extra = other.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty { text += (answers(formatDate: formatDate).isEmpty ? " " : "; ") + extra }
        return String(text.prefix(1000))
    }

    func summary(formatDate: (Date) -> String = MailPickerForm.dateText) -> String {
        var lines = answers(formatDate: formatDate).map { "\($0.0.question) → \($0.1)" }
        let extra = other.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty { lines.append(extra) }
        return lines.joined(separator: "\n")
    }

    static func dateText(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute())
    }
}

struct MailAIStoredOutcome: Codable, Equatable {
    struct Question: Codable, Equatable {
        var question: String
        var control: String
        var options: [String]
        var quote: String
    }
    enum Kind: String, Codable { case draft, questions, note, noReply }
    var kind: Kind
    var text: String
    var questions: [Question]
    var model: String?
    var thinking: String
    var tools: [String: Int]
    var anchor: String
    var voiceRegister: String?

    init(_ run: MailAIRun, anchor: String) {
        self.anchor = anchor
        model = run.model
        thinking = run.thinking.rawValue
        tools = run.tools
        voiceRegister = run.voiceRegister
        questions = []
        switch run.outcome {
        case .draft(let body): kind = .draft; text = body
        case .note(let note): kind = .note; text = note
        case .noReply(let reason): kind = .noReply; text = reason
        case .questions(let picker):
            kind = .questions; text = ""
            questions = picker.questions.map { .init(question: $0.question, control: $0.control.rawValue, options: $0.options, quote: $0.quote) }
        }
    }

    var run: MailAIRun? {
        let outcome: MailAIOutcome
        switch kind {
        case .draft: outcome = .draft(text)
        case .note: outcome = .note(text)
        case .noReply: outcome = .noReply(text)
        case .questions:
            let parsed = questions.compactMap { item in
                MailReplyPicker.Control(rawValue: item.control).map {
                    MailReplyPicker.Question(question: item.question, control: $0, options: item.options, quote: item.quote)
                }
            }
            guard !parsed.isEmpty, parsed.count == questions.count, parsed.count <= MailReplyPicker.maxQuestions,
                  parsed.allSatisfy({ !$0.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
            outcome = .questions(.init(reply: .needed, questions: parsed))
        }
        return MailAIRun(
            outcome: outcome,
            model: model,
            thinking: MailAIThinking(rawValue: thinking) ?? .off,
            tools: tools,
            voiceRegister: voiceRegister
        )
    }

    var data: Data? { try? JSONEncoder().encode(self) }
    static func decode(_ data: Data) -> MailAIStoredOutcome? { try? JSONDecoder().decode(Self.self, from: data) }
}

struct MailOvernightReview: Equatable, Identifiable, Sendable {
    enum Kind: Sendable { case questions, note }
    let record: MailOvernightRecord
    let kind: Kind
    let subject: String
    let preview: String
    let date: Int64

    var id: MailConversationID { record.conversation }
    var title: String { subject.isEmpty ? "(No subject)" : subject }

    static func actionTitle(replies: Int, notes: Int) -> String {
        if replies == 0 { return notes == 1 ? "Review note" : "Review \(notes) notes" }
        return replies == 1 ? "Answer a question" : "Answer questions for \(replies) replies"
    }

    @MainActor
    static func pending(in source: MailLiveSource, accounts: [String]) async throws -> [Self] {
        guard let scope = source.draftContext else { return [] }
        var items: [Self] = []
        for account in Set(accounts).sorted() {
            var cursor = ""
            let size = 32
            while source.canReviewOvernight(account: account, scope: scope) {
                try Task.checkCancellation()
                let page = try await source.overnightReviewPage(account: account, scope: scope, after: cursor, limit: size)
                guard let last = page.last else { break }
                let found = try await source.stores.index.read { db in
                    try page.compactMap { record -> Self? in
                        try Task.checkCancellation()
                        guard let stored = MailAIStoredOutcome.decode(record.payload), stored.anchor == record.anchor.message,
                              let run = stored.run,
                              let header = try MailOvernightDrafts.latestInboundHeader(record.conversation, in: db),
                              header.message == record.anchor.message else { return nil }
                        let kind: Kind, text: String
                        switch run.outcome {
                        case .questions(let picker):
                            guard let first = picker.questions.first else { return nil }
                            kind = .questions
                            text = first.question
                        case .note(let note):
                            kind = .note
                            text = note
                        default: return nil
                        }
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return nil }
                        return Self(record: record, kind: kind, subject: header.subject, preview: String(trimmed.prefix(180)), date: header.date)
                    }
                }
                items.append(contentsOf: found)
                guard page.count == size else { break }
                cursor = last.conversation.thread
            }
        }
        let connected = Set(accounts.filter { source.canReviewOvernight(account: $0, scope: scope) })
        return items.filter { connected.contains($0.id.account) }.sorted { $0.date > $1.date }
    }
}

struct MailAIFeedback: Equatable {
    struct Payload: Encodable, Equatable {
        var outcome: String
        var text: String
        var questions: [String]?
        var instruction: String?
        var answers: String?
        var model: String?
        var thinking: String
        var tools: [String: Int]
        var overnight: Bool
    }

    var run: MailAIRun
    var instruction: String?
    var answers: String?
    var overnight = false

    static let page = "mail"

    var payload: Payload {
        let kind: String, text: String
        var questions: [String]?
        switch run.outcome {
        case .draft(let body): kind = "draft"; text = body
        case .note(let note): kind = "note"; text = note
        case .noReply(let reason): kind = "noReply"; text = reason
        case .questions(let picker):
            kind = "questions"; questions = picker.questions.map(\.question); text = questions?.joined(separator: "\n") ?? ""
        }
        let words = instruction?.trimmingCharacters(in: .whitespacesAndNewlines)
        let given = answers?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Payload(outcome: kind, text: text, questions: questions, instruction: words?.isEmpty == false ? words : nil,
                       answers: given?.isEmpty == false ? given : nil, model: run.model, thinking: run.thinking.rawValue,
                       tools: run.tools, overnight: overnight)
    }

    var facts: [String: ProblemReport.Value] {
        let payload = payload
        var facts: [String: ProblemReport.Value] = [
            "outcome": .text(payload.outcome), "thinking": .text(payload.thinking), "overnight": .flag(overnight),
            "tools": .number(Double(run.tools.values.reduce(0, +))),
        ]
        if let model = run.model { facts["model"] = .text(model) }
        return facts
    }

    func rating(_ rating: ProblemReport.Rating) -> ProblemReport {
        ProblemReport(kind: .rating, rating: rating, page: Self.page, context: facts)
    }

    func report(note: String) -> ProblemReport {
        var context = facts
        context["rating"] = .text(ProblemReport.Rating.down.rawValue)
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return ProblemReport(kind: .problem, page: Self.page, note: trimmed.isEmpty ? nil : trimmed, context: context,
                             attachments: [ProblemReport.Attachment.json(.ai, payload)].compactMap { $0 })
    }
}
#endif

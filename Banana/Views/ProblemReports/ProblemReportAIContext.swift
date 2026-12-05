#if BANANA_AI
import SwiftUI

/// An answer as a report carries it: the prompt before it, the answer, the conversation up to it
/// and the tool calls made in it. For an eval case (tools/reports/ai_case.py).
struct AssistantAnswerReport: Encodable {
    struct Message: Encodable { var role: String; var text: String }
    var conversation: String?
    var model: String?
    var prompt: String?
    var answer: String
    var messages: [Message]
}

extension ProblemReportPageContext {
    /// The answer `id`, or the newest one. `rating` is "down" for a 👎.
    @MainActor
    static func assistant(answer id: String? = nil, rating: String? = nil) -> ProblemReportPageContext? {
        let store = AssistantStore.shared
        guard let turn = ReportedAssistantTurn.select(store.messages, answerID: id) else { return nil }
        let report = AssistantAnswerReport(
            conversation: store.selected, model: store.modelName,
            prompt: turn.prompt, answer: turn.answer,
            messages: [.init(role: "user", text: turn.prompt), .init(role: "assistant", text: turn.answer)])
        var context: [String: ProblemReport.Value] = ["answerId": .text(turn.id)]
        if let rating { context["rating"] = .text(rating) }
        if let model = store.modelName { context["model"] = .text(model) }
        return ProblemReportPageContext(row: .fixed("Prompt and answer"), context: context,
                                        attachments: { [ProblemReport.Attachment.json(.ai, report)].compactMap { $0 } })
    }
}

/// A quiet 👍 / 👎 under an answer. 👍 is counted; 👎 opens Report a problem with the answer.
struct AnswerRating: View {
    let messageID: String
    @State private var rated: ProblemReport.Rating?

    var body: some View {
        HStack(spacing: DS.Space.s) {
            button(.up, "hand.thumbsup", "Good answer")
            button(.down, "hand.thumbsdown", "Bad answer")
        }
        .font(.caption)
        .foregroundStyle(DS.Palette.quietText)
    }

    private func button(_ rating: ProblemReport.Rating, _ symbol: String, _ label: String) -> some View {
        Button {
            rated = rating
            ProblemReporter.shared.rate(rating)
            if rating == .down {
                ProblemReportCenter.shared.open(context: ProblemReportPageContext.assistant(answer: messageID, rating: "down"), page: .assistant)
            }
        } label: {
            Image(systemName: rated == rating ? symbol + ".fill" : symbol)
                #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                #endif
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .accessibilityAddTraits(rated == rating ? .isSelected : [])
        .accessibilityIdentifier("assistant.rate.\(rating.rawValue)")
    }
}
#endif

#if BANANA_AI
import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

struct AssistantAnswerReport: Encodable {
    struct Message: Encodable { var role: String; var text: String }
    var conversation: String?
    var model: String?
    var prompt: String?
    var answer: String
    var messages: [Message]
}

extension ProblemReportPageContext {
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

struct AnswerRating: View {
    let messageID: String
    var answerText: String? = nil
    let canBranch: Bool
    let branchDisabled: Bool
    let branch: () -> Void
    @State private var rated: ProblemReport.Rating?
    @State private var copied = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            if let answerText, !answerText.isEmpty {
                Button {
                    copyToClipboard(answerText)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    actionIcon(copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(copied ? "Copied" : "Copy answer")
                .accessibilityIdentifier("assistant.copy.\(messageID)")
                #if os(macOS)
                .help(copied ? "Copied" : "Copy")
                #endif
            }
            button(.up, "hand.thumbsup", "Good answer")
            button(.down, "hand.thumbsdown", "Bad answer")
            if canBranch {
                Button(action: branch) { actionIcon("arrow.triangle.branch") }
                    .buttonStyle(.borderless)
                    .disabled(branchDisabled)
                    .accessibilityLabel("New chat from here")
                    .accessibilityIdentifier("assistant.branch.\(messageID)")
                    #if os(macOS)
                    .help("New chat from here")
                    #endif
            }
        }
        .font(.caption)
        .foregroundStyle(DS.Palette.quietText)
        #if os(macOS)
        .opacity(hovering || rated != nil || copied ? 0.95 : 0.65)
        .onHover { hovering = $0 }
        .padding(.top, 2)
        #endif
    }

    private func copyToClipboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #elseif os(iOS)
        UIPasteboard.general.string = text
        #endif
    }

    private func button(_ rating: ProblemReport.Rating, _ symbol: String, _ label: String) -> some View {
        Button {
            rated = rating
            ProblemReporter.shared.rate(rating)
            if rating == .down {
                ProblemReportCenter.shared.open(context: ProblemReportPageContext.assistant(answer: messageID, rating: "down"), page: .assistant)
            }
        } label: {
            actionIcon(rated == rating ? symbol + ".fill" : symbol)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .accessibilityAddTraits(rated == rating ? .isSelected : [])
        .accessibilityIdentifier("assistant.rate.\(rating.rawValue)")
        #if os(macOS)
        .help(label)
        #endif
    }

    private func actionIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            #if os(iOS)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            #else
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            #endif
    }
}
#endif

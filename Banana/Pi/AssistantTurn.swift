#if BANANA_AI
import Foundation

struct AssistantMessageVisibility<Message> {
    private let all: [Message]
    private let unrestricted: [Message]

    init(_ messages: [Message], requiresBodyAccess: (Message) -> Bool) {
        all = messages
        unrestricted = messages.contains(where: requiresBodyAccess)
            ? messages.filter { !requiresBodyAccess($0) } : messages
    }

    func visible(bodyAllowed: Bool) -> [Message] {
        bodyAllowed ? all : unrestricted
    }
}

enum AssistantTurn {
    static func currentReply<Message: ReportConversationMessage>(
        in messages: [Message], hasPresentation: (Message) -> Bool
    ) -> Message? {
        guard let request = messages.lastIndex(where: { $0.role == "user" }) else { return nil }
        return messages[(request + 1)...].last {
            $0.role == "assistant" || $0.role == "error" || hasPresentation($0)
        }
    }
}

enum AssistantSearchScope: Equatable {
    case all, notes, plan

    init(_ section: String?) throws {
        switch section {
        case nil: self = .all
        case AppSection.notes.rawValue: self = .notes
        case AppSection.plan.rawValue: self = .plan
        default: throw AssistantFailure(message: "Choose a supported search location.")
        }
    }

    func includes(_ section: AppSection) -> Bool {
        switch self {
        case .all: true
        case .notes: section == .notes
        case .plan: section == .plan
        }
    }
}

#if BANANA_FEATURE_VOICE
enum AssistantSpokenResult {
    static func arrived<Message: ReportConversationMessage>(
        input: String, prompt: String, previous: String?, messages: [Message]
    ) throws -> Bool {
        try Task.checkCancellation()
        guard !input.isEmpty, input != previous, !prompt.isEmpty else { throw VoiceFailure.answer }
        guard let user = messages.last(where: { $0.role == "user" }), user.id != previous else { return false }
        guard user.id == input, user.text == prompt else { throw VoiceFailure.changed }
        return true
    }

    static func resolve<Message: ReportConversationMessage>(
        prompt: String, previous: String?, messages: [Message],
        workspace: AssistantWorkspaceState?, previousWorkspace: AssistantWorkspaceState?,
        answer: (Message) throws -> String?, visual: () -> String?
    ) throws -> String {
        try Task.checkCancellation()
        guard !prompt.isEmpty, let index = messages.lastIndex(where: { $0.role == "user" }),
              messages[index].id != previous, messages[index].text == prompt else { throw VoiceFailure.answer }
        if workspace?.hasNewProposal(for: prompt, since: previousWorkspace) == true {
            return "There’s a proposal to review."
        }
        let replies = messages.dropFirst(index + 1)
        for message in replies.reversed() {
            guard message.role != "error" else { throw VoiceFailure.answer }
            if let text = try answer(message) { return text }
        }
        guard !replies.isEmpty, replies.allSatisfy({ $0.role == "activity" }),
              messages[..<index].last(where: { $0.role == "user" })?.id == previous,
              workspace?.allActions.isEmpty != false,
              let result = visual(), !result.isEmpty else { throw VoiceFailure.answer }
        return result
    }
}
#endif
#endif

import Foundation

enum AssistantSubmission: Equatable {
    case accepted, review, blocked

    static func spokenReceipt(_ raw: String, admitted: (String) -> Void = { _ in }) throws -> Self {
        struct Receipt: Decodable {
            var submissionId: String?
            var reviewRequired: Bool?
            var userMessageId: String?
        }
        let receipt = try JSONDecoder().decode(Receipt.self, from: Data(raw.utf8))
        if receipt.reviewRequired == true, receipt.submissionId == nil, receipt.userMessageId == nil { return .review }
        if let id = receipt.submissionId, !id.isEmpty, receipt.reviewRequired != true {
            if let message = receipt.userMessageId, !message.isEmpty { admitted(message) }
            return .accepted
        }
        throw AssistantFailure(message: "Couldn’t confirm the voice request. Check the conversation before trying again.")
    }
}

struct AssistantSpokenLifetime {
    private(set) var session: UInt64 = 0
    private(set) var revision: UInt64 = 0
    private(set) var admittedInput: String?

    func current(in session: UInt64) -> UInt64? {
        self.session == session ? revision : nil
    }

    mutating func admit(_ input: String, for revision: UInt64) {
        guard self.revision == revision, !input.isEmpty else { return }
        admittedInput = input
    }

    mutating func interrupt(in session: UInt64, currentInput: String? = nil) -> UInt64? {
        guard self.session == session else { return nil }
        if let admittedInput, admittedInput != currentInput { return nil }
        admittedInput = nil
        revision &+= 1
        return revision
    }

    func canStop(_ input: String, in session: UInt64, currentInput: String?) -> Bool {
        self.session == session && admittedInput == nil && currentInput == input
    }

    mutating func invalidate() {
        admittedInput = nil
        session &+= 1
        revision &+= 1
    }
}

struct AssistantVoiceContext: Hashable {
    let owner: String?
    let conversation: String?
    let scope: String

    func dictation(_ transcript: String, current: Self, original: String, composer: String, appendConfirmed: Bool = false) -> String? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard current == self, appendConfirmed || original.utf16.elementsEqual(composer.utf16), !text.isEmpty else { return nil }
        return composer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : "\(composer) \(text)"
    }

    func review(_ transcript: String, current: Self, composer: String) -> String? {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard conversation != nil, current == self, composer.isEmpty, !text.isEmpty else { return nil }
        return text
    }
}

struct AssistantPendingInput: Codable, Equatable {
    let conversation: String
    let text: String
    let requestId: String
    let spoken: Bool?

    struct Interruption: Equatable {
        let conversation: String
        let requestId: String

        func discard(at url: URL) throws {
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)),
                  try AssistantPendingInput.load(at: url).interruption == self else { return }
            try FileManager.default.removeItem(at: url)
        }
    }

    var interruption: Interruption? {
        spoken == true ? Interruption(conversation: conversation, requestId: requestId) : nil
    }

    static func load(at url: URL) throws -> Self {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

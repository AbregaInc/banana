import Foundation

enum AssistantSubmission: Equatable {
    case accepted, review, blocked

    static func spokenReceipt(_ raw: String) throws -> Self {
        struct Receipt: Decodable {
            var submissionId: String?
            var reviewRequired: Bool?
        }
        let receipt = try JSONDecoder().decode(Receipt.self, from: Data(raw.utf8))
        if receipt.reviewRequired == true, receipt.submissionId == nil { return .review }
        if let id = receipt.submissionId, !id.isEmpty, receipt.reviewRequired != true { return .accepted }
        throw AssistantFailure(message: "Couldn’t confirm the voice request. Check the conversation before trying again.")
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

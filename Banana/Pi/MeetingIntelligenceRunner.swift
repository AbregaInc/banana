#if BANANA_FEATURE_VOICE
#if BANANA_AI && BANANA_MODULE_NOTES
import Foundation

@MainActor
enum MeetingIntelligenceRunner {
    static func summarize(note: VoiceNote) async throws -> MeetingSummary {
        try await PerformanceTelemetry.shared.measure(.meetingSummary) {
            try await MeetingIntelligence.summarize(note: note, generate: generate)
        }
    }

    static func answer(question: String, priorQuestion: String? = nil, note: VoiceNote) async throws -> MeetingIntelligence.GroundedAnswer {
        #if os(macOS)
        let usingLocalMLX = MacLocalInference.shared.resolvedConfiguration().map { MacLocalInference.shared.memoryAllows($0) } ?? false
        #else
        let usingLocalMLX = false
        #endif
        return try await PerformanceTelemetry.shared.measure(.meetingAnswer, success: { result in
            result.isUnsupported ? "abstained" : "success"
        }) {
            try await MeetingIntelligence.answer(
                question: question,
                priorQuestion: priorQuestion,
                note: note,
                verifyWithGate: !usingLocalMLX,
                generate: generate
            )
        }
    }

    private static func generate(_ request: String) async throws -> String {
        #if os(macOS)
        if let local = MacLocalInference.shared.resolvedConfiguration(),
           MacLocalInference.shared.memoryAllows(local),
           var dict = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any] {
            dict["backend"] = "mac-local"
            dict["modelId"] = local.modelId
            let patched = String(decoding: try JSONSerialization.data(withJSONObject: dict), as: UTF8.self)
            return try await MacLocalInference.shared.generate(patched)
        }
        #endif
        return try await AppleFoundationModel.generate(request)
    }
}
#endif
#endif

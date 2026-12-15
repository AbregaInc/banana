#if BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
import Foundation
#if canImport(FluidAudio)
import FluidAudio
#endif

protocol Diarizer {
    var isAvailable: Bool { get }
    func diarize(fileURL: URL, progress: (@Sendable (Double) -> Void)?) async throws -> [SpeakerTurn]
}

struct DefaultDiarizer: Diarizer {
    var isAvailable: Bool { false }
    func diarize(fileURL: URL, progress: (@Sendable (Double) -> Void)?) async throws -> [SpeakerTurn] { [] }
}

enum SpeakerLabelling {
    private static let key = "transcriptSpeakerLabels"

    static var available: Bool {
        #if canImport(FluidAudio)
        return true
        #else
        return false
        #endif
    }

    static var enabled: Bool {
        get { available && UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static var diarizer: Diarizer {
        #if canImport(FluidAudio)
        if enabled { return FluidDiarizer() }
        #endif
        return DefaultDiarizer()
    }
}

#if canImport(FluidAudio)
struct FluidDiarizer: Diarizer {
    var isAvailable: Bool { true }

    func diarize(fileURL: URL, progress: (@Sendable (Double) -> Void)?) async throws -> [SpeakerTurn] {
        try await FluidDiarizerHost.shared.diarize(fileURL, progress: progress)
    }
}

private actor FluidDiarizerHost {
    static let shared = FluidDiarizerHost()
    private var manager: OfflineDiarizerManager?

    func diarize(_ url: URL, progress: (@Sendable (Double) -> Void)?) async throws -> [SpeakerTurn] {
        try Task.checkCancellation()
        let manager = self.manager ?? OfflineDiarizerManager()
        try await manager.prepareModels()
        self.manager = manager
        try Task.checkCancellation()
        let result = try await manager.process(url) { done, total in
            progress?(total > 0 ? Double(done) / Double(total) : 0)
        }
        return Diarization.turns(result.segments.map {
            (speaker: $0.speakerId, start: TimeInterval($0.startTimeSeconds), end: TimeInterval($0.endTimeSeconds))
        })
    }
}
#endif
#endif

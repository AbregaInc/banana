import Foundation
import WatchConnectivity

@MainActor
final class WatchPhoneRemote: ObservableObject {
    static let shared = WatchPhoneRemote()

    @Published private(set) var isActive = false
    @Published private(set) var title = ""
    @Published private(set) var podcast = ""
    @Published private(set) var isPlaying = false
    @Published private(set) var speed: Double = 1
    @Published private(set) var isRecordingNote = false

    func update(from context: [String: Any]) {
        if let rec = context["noteRecording"] as? Bool, rec != isRecordingNote {
            isRecordingNote = rec
        }
        guard let active = context["npActive"] as? Bool else { return }
        if active != isActive { isActive = active }
        let newTitle = context["npTitle"] as? String ?? ""
        if newTitle != title { title = newTitle }
        let newPodcast = context["npPodcast"] as? String ?? ""
        if newPodcast != podcast { podcast = newPodcast }
        let newPlaying = context["npPlaying"] as? Bool ?? false
        if newPlaying != isPlaying { isPlaying = newPlaying }
        let newSpeed = context["npSpeed"] as? Double ?? 1
        if newSpeed != speed { speed = newSpeed }
    }

    func cycleSpeed() {
        let next = PlaybackSpeeds.next(after: speed)
        guard WCSession.default.isReachable else { return }
        WCSession.default.sendMessage(["cmd": "speed", "speed": next], replyHandler: nil, errorHandler: nil)
        speed = next
    }

    #if DEBUG
    func debugSeedNowPlaying() {
        isActive = true
        title = "How to Build a Better Week Without Burning Out"
        podcast = "The Knowledge Project"
        isPlaying = true
    }
    #endif

    @discardableResult
    func send(_ command: String, parent: DiagnosticTraceContext? = nil) -> Bool {
        guard WCSession.default.isReachable else { return false }
        var message: [String: Any] = ["cmd": command]
        if let parent { message["traceparent"] = parent.traceparent }
        WCSession.default.sendMessage(message, replyHandler: nil, errorHandler: nil)
        return true
    }
}

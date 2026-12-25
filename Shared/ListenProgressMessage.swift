import Foundation
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

struct ListenProgressMessage: Equatable, Sendable {
    static let type = "listenProgress"

    let episodeID: String
    let position: Double
    let duration: Double
    let completed: Bool
    let at: Date

    init(
        episodeID: String,
        position: Double,
        duration: Double,
        completed: Bool,
        at: Date = Date()
    ) {
        self.episodeID = episodeID
        self.position = position
        self.duration = duration
        self.completed = completed
        self.at = at
    }

    init?(userInfo: [String: Any]) {
        guard (userInfo["type"] as? String) == Self.type,
              let episodeID = userInfo["episodeID"] as? String else {
            return nil
        }
        self.episodeID = episodeID
        self.position = userInfo["position"] as? Double ?? 0
        self.duration = userInfo["duration"] as? Double ?? 0
        self.completed = userInfo["completed"] as? Bool ?? false
        self.at = Date(timeIntervalSince1970: userInfo["at"] as? TimeInterval ?? 0)
    }

    var userInfo: [String: Any] {
        [
            "type": Self.type,
            "episodeID": episodeID,
            "position": position,
            "duration": duration,
            "completed": completed,
            "at": at.timeIntervalSince1970,
        ]
    }

    #if canImport(WatchConnectivity)
    func transfer() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        WCSession.default.transferUserInfo(userInfo)
    }
    #endif
}

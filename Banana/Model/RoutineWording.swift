import Foundation

enum RoutineWording {
    enum Level: String { case auto, nudge, manual }

    static func label(_ level: Level) -> String {
        switch level {
        case .auto: return "Auto"
        case .nudge: return "Scheduled"
        case .manual: return "Manual"
        }
    }

    static func sentence(_ level: Level) -> String {
        switch level {
        case .auto:
            return "Starts by itself."
        case .nudge:
            return "Shows on your plan at its time and starts when you press Start, there or in Routines. An app can\u{2019}t start audio by itself in the middle of the day."
        case .manual:
            return "Starts when you press Start: in Routines, or from Plan\u{2019}s menu."
        }
    }

    static func plays(episode: String?, music: Bool, slot: Bool) -> String? {
        if let episode { return "Plays \u{201C}\(episode)\u{201D}" }
        if music { return "Plays its music" }
        if slot { return "Plays its wake audio" }
        return nil
    }

    static func sheetFooter(sourceLabel: String) -> String {
        guard sourceLabel == "Not set" else { return sourceLabel }
        return "A starter routine. Edit it or switch it off in Routines."
    }

    static let nothingToPlay = "Nothing to play yet: add a show or music to it."
}

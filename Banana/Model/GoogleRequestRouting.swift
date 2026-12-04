import Foundation

enum GoogleRequestRouting {

    static func calendarID(fromRequestURL url: URL) -> String? {
        let parts = url.pathComponents
        guard let index = parts.firstIndex(of: "calendars"), index + 1 < parts.count else { return nil }
        let raw = parts[index + 1]
        return raw.removingPercentEncoding ?? raw
    }
}

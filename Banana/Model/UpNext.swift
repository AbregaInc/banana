import Foundation

enum UpNext {
    static func isCandidate(time: Date?, pending: Bool, now: Date) -> Bool {
        guard pending, let time else { return false }
        return time > now
    }
}

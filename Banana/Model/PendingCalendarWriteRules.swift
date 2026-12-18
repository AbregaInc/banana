import Foundation

enum PendingWriteState: String, Codable, Sendable {
    case writing
    case awaitingReadBack
    case failed
}

enum PendingCalendarWriteRules {
    static let readBackGraceInterval: TimeInterval = 5 * 60

    static func showsSyncIndicator(state: PendingWriteState) -> Bool {
        state == .writing
    }

    static func shouldExpire(state: PendingWriteState,
                             createdAt: Date,
                             eventStart: Date,
                             calendarID: String?,
                             coveredRange: (start: Date, end: Date)?,
                             coveredCalendarIDs: Set<String>?,
                             readWasComplete: Bool,
                             now: Date) -> Bool {
        guard hasOutlivedReadBack(state: state, createdAt: createdAt, now: now) else { return false }
        if let coveredRange {
            guard eventStart >= coveredRange.start && eventStart < coveredRange.end else { return false }
        }
        if let coveredCalendarIDs {
            if let calendarID {
                guard coveredCalendarIDs.contains(calendarID) else { return false }
            } else {
                guard readWasComplete else { return false }
            }
        } else {
            guard readWasComplete else { return false }
        }
        return true
    }

    static func hasOutlivedReadBack(state: PendingWriteState,
                                    createdAt: Date,
                                    now: Date) -> Bool {
        state == .awaitingReadBack && now.timeIntervalSince(createdAt) > readBackGraceInterval
    }

    static func signature(title: String, start: Date) -> String {
        let minute = (start.timeIntervalSinceReferenceDate / 60).rounded(.down)
        return "\(title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())|\(minute)"
    }

    static func shouldRetire(state: PendingWriteState,
                             remoteID: String?,
                             signature: String,
                             confirmedRemoteIDs: Set<String>,
                             confirmedSignatures: Set<String>) -> Bool {
        guard state == .awaitingReadBack else { return false }
        if let remoteID { return confirmedRemoteIDs.contains(remoteID) }
        return confirmedSignatures.contains(signature)
    }

    static let requeued = "requeued"

    static func requeuesStoredFailure(state: PendingWriteState, status: String?, lastError: String?,
                                      retriesSafely: Bool, isTemporary: (String) -> Bool) -> Bool {
        guard state == .failed, status == nil, retriesSafely, let lastError else { return false }
        return isTemporary(lastError)
    }

    static func stateAfterRelaunch(state: PendingWriteState, retriesSafely: Bool) -> PendingWriteState {
        state == .writing && !retriesSafely ? .failed : state
    }
}

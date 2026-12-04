#if BANANA_MODULE_WORKOUTS
import Foundation

struct WorkoutRevertRequest: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var sessionID: UUID
    var editedAt: Date
    var askedAt: Date

    static let lifetime: TimeInterval = 7 * 24 * 60 * 60
    func isLive(at now: Date) -> Bool { now.timeIntervalSince(askedAt) < Self.lifetime }
}

enum WorkoutEdits {
    static func sameRecording(_ a: FitnessSessionSummary, _ b: FitnessSessionSummary) -> Bool {
        abs(a.start.timeIntervalSince(b.start)) < 1
            && abs((a.end ?? a.start).timeIntervalSince(b.end ?? b.start)) < 1
            && a.sampleCount == b.sampleCount
            && a.poolLengthMeters == b.poolLengthMeters
    }

    enum Keeping: Equatable {
        case nothing
        case keepOriginal
        case dropOriginal
        case markEdited
    }

    static func keeping(local: FitnessSessionSummary?, incoming: FitnessSessionSummary,
                        original: FitnessSessionSummary?, replacesRecording: Bool) -> Keeping {
        if let original {
            guard incoming.edit == nil else { return .nothing }
            return sameRecording(original, incoming) ? .dropOriginal : .markEdited
        }
        guard let edit = incoming.edit, let local, replacesRecording,
              local.edit == nil, edit.describes(local) else { return .nothing }
        return .keepOriginal
    }

    static func healthMustFollow(local: FitnessSessionSummary?, incoming: FitnessSessionSummary,
                                 recordingArrived: Bool) -> Bool {
        guard let local, recordingArrived else { return false }
        return !sameRecording(local, incoming)
    }

    struct Span: Codable, Equatable, Sendable {
        var start: Date
        var end: Date
    }

    static func noting(_ span: Span, for id: UUID, in pending: [String: Span]) -> [String: Span] {
        var pending = pending
        if pending[id.uuidString] == nil { pending[id.uuidString] = span }
        return pending
    }

    static func shouldRevert(_ request: WorkoutRevertRequest, summary: FitnessSessionSummary?,
                             hasOriginal: Bool, now: Date) -> Bool {
        guard request.isLive(at: now), hasOriginal, let edit = summary?.edit else { return false }
        return edit.editedAt == request.editedAt
    }

    static func adding(_ request: WorkoutRevertRequest, to list: [WorkoutRevertRequest],
                       now: Date) -> [WorkoutRevertRequest] {
        var kept = list.filter { $0.isLive(at: now) && $0.sessionID != request.sessionID }
        kept.append(request)
        return Array(kept.suffix(20))
    }
}
#endif

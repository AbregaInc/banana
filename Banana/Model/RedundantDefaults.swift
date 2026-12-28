import Foundation

enum RedundantDefaults {
    struct Candidate: Equatable, Sendable {
        var id: UUID
        var kind: String
        var untouched: Bool
        var order: Int64?
        var answeredSignedOut = false
    }

    static func ids(among candidates: [Candidate]) -> Set<UUID> {
        let accountKinds = Set(candidates.filter { !$0.answeredSignedOut }.map(\.kind))
        let replaced = Set(candidates.filter { $0.answeredSignedOut && accountKinds.contains($0.kind) }.map(\.id))
        return replaced.union(yielding(among: candidates.filter { !replaced.contains($0.id) }))
    }

    private static func yielding(among candidates: [Candidate]) -> Set<UUID> {
        func position(_ candidate: Candidate) -> (Int64, String) { (candidate.order ?? .max, candidate.id.uuidString) }
        var redundant: Set<UUID> = []
        for candidate in candidates where candidate.untouched || candidate.answeredSignedOut {
            let yields = candidates.contains { other in
                guard other.id != candidate.id, other.kind == candidate.kind else { return false }
                return !(other.untouched || other.answeredSignedOut) || position(other) < position(candidate)
            }
            if yields { redundant.insert(candidate.id) }
        }
        return redundant
    }
}

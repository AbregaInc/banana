import Foundation

enum RedundantDefaults {
    struct Candidate: Equatable, Sendable {
        var id: UUID
        var kind: String
        var untouched: Bool
        var order: Int64?
    }

    static func ids(among candidates: [Candidate]) -> Set<UUID> {
        func position(_ candidate: Candidate) -> (Int64, String) { (candidate.order ?? .max, candidate.id.uuidString) }
        var redundant: Set<UUID> = []
        for candidate in candidates where candidate.untouched {
            let yields = candidates.contains { other in
                guard other.id != candidate.id, other.kind == candidate.kind else { return false }
                return !other.untouched || position(other) < position(candidate)
            }
            if yields { redundant.insert(candidate.id) }
        }
        return redundant
    }
}

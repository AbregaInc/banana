import Foundation

struct ReachabilityJournal: Equatable, Sendable {
    private(set) var reachable: Bool?
    private(set) var reason: String?

    static func saysNothing(_ error: Error?) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    mutating func note(reachable next: Bool, reason nextReason: String? = nil, peer: String) -> String? {
        let heldReason = next ? nil : nextReason
        guard reachable != next || reason != heldReason else { return nil }
        reachable = next
        reason = heldReason
        if next { return "\(peer) reachable" }
        return "\(peer) not reachable" + (heldReason.map { ": \($0)" } ?? "")
    }
}

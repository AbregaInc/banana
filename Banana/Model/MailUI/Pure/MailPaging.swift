#if !BANANA_PUBLIC
import Foundation

struct MailSearchTravel: Equatable, Sendable {
    private(set) var tucked = false
    private var last: Double?
    private var travel = 0.0

    mutating func begin(at offset: Double, alreadyTucked: Bool) {
        tucked = alreadyTucked
        last = max(0, offset)
        travel = 0
    }

    mutating func move(to offset: Double, maximum: Double) -> Bool? {
        guard let previous = last, offset.isFinite, maximum.isFinite else { return nil }
        let position = max(0, min(offset, maximum))
        last = position
        let delta = position - min(previous, maximum)
        if position < 5 || delta < 0 {
            travel = 0
            if tucked { tucked = false; return false }
        } else if !tucked {
            travel += delta
            if travel >= 56 { tucked = true; return true }
        }
        return nil
    }
}

enum MailPaging {

    static func bottomOverlayInset(viewBottom: Double, safeBottom: Double, overlayBottom: Double, overlayHeight: Double) -> Double {
        max(0, viewBottom - min(safeBottom, overlayBottom - max(0, overlayHeight)))
    }

    static let minimumLead = 30

    static func lead(screenRows: Int) -> Int { max(screenRows, minimumLead) }

    enum Edge: Equatable, Sendable {
        case idle
        case asked
        case failed
    }

    struct State: Equatable, Sendable {
        var firstVisible: Int
        var lastVisible: Int
        var screenRows: Int
        var loaded: Int
        var reading: Int
        var limit: Int
        var inFlight: Bool
        var hasMore: Bool
        var isSlid: Bool
        var edge: Edge
        var cap: Int = MailTuning.listCap
        var step: Int = MailTuning.listStep
    }

    enum Request: Equatable, Sendable {
        case none
        case grow(limit: Int)
        case slideOlder(keepingFrom: Int)
        case slideNewer
        case askEdge
    }

    static func decide(_ state: State) -> Request {
        guard !state.inFlight, state.loaded > 0 else { return .none }
        let lead = lead(screenRows: state.screenRows)
        if state.isSlid, state.firstVisible <= lead { return .slideNewer }
        let left = state.loaded - 1 - state.lastVisible
        guard left <= lead, state.hasMore else { return .none }
        if state.reading < state.limit { return state.edge == .idle ? .askEdge : .none }
        if state.limit < state.cap { return .grow(limit: min(state.cap, state.limit + state.step)) }
        let keep = state.firstVisible - state.cap / 2
        return keep > 0 ? .slideOlder(keepingFrom: keep) : .none
    }

    enum Status: Equatable, Sendable {
        case hidden
        case loading
        case end
        case failed
    }

    static func status(loaded: Int, hasMore: Bool, loading: Bool, failed: Bool, hasPaged: Bool) -> Status {
        guard loaded > 0 else { return .hidden }
        if failed { return .failed }
        if loading { return .loading }
        if hasMore { return .hidden }
        return hasPaged ? .end : .hidden
    }
}

#endif

import Foundation

struct HLC: Hashable, Comparable, Sendable, CustomStringConvertible {
    let ms: Int64
    let counter: Int
    let device: String

    static let counterLimit = 0xFFFF

    init(ms: Int64, counter: Int = 0, device: String) {
        self.ms = max(0, min(ms, 9_999_999_999_999))
        self.counter = max(0, min(counter, Self.counterLimit))
        self.device = device
    }

    init?(_ text: String) {
        let parts = text.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 13, parts[1].count == 4,
              let ms = Int64(parts[0]), let counter = Int(parts[1], radix: 16) else { return nil }
        self.ms = ms
        self.counter = counter
        self.device = String(parts[2])
    }

    var text: String {
        let msText = String(ms)
        let counterText = String(counter, radix: 16)
        return String(repeating: "0", count: max(0, 13 - msText.count)) + msText + "."
            + String(repeating: "0", count: max(0, 4 - counterText.count)) + counterText + "." + device
    }

    var description: String { text }

    static func < (lhs: HLC, rhs: HLC) -> Bool { lhs.text < rhs.text }

    fileprivate func isBefore(_ other: HLC) -> Bool {
        (ms, counter) < (other.ms, other.counter)
    }

    static func fixed(_ ms: Int64, device: String) -> HLC { HLC(ms: ms, counter: 0, device: device) }
}

struct HLCState: Codable, Equatable, Sendable {
    var lastIssued: String?
    var maxSeen: String?
    var maxFromService: String?
    var offset: Int64 = 0
}

struct HLCClock: Sendable {
    let device: String
    private(set) var state: HLCState

    static let offsetTolerance: Int64 = 30_000

    init(device: String, state: HLCState = HLCState()) {
        self.device = device
        self.state = state
    }

    static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded(.down)) }

    mutating func issue(now: Date) -> HLC {
        let physical = Self.ms(now) + state.offset
        let floor = [state.lastIssued, state.maxSeen].compactMap { $0.flatMap(HLC.init) }
            .max { $0.isBefore($1) }
        var ms = physical, counter = 0
        if let floor, floor.ms >= physical {
            ms = floor.ms
            counter = floor.counter + 1
            if counter > HLC.counterLimit { ms += 1; counter = 0 }
        }
        let clock = HLC(ms: ms, counter: counter, device: device)
        state.lastIssued = clock.text
        return clock
    }

    mutating func observe(_ text: String, fromService: Bool = false) {
        guard let seen = HLC(text) else { return }
        if fromService, state.maxFromService.flatMap(HLC.init).map({ $0.isBefore(seen) }) ?? true {
            state.maxFromService = seen.text
        }
        if let current = state.maxSeen.flatMap(HLC.init), !current.isBefore(seen) { return }
        state.maxSeen = seen.text
    }

    func restamped(_ text: String, offsetAtIssue: Int64, mostMs: Int64, now: Date) -> String? {
        guard let clock = HLC(text), clock.device == device, clock.ms > mostMs else { return nil }
        var ms = clock.ms - offsetAtIssue + state.offset
        if ms > mostMs { ms = Self.ms(now) + state.offset }
        return HLC(ms: ms, counter: clock.counter, device: device).text
    }

    mutating func lower(mostMs: Int64) {
        if let issued = state.lastIssued.flatMap(HLC.init), issued.ms > mostMs { state.lastIssued = state.maxFromService }
        if let seen = state.maxSeen.flatMap(HLC.init), seen.ms > mostMs { state.maxSeen = state.maxFromService }
    }

    func seedMs(_ date: Date, now: Date) -> Int64 {
        let corrected = Self.ms(now) + state.offset
        let ms = Self.ms(date)
        return ms > corrected + Self.mostAhead ? corrected : ms
    }

    static let mostAhead: Int64 = 5 * 60 * 1000

    mutating func learn(serverNow: Int64, sent: Date, received: Date) {
        let sentMs = Self.ms(sent), receivedMs = Self.ms(received)
        let halfTrip = max(0, receivedMs - sentMs) / 2
        let serverAtReceipt = serverNow + halfTrip
        let estimate = serverAtReceipt - receivedMs
        if abs(estimate - state.offset) > Self.offsetTolerance {
            state.offset = estimate
        }
    }
}

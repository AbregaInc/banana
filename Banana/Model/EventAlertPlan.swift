import Foundation

struct AlertCandidateCache {
    private var revision = Int.min
    private var muted: Set<String> = []
    private(set) var candidates: [EventAlertPlan.Candidate] = []
    private(set) var computations = 0

    mutating func candidates(revision: Int, muted: Set<String>,
                             compute: () -> [EventAlertPlan.Candidate]) -> [EventAlertPlan.Candidate] {
        if revision != self.revision || muted != self.muted {
            candidates = compute()
            self.revision = revision
            self.muted = muted
            computations += 1
        }
        return candidates
    }
}

enum EventAlertPlan {

    struct CalendarMuteFilter: Sendable {
        private let quietRawIDs: Set<String>

        init(muted: Set<String>) {
            quietRawIDs = Set(muted.map { GoogleCalendarIDs.rawCalendarID(from: $0) ?? $0 })
        }

        func allows(calendarID: String?, alsoOn: [String] = []) -> Bool {
            var cache: [String: String] = [:]
            return allows(calendarID: calendarID, alsoOn: alsoOn, cache: &cache)
        }

        func allows(calendarID: String?, alsoOn: [String] = [], cache: inout [String: String]) -> Bool {
            if quietRawIDs.isEmpty { return true }
            guard calendarID != nil || !alsoOn.isEmpty else { return true }
            func raw(_ id: String) -> String {
                if let cached = cache[id] { return cached }
                let decoded = GoogleCalendarIDs.rawCalendarID(from: id) ?? id
                cache[id] = decoded
                return decoded
            }
            if let calendarID, !quietRawIDs.contains(raw(calendarID)) { return true }
            for other in alsoOn where !quietRawIDs.contains(raw(other)) { return true }
            return false
        }
    }

    static func allows(calendarID: String?, alsoOn: [String] = [], muted: Set<String>) -> Bool {
        var cache: [String: String] = [:]
        return CalendarMuteFilter(muted: muted).allows(calendarID: calendarID, alsoOn: alsoOn, cache: &cache)
    }

    struct Candidate: Hashable, Sendable {
        var id: String
        var title: String
        var start: Date
    }

    struct Item: Hashable, Sendable {
        var id: String
        var title: String
        var start: Date
        var fireAt: Date
    }

    static let maximumPending = 24

    static let horizon: TimeInterval = 7 * 24 * 60 * 60

    static let defaultLeads = [5, 0]

    static let offeredLeads = [0, 5, 10, 15, 30]

    static func items(from candidates: [Candidate],
                      leads: [Int],
                      now: Date,
                      limit: Int = maximumPending,
                      horizon: TimeInterval = horizon) -> [Item] {
        guard limit > 0, !leads.isEmpty else { return [] }
        let cutoff = now.addingTimeInterval(horizon)
        let ordered = Set(leads).sorted(by: >)

        var seenEvents = Set<String>()
        var items: [Item] = []
        var first: Item?
        func consider(_ candidate: Candidate, lead: String, fireAt: Date) {
            if limit == 1, let first, first.fireAt <= fireAt { return }
            let item = Item(id: "\(candidate.id)#\(lead)", title: candidate.title,
                            start: candidate.start, fireAt: fireAt)
            if limit == 1 { first = item } else { items.append(item) }
        }
        for candidate in candidates {
            guard candidate.start > now, candidate.start <= cutoff else { continue }
            guard seenEvents.insert(candidate.id).inserted else { continue }

            var hasFutureLead = false
            for lead in ordered {
                let fireAt = candidate.start.addingTimeInterval(-Double(lead) * 60)
                guard fireAt > now else { continue }
                hasFutureLead = true
                consider(candidate, lead: String(lead), fireAt: fireAt)
                if limit == 1 { break }
            }
            if !hasFutureLead {
                consider(candidate, lead: "now", fireAt: now.addingTimeInterval(1))
            }
        }
        if limit == 1 { return first.map { [$0] } ?? [] }
        return items.sorted { $0.fireAt < $1.fireAt }.prefix(limit).map { $0 }
    }

    static func body(for item: Item, now: Date, formatter: DateFormatter) -> String {
        let minutes = Int((item.start.timeIntervalSince(now) / 60).rounded())
        if minutes <= 0 { return "Starting now." }
        if minutes == 1 { return "Starts in 1 minute, at \(formatter.string(from: item.start))." }
        if minutes < 60 { return "Starts in \(minutes) minutes, at \(formatter.string(from: item.start))." }
        return "Starts at \(formatter.string(from: item.start))."
    }
}

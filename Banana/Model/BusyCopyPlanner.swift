import Foundation

enum BusyCopyPlanner {
    struct Desired: Equatable {
        let appItemID: String
        let ledgerKey: String
        let fingerprint: Int
        var content: String? = nil
        var sources: Set<String> = []
        var inputs: String? = nil
        var refreshable = false
        var start: Date? = nil
        var end: Date? = nil
    }

    struct Owned: Equatable {
        let eventID: String
        let etag: String
        let end: Date
        var content: String? = nil
        var start: Date? = nil
        var blocksTime = true
        var sources: Set<String> = []
        var inputs: String? = nil
        var updated: Date? = nil
    }

    struct Recorded: Equatable {
        let eventID: String
        let fingerprint: Int
        let etag: String?
    }

    enum Write: Equatable {
        case create(index: Int)
        case update(index: Int, eventID: String, etag: String?)
    }

    struct Match: Equatable {
        let index: Int
        let eventID: String
        let etag: String
    }

    struct CalendarPlan: Equatable {
        var writes: [Write] = []
        var matches: [Match] = []
        var duplicates: [Owned] = []
        var held: [Match] = []
        var unwanted: [String: [Owned]] = [:]

        var creates: Int { writes.filter { if case .create = $0 { true } else { false } }.count }
        var updates: Int { writes.count - creates }
        var removals: Int { duplicates.count + unwanted.values.reduce(0) { $0 + $1.count } }
    }

    static func plan(desired: [Desired], owned: [String: [Owned]], recorded: [String: Recorded],
                     now: Date, clearingPast: Bool = false,
                     keeping isKept: (String) -> Bool = { _ in false }) -> CalendarPlan {
        var plan = CalendarPlan()
        var stillWanted = Set<String>()
        let desiredIDs = Set(desired.map(\.appItemID))
        var alternateMirrors: [String: [Owned]] = [:]
        for (itemID, copies) in owned where itemID.hasPrefix("mirror-") && !desiredIDs.contains(itemID) {
            for copy in copies {
                guard copy.blocksTime, let content = copy.content, content.hasPrefix("Busy\u{1F}") else { continue }
                alternateMirrors[content, default: []].append(copy)
            }
        }
        var protectedCopies = Set<String>()
        for (index, block) in desired.enumerated() {
            stillWanted.insert(block.appItemID)
            let copies = owned[block.appItemID] ?? []
            let keep = BusyBlockDuplicates.copyToKeep(copies.map(\.eventID))
            if block.appItemID.hasPrefix("mirror-"), let content = block.content,
               let alternates = alternateMirrors.removeValue(forKey: content),
               copies.allSatisfy({ $0.blocksTime && $0.content == content }) {
                let exact = copies + alternates
                if let survivor = exact.min(by: { $0.eventID < $1.eventID }) {
                    plan.matches.append(Match(index: index, eventID: survivor.eventID, etag: survivor.etag))
                    plan.duplicates += exact.filter { $0.eventID != survivor.eventID }
                    protectedCopies.formUnion(alternates.map(\.eventID))
                    continue
                }
            }
            plan.duplicates += copies.filter { $0.eventID != keep }
            guard let keep else {
                plan.writes.append(.create(index: index))
                continue
            }
            let copy = copies.first { $0.eventID == keep }
            let etag = copy?.etag
            if let have = copy?.content, let want = block.content {
                let traced = block.sources.isEmpty || !(copy?.sources ?? []).isDisjoint(with: block.sources)
                if have == want, traced {
                    if let etag { plan.matches.append(Match(index: index, eventID: keep, etag: etag)) }
                    continue
                }
                if let copy, traced, CopyRefresh.leaves(copy, as: block, now: now) {
                    if let etag { plan.held.append(Match(index: index, eventID: keep, etag: etag)) }
                    continue
                }
                plan.writes.append(.update(index: index, eventID: keep, etag: etag))
                continue
            }
            let last = recorded[block.ledgerKey]
            if last?.fingerprint == block.fingerprint, last?.eventID == keep, last?.etag == etag { continue }
            plan.writes.append(.update(index: index, eventID: keep, etag: etag))
        }
        for (itemID, copies) in owned where !stillWanted.contains(itemID) && !isKept(itemID) {
            let current = copies.filter { (clearingPast || $0.end > now) && !protectedCopies.contains($0.eventID) }
            if !current.isEmpty { plan.unwanted[itemID] = current }
        }
        return plan
    }
}

enum CopyRefresh {
    static let travelRefreshHold: TimeInterval = 60 * 60
    static let refreshThreshold: TimeInterval = 5 * 60

    static func leaves(_ copy: BusyCopyPlanner.Owned, as block: BusyCopyPlanner.Desired, now: Date) -> Bool {
        guard block.refreshable, let start = block.start, let end = block.end,
              let haveStart = copy.start, let want = block.content, let have = copy.content,
              sameExceptTimes(have, want) else { return false }
        let moved = max(abs(haveStart.timeIntervalSince(start)), abs(copy.end.timeIntervalSince(end)))
        guard let stamped = copy.inputs else {
            return moved < refreshThreshold
        }
        guard stamped == block.inputs else { return false }
        if let updated = copy.updated {
            let age = now.timeIntervalSince(updated)
            if age < travelRefreshHold { return true }
        }
        return moved < refreshThreshold
    }

    private static func sameExceptTimes(_ a: String, _ b: String) -> Bool {
        func head(_ s: String) -> Substring? {
            guard let first = s.firstIndex(of: "\u{1F}"),
                  let second = s[s.index(after: first)...].firstIndex(of: "\u{1F}") else { return nil }
            return s[..<second]
        }
        guard let x = head(a), let y = head(b) else { return false }
        return x == y
    }
}

struct BusyCopyRefusals {
    static let quiet: TimeInterval = 30 * 60

    private struct Refusal {
        let fingerprint: Int
        let etag: String?
        let at: Date
    }

    private var refused: [String: Refusal] = [:]

    func holds(_ key: String, fingerprint: Int, etag: String?, now: Date) -> Bool {
        guard let refusal = refused[key] else { return false }
        return refusal.fingerprint == fingerprint && refusal.etag == etag
            && now.timeIntervalSince(refusal.at) < Self.quiet
    }

    mutating func refuse(_ key: String, fingerprint: Int, etag: String?, now: Date) {
        refused[key] = Refusal(fingerprint: fingerprint, etag: etag, at: now)
    }

    mutating func clear(_ key: String) {
        refused[key] = nil
    }

    static func isRefusal(status: Int) -> Bool {
        status == 409 || status == 428
    }
}

struct BusyCopyPreview: Equatable {
    struct Destination: Equatable, Identifiable {
        let id: String
        let title: String
        var creates = 0
        var updates = 0
        var removals = 0
    }

    var destinations: [Destination]
    var sources: [String]
    var start: Date?
    var end: Date?

    var creates: Int { destinations.reduce(0) { $0 + $1.creates } }
    var updates: Int { destinations.reduce(0) { $0 + $1.updates } }
    var removals: Int { destinations.reduce(0) { $0 + $1.removals } }
    var changing: [Destination] { destinations.filter { $0.creates + $0.updates + $0.removals > 0 } }

    func agrees(with fresh: BusyCopyPreview) -> Bool {
        destinations == fresh.destinations && creates == fresh.creates
    }
}

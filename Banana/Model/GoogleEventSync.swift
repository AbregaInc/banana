import Foundation

enum GoogleEventSync {

    struct Snapshot: Codable, Equatable {
        let start: Date
        let end: Date
        var fetchedAt: Date
        var fullReadAt: Date
        var syncToken: String?
        var events: [GoogleEvent]
        var tokenRefusals: Int? = nil
        var tokenRefusedAt: Date? = nil

        func covers(_ from: Date, _ to: Date) -> Bool { start <= from && end >= to }

        static func == (a: Snapshot, b: Snapshot) -> Bool {
            a.start == b.start && a.end == b.end && a.fetchedAt == b.fetchedAt
                && a.fullReadAt == b.fullReadAt && a.syncToken == b.syncToken
                && fingerprint(a.events) == fingerprint(b.events)
        }
    }

    static func overlaps(_ snapshot: Snapshot, _ from: Date, _ to: Date) -> Bool {
        snapshot.start < to && snapshot.end > from
    }

    static func keepsThroughIncompleteRead(calendarID: String?, covered: Set<String>, excluded: Set<String> = [], replaced: Bool,
                                           start: Date, end: Date?, window: (start: Date, end: Date)) -> Bool {
        guard let calendarID, !excluded.contains(calendarID), !covered.contains(calendarID), !replaced else { return false }
        return (end ?? start) > window.start && start < window.end
    }

    static func calendarListIsStale(loadedAt: Date?, isEmpty: Bool, someUnreadable: Bool, now: Date,
                                    lifetime: TimeInterval = 10 * 60, retry: TimeInterval = 30) -> Bool {
        guard let loadedAt, !isEmpty else { return true }
        return now.timeIntervalSince(loadedAt) > (someUnreadable ? retry : lifetime)
    }

    static let fullReadLifetime: TimeInterval = 24 * 3600

    static func canContinue(_ snapshot: Snapshot?, window: (start: Date, end: Date), now: Date) -> Bool {
        guard let snapshot, snapshot.syncToken?.isEmpty == false else { return false }
        return snapshot.start == window.start && snapshot.end == window.end
            && now.timeIntervalSince(snapshot.fullReadAt) < fullReadLifetime
            && now >= snapshot.fullReadAt
    }

    static let refusalsBeforeFullReadsOnly = 2
    static let refusedTokenRetry: TimeInterval = 6 * 3600
    static let refusedFullReadInterval: TimeInterval = 10 * 60

    enum ReadPlan: Equatable {
        case incremental(token: String)
        case full
        case reuse
    }

    struct CoreReadFreshness: Equatable, Sendable {
        struct Token: Equatable, Sendable {
            let generation: UInt64
            let startedAt: Date
            let readContext: String?
        }

        private(set) var fetchedAt: Date?
        private(set) var coveredCalendarIDs: Set<String> = []
        private(set) var generation: UInt64 = 0
        private(set) var dirtyCalendarIDs: Set<String> = []
        private(set) var readContext: String?

        mutating func invalidate(calendarID: String? = nil) {
            generation &+= 1
            fetchedAt = nil
            if let calendarID { dirtyCalendarIDs.insert(calendarID) }
        }

        mutating func reset() {
            generation &+= 1
            fetchedAt = nil
            coveredCalendarIDs = []
            dirtyCalendarIDs = []
            readContext = nil
        }

        func beginRead(at now: Date, context: String?) -> Token {
            Token(generation: generation, startedAt: now, readContext: context)
        }

        func isFresh(for calendarIDs: Set<String>, context: String?, now: Date, lifetime: TimeInterval) -> Bool {
            guard let fetchedAt, readContext == context,
                  calendarIDs.isSubset(of: coveredCalendarIDs),
                  dirtyCalendarIDs.isDisjoint(with: calendarIDs) else { return false }
            let age = now.timeIntervalSince(fetchedAt)
            return age >= 0 && age < lifetime
        }

        mutating func finishRead(_ token: Token, covered: Set<String>, succeeded: Set<String>) {
            guard token.generation == generation else { return }
            coveredCalendarIDs = covered
            fetchedAt = token.startedAt
            readContext = token.readContext
            dirtyCalendarIDs.subtract(succeeded)
        }
    }

    static func refusesTokens(_ snapshot: Snapshot, now: Date) -> Bool {
        guard (snapshot.tokenRefusals ?? 0) >= refusalsBeforeFullReadsOnly,
              let refusedAt = snapshot.tokenRefusedAt else { return false }
        let age = now.timeIntervalSince(refusedAt)
        return age >= 0 && age < refusedTokenRetry
    }

    static func readPlan(_ snapshot: Snapshot?, window: (start: Date, end: Date), now: Date,
                         forceRead: Bool = false) -> ReadPlan {
        guard let snapshot, snapshot.start == window.start, snapshot.end == window.end else { return .full }
        if refusesTokens(snapshot, now: now) {
            if forceRead { return .full }
            let age = now.timeIntervalSince(snapshot.fullReadAt)
            return age >= 0 && age < refusedFullReadInterval ? .reuse : .full
        }
        if canContinue(snapshot, window: window, now: now), let token = snapshot.syncToken {
            return .incremental(token: token)
        }
        return .full
    }

    static func fullRead(_ snapshot: Snapshot, after previous: Snapshot?, refused: Bool, now: Date) -> Snapshot {
        var copy = snapshot
        if refused {
            copy.tokenRefusals = (previous?.tokenRefusals ?? 0) + 1
            copy.tokenRefusedAt = now
        } else {
            copy.tokenRefusals = previous?.tokenRefusals
            copy.tokenRefusedAt = previous?.tokenRefusedAt
        }
        return copy
    }

    static func isBananaCopy(_ event: GoogleEvent) -> Bool {
        GoogleEventEditPolicy.isBananaBlock(event.extendedProperties?.private)
            || !GoogleBusyBlocks.sources(of: event.extendedProperties).isEmpty
    }

    static func bananaCopyIDs(_ ids: Set<String>, before: [GoogleEvent], after: [GoogleEvent]) -> Set<String> {
        guard !ids.isEmpty else { return [] }
        var now: [String: GoogleEvent] = [:]
        for event in after { if let id = event.id, ids.contains(id) { now[id] = event } }
        var then: [String: GoogleEvent] = [:]
        for event in before { if let id = event.id, ids.contains(id) { then[id] = event } }
        return ids.filter { id in
            if let event = now[id], event.status != "cancelled" { return isBananaCopy(event) }
            return then[id].map(isBananaCopy) ?? false
        }
    }

    struct NewsGate: Equatable {
        static let copyChurnInterval: TimeInterval = 3 * 60
        private(set) var lastToldAt: Date?
        private(set) var copiesHeld = false

        mutating func admit(events: Bool, copies: Bool, now: Date) -> Bool {
            if events {
                lastToldAt = now
                copiesHeld = false
                return true
            }
            if copies { copiesHeld = true }
            guard copiesHeld else { return false }
            if let last = lastToldAt {
                let age = now.timeIntervalSince(last)
                if age >= 0 && age < Self.copyChurnInterval { return false }
            }
            lastToldAt = now
            copiesHeld = false
            return true
        }
    }

    static func apply(_ changes: [GoogleEvent], to events: [GoogleEvent]) -> [GoogleEvent] {
        guard !changes.isEmpty else { return events }
        var byID: [String: GoogleEvent] = [:]
        var order: [String] = []
        var anonymous: [GoogleEvent] = []
        for event in events {
            guard let id = event.id else { anonymous.append(event); continue }
            if byID[id] == nil { order.append(id) }
            byID[id] = event
        }
        for change in changes {
            guard let id = change.id else { continue }
            if change.status == "cancelled" {
                byID[id] = nil
            } else {
                if byID[id] == nil { order.append(id) }
                byID[id] = change
            }
        }
        return anonymous + order.compactMap { byID[$0] }
    }

    static func changedIDs(from old: [GoogleEvent], to new: [GoogleEvent]) -> Set<String> {
        let before = fingerprint(old)
        let after = fingerprint(new)
        var changed = Set<String>()
        for (id, stamp) in after where before[id] != stamp { changed.insert(id) }
        for id in before.keys where after[id] == nil { changed.insert(id) }
        return changed
    }

    static func containsNews(_ ids: Set<String>, ownWrites: [String: Date], now: Date,
                             echoWindow: TimeInterval = 10 * 60) -> Bool {
        !foreignIDs(ids, ownWrites: ownWrites, now: now, echoWindow: echoWindow).isEmpty
    }

    static func foreignIDs(_ ids: Set<String>, ownWrites: [String: Date], now: Date,
                           echoWindow: TimeInterval = 10 * 60) -> Set<String> {
        ids.filter { id in
            guard let wroteAt = GoogleOwnWrites.writtenAt(id, in: ownWrites) else { return true }
            return now.timeIntervalSince(wroteAt) > echoWindow
        }
    }

    static func ids(in changes: [GoogleEvent]) -> Set<String> {
        Set(changes.compactMap(\.id))
    }

    static func pruned(_ ownWrites: [String: Date], now: Date,
                       echoWindow: TimeInterval = 10 * 60) -> [String: Date] {
        ownWrites.filter { now.timeIntervalSince($0.value) <= echoWindow }
    }

    private static func fingerprint(_ events: [GoogleEvent]) -> [String: String] {
        var result: [String: String] = [:]
        for event in events {
            guard let id = event.id else { continue }
            result[id] = [event.updated, event.status, event.start?.dateTime ?? event.start?.date,
                          event.end?.dateTime ?? event.end?.date, event.summary]
                .map { $0 ?? "" }.joined(separator: "|")
        }
        return result
    }
}

enum GoogleEventDiskCache {
    static var directory: URL {
        AppSupport.directory.appending(path: "GoogleEventCache", directoryHint: .isDirectory)
    }

    static func url(forCalendarID id: String, in directory: URL = directory) -> URL {
        let name = id.utf8.map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: name).appendingPathExtension("json")
    }

    static func load(calendarID: String, in directory: URL = directory) -> GoogleEventSync.Snapshot? {
        guard let data = try? Data(contentsOf: url(forCalendarID: calendarID, in: directory)) else { return nil }
        return try? JSONDecoder().decode(GoogleEventSync.Snapshot.self, from: data)
    }

    static func save(_ snapshot: GoogleEventSync.Snapshot, calendarID: String, in directory: URL = directory) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: url(forCalendarID: calendarID, in: directory), options: .atomic)
        } catch {
        }
    }

    static func prune(keeping keep: Set<String>, in directory: URL = directory) {
        let wanted = Set(keep.map { url(forCalendarID: $0, in: directory).lastPathComponent })
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)) else { return }
        for file in files where file.hasSuffix(".json") && !wanted.contains(file) {
            try? FileManager.default.removeItem(at: directory.appending(path: file))
        }
    }
}

enum GoogleCalendarListDiskCache {
    struct StoredList: Codable, Equatable {
        struct Entry: Codable, Equatable {
            let accountEmail: String
            let calendar: GoogleCalendar
        }

        let savedAt: Date
        let entries: [Entry]
    }

    static var fileURL: URL {
        AppSupport.directory.appending(path: "google-calendars-cache.json")
    }

    static func load(forAccountIDs accountIDs: Set<String>, from url: URL = fileURL) -> [GoogleCalendar] {
        guard !accountIDs.isEmpty,
              let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(StoredList.self, from: data) else {
            return []
        }
        let filtered = stored.entries.compactMap { entry -> GoogleCalendar? in
            guard accountIDs.contains(entry.accountEmail.lowercased()) else { return nil }
            var calendar = entry.calendar
            calendar.accountEmail = entry.accountEmail
            return calendar
        }
        return GoogleCalendar.onePerCalendar(filtered).sorted(by: GoogleCalendar.displayOrder)
    }

    static func save(_ calendars: [GoogleCalendar], to url: URL = fileURL) {
        let entries = calendars.map { StoredList.Entry(accountEmail: $0.accountEmail, calendar: $0) }
        let stored = StoredList(savedAt: Date(), entries: entries)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(stored)
            try data.write(to: url, options: .atomic)
        } catch {
        }
    }

    static func clear(at url: URL = fileURL) {
        try? FileManager.default.removeItem(at: url)
    }
}

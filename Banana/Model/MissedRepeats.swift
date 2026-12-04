import Foundation

@MainActor
final class MissedRepeats {
    static let shared = MissedRepeats()

    private static let key = "missedRepeats.v1"
    private var store: LegacyKVS { .shared }

    private var entries: [String: Ledger.Entry] {
        Ledger.decode(store.dictionary(forKey: Self.key) ?? UserDefaults.standard.dictionary(forKey: Self.key))
    }

    func count(externalID: String?, title: String, on day: Date) -> Int? {
        Ledger.count(entries, keys: Ledger.keys(externalID: externalID, title: title), on: day)
    }

    func record(_ count: Int?, standingAt due: Date, externalID: String?, title: String, now: Date = Date()) {
        var next = Ledger.pruned(entries, now: now)
        let keys = Ledger.keys(externalID: externalID, title: title)
        for key in keys {
            next[key] = count.map { Ledger.Entry(due: due, count: $0) }
        }
        let plist = Ledger.encode(next)
        store.set(plist, forKey: Self.key)
        UserDefaults.standard.set(plist, forKey: Self.key)
        if count == nil { SyncReport.deleted(Self.syncType, keys) } else { SyncReport.changed(Self.syncType, keys) }
    }

    static let syncType = "plan.missedRepeat"

    struct SyncedEntry: Codable, Equatable {
        var due: Date
        var count: Int
    }

    var syncEntries: [String: SyncedEntry] { entries.mapValues { SyncedEntry(due: $0.due, count: $0.count) } }

    func applySynced(_ changes: [String: SyncedEntry?]) {
        var next = entries
        for (key, entry) in changes { next[key] = entry.map { Ledger.Entry(due: $0.due, count: $0.count) } }
        let plist = Ledger.encode(next)
        store.set(plist, forKey: Self.key)
        UserDefaults.standard.set(plist, forKey: Self.key)
    }

    enum Ledger {
        struct Entry: Equatable {
            var due: Date
            var count: Int
        }

        static func keys(externalID: String?, title: String) -> [String] {
            [externalID.map { "id:" + $0 }, "title:" + title.lowercased()].compactMap { $0 }
        }

        static func count(_ entries: [String: Entry], keys: [String], on day: Date,
                          calendar: Calendar = .current) -> Int? {
            for key in keys {
                guard let entry = entries[key] else { continue }
                return calendar.isDate(entry.due, inSameDayAs: day) ? entry.count : nil
            }
            return nil
        }

        static func pruned(_ entries: [String: Entry], now: Date) -> [String: Entry] {
            entries.filter { $0.value.due > now.addingTimeInterval(-40 * 86_400) }
        }

        static func encode(_ entries: [String: Entry]) -> [String: Any] {
            entries.mapValues { ["due": $0.due.timeIntervalSinceReferenceDate, "count": $0.count] }
        }

        static func decode(_ plist: [String: Any]?) -> [String: Entry] {
            var entries: [String: Entry] = [:]
            for (key, value) in plist ?? [:] {
                guard let fields = value as? [String: Any], let due = fields["due"] as? Double,
                      let count = fields["count"] as? Int else { continue }
                entries[key] = Entry(due: Date(timeIntervalSinceReferenceDate: due), count: count)
            }
            return entries
        }
    }
}

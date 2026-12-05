#if BANANA_MODULE_PODCASTS
import Foundation

enum ProgressReconcile {
    static func needsUpload(localStamp: Date?, confirmed: Date?) -> Bool {
        guard let localStamp else { return false }
        guard let confirmed else { return true }
        return localStamp > confirmed
    }
}

enum ProgressTie {
    struct Copy: Equatable {
        var completed: Bool
        var position: Double?
    }

    static func isTie(_ a: Date, _ b: Date) -> Bool {
        abs(a.timeIntervalSince(b)) < 0.001
    }

    static func beats(_ a: Copy, _ b: Copy) -> Bool {
        if a.completed != b.completed { return a.completed }
        if a.completed { return false }
        return (a.position ?? 0) > (b.position ?? 0)
    }
}

struct ParkedProgress: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var position: Double
        var completed: Bool
        var at: Date
    }

    private(set) var entries: [String: Entry] = [:]

    var isEmpty: Bool { entries.isEmpty }

    mutating func park(_ episodeID: String, _ entry: Entry) {
        if let kept = entries[episodeID], kept.at >= entry.at { return }
        entries[episodeID] = entry
    }

    mutating func release(known: (String) -> Bool) -> [(episodeID: String, entry: Entry)] {
        let ready = entries.filter { known($0.key) }
        for id in ready.keys { entries[id] = nil }
        return ready.map { ($0.key, $0.value) }.sorted { $0.episodeID < $1.episodeID }
    }
}
#endif

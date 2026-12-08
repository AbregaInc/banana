import Foundation

struct RecordState: Equatable, Sendable {
    var fields: [String: JSONValue] = [:]
    var clocks: [String: String] = [:]
    var deleted: String?

    var isVisible: Bool {
        guard let deleted else { return true }
        return clocks.values.contains { $0 >= deleted }
    }
}

struct RecordChange: Equatable, Sendable {
    var set: [String: JSONValue] = [:]
    var clocks: [String: String] = [:]
    var delete: String?
}

enum RecordMerge {
    enum Kind: String, Codable, Sendable { case field, whole, append }

    static func wins(_ incoming: JSONValue, at c: String, over current: JSONValue?, at e: String?) -> Bool {
        guard let e else { return true }
        if c != e { return c > e }
        guard let current else { return true }
        return CanonicalJSON.compare(incoming, current) > 0
    }

    static func apply(_ change: RecordChange, to state: RecordState?, kind: Kind) -> (state: RecordState, changed: Bool) {
        var next = state ?? RecordState()
        var changed = false
        let ignoreSets = kind == .append && !next.fields.isEmpty
        if !ignoreSets {
            for (key, value) in change.set {
                guard let clock = change.clocks[key] else { continue }
                guard wins(value, at: clock, over: next.fields[key], at: next.clocks[key]) else { continue }
                next.fields[key] = value
                next.clocks[key] = clock
                changed = true
            }
        }
        if let delete = change.delete, next.deleted.map({ delete > $0 }) ?? true {
            next.deleted = delete
            changed = true
        }
        return (next, changed)
    }

    static func join(_ a: RecordState?, _ b: RecordState, kind: Kind) -> (state: RecordState, changed: Bool) {
        apply(RecordChange(set: b.fields, clocks: b.clocks, delete: b.deleted), to: a, kind: kind)
    }
}

enum FieldDiff {
    struct Result: Equatable, Sendable {
        var fields: [String: JSONValue]
        var cleared: Set<String>
        var isEmpty: Bool { fields.isEmpty }
    }

    static func changes(from previous: [String: JSONValue]?, to current: [String: JSONValue]) -> Result {
        var fields: [String: JSONValue] = [:]
        var cleared = Set<String>()
        for (key, value) in current {
            if let before = previous?[key], CanonicalJSON.string(before) == CanonicalJSON.string(value) { continue }
            fields[key] = value
        }
        for (key, before) in previous ?? [:] where current[key] == nil && !before.isNull {
            fields[key] = .null
            cleared.insert(key)
        }
        return Result(fields: fields, cleared: cleared)
    }
}

import Foundation

enum GoogleEventRebase {
    typealias Fields = GoogleEventPatch.Fields

    enum Merge: Equatable {
        case conflict
        case merged(Fields, changed: Bool)
    }

    struct Copy<Context> {
        var fields: Fields
        var version: String?
        var context: Context
    }

    enum Written: Equatable { case sent, alreadyThere }

    enum Group: CaseIterable {
        case title, time, location, notes, availability, reminders

        func differs(_ a: Fields, _ b: Fields) -> Bool {
            func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
            switch self {
            case .title: return trimmed(a.title) != trimmed(b.title)
            case .time: return a.start != b.start || a.end != b.end || a.isAllDay != b.isAllDay
            case .location: return trimmed(a.location) != trimmed(b.location)
            case .notes: return trimmed(a.notes) != trimmed(b.notes)
            case .availability: return a.availability != b.availability
            case .reminders: return a.reminders != b.reminders
            }
        }

        func changed(mine: Fields, base: Fields) -> Bool {
            self == .reminders ? mine.reminders != nil && mine.reminders != base.reminders : differs(mine, base)
        }

        func copy(from source: Fields, into target: inout Fields) {
            switch self {
            case .title: target.title = source.title
            case .time:
                target.start = source.start
                target.end = source.end
                target.isAllDay = source.isAllDay
            case .location: target.location = source.location
            case .notes: target.notes = source.notes
            case .availability: target.availability = source.availability
            case .reminders: target.reminders = source.reminders
            }
        }
    }

    static func merge(base: Fields, mine: Fields, theirs: Fields, earlier: [Fields] = []) -> Merge {
        var merged = theirs
        merged.reminders = nil
        merged.timeZoneID = theirs.timeZoneID ?? mine.timeZoneID
        var changed = false
        for group in Group.allCases where group.changed(mine: mine, base: base) {
            guard group.differs(theirs, mine) else { continue }
            let movedElsewhere = group.differs(theirs, base) && earlier.allSatisfy { group.differs(theirs, $0) }
            if movedElsewhere { return .conflict }
            group.copy(from: mine, into: &merged)
            changed = true
        }
        return .merged(merged, changed: changed)
    }

    enum SeriesEnd: Equatable {
        case send([String])
        case alreadyThere
        case conflict
    }

    static func endSeries(base: [String], current: [String], cut: ([String]) -> [String]) -> SeriesEnd {
        if current == cut(base) { return .alreadyThere }
        return current == base ? .send(cut(current)) : .conflict
    }

    static func expectedVersion(patchesSeries: Bool, occurrence: String?, series: String?) -> String? {
        patchesSeries ? series : occurrence
    }

    static func write<Context>(
        base: Fields?,
        mine: Fields,
        expected: String?,
        earlier: [Fields] = [],
        mustSend: Bool = false,
        initial: Copy<Context>? = nil,
        ownChangeFirst: (() async throws -> Void)? = nil,
        read: () async throws -> Copy<Context>,
        send: (Fields, Copy<Context>, String?) async throws -> Void,
        isStale: (Error) -> Bool,
        conflict: () -> Error
    ) async throws -> Written {
        let first: Copy<Context>
        if let ownChangeFirst {
            try await ownChangeFirst()
            first = try await read()
        } else if let initial {
            first = initial
        } else {
            first = try await read()
        }
        guard base != nil || expected != nil else {
            do {
                try await send(mine, first, nil)
            } catch {
                guard isStale(error) else { throw error }
                try await send(mine, try await read(), nil)
            }
            return .sent
        }
        if ownChangeFirst == nil, let expected, first.version == expected {
            do {
                try await send(mine, first, expected)
                return .sent
            } catch {
                guard isStale(error) else { throw error }
                return try await rebase(base: base, mine: mine, earlier: earlier, mustSend: mustSend,
                                        copy: try await read(), send: send, isStale: isStale, conflict: conflict)
            }
        }
        return try await rebase(base: base, mine: mine, earlier: earlier, mustSend: mustSend,
                                copy: first, send: send, isStale: isStale, conflict: conflict)
    }

    private static func rebase<Context>(
        base: Fields?, mine: Fields, earlier: [Fields], mustSend: Bool, copy: Copy<Context>,
        send: (Fields, Copy<Context>, String?) async throws -> Void,
        isStale: (Error) -> Bool, conflict: () -> Error
    ) async throws -> Written {
        guard let base, case .merged(let fields, let changed) = merge(base: base, mine: mine, theirs: copy.fields,
                                                                      earlier: earlier) else {
            throw conflict()
        }
        guard changed || mustSend else { return .alreadyThere }
        do {
            try await send(fields, copy, copy.version)
        } catch {
            throw isStale(error) ? conflict() : error
        }
        return .sent
    }

    static func once<Output>(isStale: (Error) -> Bool, _ attempt: () async throws -> Output) async throws -> Output {
        do {
            return try await attempt()
        } catch {
            guard isStale(error) else { throw error }
            return try await attempt()
        }
    }
}

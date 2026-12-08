import Foundation
import os

@MainActor
final class ExceptionStore: ObservableObject {
    static let shared = ExceptionStore()

    typealias Kind = RoutineOccurrenceOverride

    struct Extra: Codable, Identifiable, Hashable, Sendable {
        var id: String = UUID().uuidString
        var seriesID: String
        var start: Date

        private enum CodingKeys: String, CodingKey { case id, seriesID, start }

        init(id: String = UUID().uuidString, seriesID: String, start: Date) {
            self.id = id
            self.seriesID = seriesID
            self.start = start
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
            seriesID = try c.decode(String.self, forKey: .seriesID)
            start = try c.decode(Date.self, forKey: .start)
        }
    }

    private static let log = Logger(subsystem: "com.boris.banana", category: "exceptions")
    private var saveIsUnsafe = false

    @Published private(set) var overrides: [String: Kind] = [:]
    @Published private(set) var extras: [Extra] = []

    init() { load(); prune() }

    func skip(_ key: String) {
        overrides[key] = .skip; save()
        ControlChangeReporter.changed(.timelineOverride, key)
    }
    func reschedule(_ key: String, to newStart: Date) {
        overrides[key] = .reschedule(newStart); save()
        ControlChangeReporter.changed(.timelineOverride, key)
    }
    func completeWorkoutRoutines(startedAt: Date, routines: [Routine]) {
        for (key, completion) in WorkoutRoutineCompletion.updates(startedAt: startedAt, day: Occurrence.dayKey(startedAt), routineIDs: routines.filter { $0.enabled && $0.triggerKind == .workoutStart }.map(\.id), overrides: overrides) {
            setOverride(key, completion)
        }
    }

    func clearOverride(_ key: String) {
        overrides[key] = nil; save()
        ControlChangeReporter.deleted(.timelineOverride, key)
    }
    func setOverride(_ key: String, _ kind: Kind?) {
        guard let kind else { return clearOverride(key) }
        overrides[key] = kind; save()
        ControlChangeReporter.changed(.timelineOverride, key)
    }
    func addExtra(seriesID: String, start: Date) {
        let extra = Extra(seriesID: seriesID, start: start)
        extras.append(extra); save()
        ControlChangeReporter.changed(.timelineExtra, extra.id)
    }
    @discardableResult
    func removeExtra(_ id: String) -> Removed<Extra>? {
        let removed = extras.take { $0.id == id }; save()
        ControlChangeReporter.deleted(.timelineExtra, id)
        return removed
    }
    func restoreExtra(_ removed: Removed<Extra>) {
        extras.putBack(removed); save()
        ControlChangeReporter.changed(.timelineExtra, removed.item.id)
    }

    var onCloudChange: (() -> Void)?

    func override(for key: String?) -> Kind? { key.flatMap { overrides[$0] } }

    func apply(to occurrences: [Occurrence]) -> [Occurrence] {
        occurrences.compactMap { occ in
            guard let key = occ.occurrenceKey, let ov = overrides[key] else { return occ }
            switch ov {
            case .skip:
                var s = occ; s.skipped = true; return s
            case .completed(let at, let scheduledStart):
                var done = occ
                done.overrideDayKey = occ.overrideDayKey ?? Occurrence.dayKey(occ.start)
                done.completed = true
                done.completedAt = at
                if let scheduledStart { done.start = scheduledStart; done.hasScheduledTime = true }
                return done
            case .reschedule(let newStart):
                var moved = occ
                moved.overrideDayKey = occ.overrideDayKey ?? Occurrence.dayKey(occ.start)
                moved.start = newStart
                moved.hasScheduledTime = true
                return moved
            }
        }
    }

    func extraOccurrences(routines: [Routine]) -> [Occurrence] {
        extras.compactMap { extra in
            guard let r = routines.first(where: { $0.id.uuidString == extra.seriesID }) else { return nil }
            return Occurrence(
                id: "extra:\(extra.id)",
                seriesID: extra.seriesID, slotID: "extra:\(extra.id)",
                source: .authored, behavior: .cue,
                schedule: OccurrenceSchedule(mode: .fixed, moveable: false),
                writePolicy: .busy,
                title: r.name, icon: r.icon, tint: r.color,
                start: extra.start, end: nil, hasScheduledTime: true,
                routineID: r.id)
        }
    }

    func prune(before day: Date = Calendar.current.startOfDay(for: Date())) {
        let cutoff = Occurrence.dayKey(day)
        overrides = overrides.filter { key, value in
            if case .completed = value { return true }
            return (key.split(separator: "|").last.map(String.init) ?? "") >= cutoff
        }
        extras.removeAll { extra in
            guard extra.start < day else { return false }
            let key = "\(extra.seriesID)|extra:\(extra.id)|\(Occurrence.dayKey(extra.start))"
            if case .completed? = overrides[key] { return false }
            return true
        }
    }

    fileprivate struct Persisted: Sendable {
        var overrides: [String: Kind] = [:]
        var extras: [Extra] = []
        var droppedCount = 0
    }

    private var url: URL {
        let d = AppSupport.directory
        return d.appendingPathComponent("timeline-exceptions.json")
    }
    private func save() {
        guard !saveIsUnsafe else {
            Self.log.fault("save() refused: no backup of a previously-corrupt timeline-exceptions.json exists yet, so writing now would risk destroying the only copy. Resolve by hand and relaunch.")
            return
        }
        if let data = try? JSONEncoder().encode(Persisted(overrides: overrides, extras: extras)) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func load() {
        switch SnapshotLoader.load(from: url, as: Persisted.self) {
        case .empty:
            return
        case let .loaded(p):
            if p.droppedCount > 0 {
                Self.log.error("timeline-exceptions.json: dropped \(p.droppedCount, privacy: .public) corrupt entry/entries on load; everything else loaded normally")
            }
            overrides = p.overrides
            extras = p.extras
        case let .corrupt(error, quarantinedTo):
            if let quarantinedTo {
                Self.log.error("timeline-exceptions.json failed to decode (\(String(describing: error), privacy: .public)); original preserved at \(quarantinedTo.lastPathComponent, privacy: .public). Starting empty — recoverable from the quarantine copy.")
            } else {
                saveIsUnsafe = true
                Self.log.fault("timeline-exceptions.json failed to decode (\(String(describing: error), privacy: .public)) AND could not be quarantined — no backup exists. Refusing to save until this is resolved by hand; the original is still at timeline-exceptions.json, untouched.")
            }
        }
    }
}

extension ExceptionStore.Persisted: Codable {
    private enum CodingKeys: String, CodingKey { case overrides, extras }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let overridesLossy = try c.decodeIfPresent(LossyDictionary<ExceptionStore.Kind>.self, forKey: .overrides)
        let extrasLossy = try c.decodeIfPresent(LossyArray<ExceptionStore.Extra>.self, forKey: .extras)
        overrides = overridesLossy?.elements ?? [:]
        extras = extrasLossy?.elements ?? []
        droppedCount = (overridesLossy?.droppedCount ?? 0) + (extrasLossy?.droppedCount ?? 0)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(overrides, forKey: .overrides)
        try c.encode(extras, forKey: .extras)
    }
}

extension ExceptionStore: CloudControlSource {
    func cloudItems(_ kind: ControlKind) -> [String: Data] {
        let encoder = JSONEncoder()
        var items: [String: Data] = [:]
        switch kind {
        case .timelineOverride:
            for (key, override) in overrides { items[key] = try? encoder.encode(override) }
        case .timelineExtra:
            for extra in extras { items[extra.id] = try? encoder.encode(extra) }
        default:
            break
        }
        return items
    }

    func applyCloud(_ kind: ControlKind, id: String, item: Data?) -> Bool {
        switch kind {
        case .timelineOverride:
            let override = item.flatMap { try? JSONDecoder().decode(Kind.self, from: $0) }
            if item != nil, override == nil { return true }
            guard overrides[id] != override else { return true }
            overrides[id] = override
        case .timelineExtra:
            let extra = item.flatMap { try? JSONDecoder().decode(Extra.self, from: $0) }
            if item != nil, extra == nil { return true }
            extras.removeAll { $0.id == id }
            if let extra { extras.append(extra) }
        default:
            return true
        }
        save()
        onCloudChange?()
        return true
    }
}


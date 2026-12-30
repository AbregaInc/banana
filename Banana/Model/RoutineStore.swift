import Foundation
import SwiftUI
import os

@MainActor
final class RoutineStore: ObservableObject {
    static let shared = RoutineStore()

    private static let log = Logger(subsystem: "com.boris.banana", category: "routines")
    private var saveIsUnsafe = false

    @Published private(set) var routines: [Routine] = []

    var wakeCue: Routine? { routines.first { $0.cueType == .wake && $0.enabled } }

    var workoutCue: Routine? { routines.first { $0.cueType == .workout && $0.enabled } }

    func missingBuiltInTypes(in choice: ModuleChoice) -> [CueType] {
        CueType.allCases.filter { type in
            type.isBuiltIn && (type.module.map(choice.includes) ?? true) && !routines.contains { $0.cueType == type }
        }
    }

    var onChange: (() -> Void)?

    private let fileURL: URL = {
        let dir = AppSupport.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "routines.json")
    }()

    private static let seedVersion = 2
    private static let seedVersionKey = "routinesSeedVersion"

    init() {
        let loaded = load()
        let stored = UserDefaults.standard.integer(forKey: Self.seedVersionKey)
        if RedundantDefaults.startsWithDefaults(loaded: loaded, version: stored, current: Self.seedVersion) {
            routines = Self.seed()
            UserDefaults.standard.set(Self.seedVersion, forKey: Self.seedVersionKey)
            save()
        }
    }

    func resetForAccountChange() {
        routines = Self.seed()
        UserDefaults.standard.removeObject(forKey: Self.answeredKey)
        save()
    }

    func joinAccount(_ records: [AccountRecord], deletedHere: Set<UUID>) -> Set<UUID> {
        let templates = Self.seed()
        let account = records.compactMap { record in
            (try? SyncShape.fields.decode(Routine.self, from: record.fields)).map {
                RedundantDefaults.AccountCue(id: $0.id, kind: $0.defaultKind, untouched: $0.isUntouchedApartFromSwitch(among: templates),
                                             isDeleted: record.isDeleted)
            }
        }
        let answered = Set((UserDefaults.standard.stringArray(forKey: Self.answeredKey) ?? []).compactMap(UUID.init(uuidString:)))
        let device = routines.map {
            RedundantDefaults.Candidate(id: $0.id, kind: $0.defaultKind, untouched: $0.isUntouchedDefault(among: templates), order: nil,
                                        answeredSignedOut: answered.contains($0.id) && $0.isUntouchedApartFromTime(among: templates))
        }
        let plan = RedundantDefaults.join(device: device, account: account, defaultKinds: Set(templates.map(\.defaultKind)),
                                          deletedHere: deletedHere)
        for id in plan.dropHere.sorted(by: { $0.uuidString < $1.uuidString }) { delete(id) }
        return plan.deleteFromAccount
    }

    func setEnabled(_ id: UUID, _ enabled: Bool) {
        guard let i = routines.firstIndex(where: { $0.id == id }) else { return }
        routines[i].enabled = enabled
        save()
        ControlChangeReporter.changed(.routine, id.uuidString)
    }

    func upsert(_ routine: Routine) {
        if let i = routines.firstIndex(where: { $0.id == routine.id }) {
            guard routines[i] != routine else { return }
            routines[i] = routine
        } else {
            routines.append(routine)
        }
        save()
        ControlChangeReporter.changed(.routine, routine.id.uuidString)
    }

    @discardableResult
    func delete(_ id: UUID) -> Removed<Routine>? {
        guard let removed = routines.take(where: { $0.id == id }) else { return nil }
        save()
        ControlChangeReporter.deleted(.routine, id.uuidString)
        return removed
    }

    private static let answeredKey = "routinesAnsweredBeforeSignIn"

    func answeredBeforeSignIn(_ id: UUID) {
        let known = UserDefaults.standard.stringArray(forKey: Self.answeredKey) ?? []
        guard !known.contains(id.uuidString) else { return }
        UserDefaults.standard.set(known + [id.uuidString], forKey: Self.answeredKey)
    }

    func dropRedundantDefaults(order: [UUID: Int64]) {
        let answered = Set((UserDefaults.standard.stringArray(forKey: Self.answeredKey) ?? []).compactMap(UUID.init(uuidString:)))
        let redundant = Routine.redundantDefaults(in: routines, templates: Self.seed(), order: order, answeredBeforeSignIn: answered)
        if !answered.isDisjoint(with: order.keys) || !answered.isDisjoint(with: redundant) { UserDefaults.standard.removeObject(forKey: Self.answeredKey) }
        guard !redundant.isEmpty else { return }
        for id in redundant.sorted(by: { $0.uuidString < $1.uuidString }) { delete(id) }
        PlaybackDiagnostics.shared.log("☑️ cues", "removed \(redundant.count) default cue(s) the account already had")
    }

    func restore(_ removed: Removed<Routine>) {
        routines.putBack(removed)
        save()
        ControlChangeReporter.changed(.routine, removed.item.id.uuidString)
    }

    func grouped(in choice: ModuleChoice) -> [(group: RoutineGroup, items: [Routine])] {
        RoutineGroup.allCases.compactMap { g in
            let items = routines.filter { $0.group == g && $0.triggerKind.isOn(in: choice) }.sorted { $0.nominalMinutes < $1.nominalMinutes }
            return items.isEmpty ? nil : (g, items)
        }
    }

    func moments(now: Date, wakeTime: Date?, activePodcastID: UUID? = nil) -> [DayMoment] {
        let cal = Calendar.current
        let weekday = cal.component(.weekday, from: now)

        var resolved: [(Routine, Date?)] = []
        for r in routines where r.enabled {
            if r.triggerKind == .time || r.triggerKind == .wakeUp, !r.weekdays.isEmpty, !r.weekdays.contains(weekday) { continue }
            let time: Date?
            switch r.triggerKind {
            case .time:
                time = cal.date(bySettingHour: r.hour, minute: r.minute, second: 0, of: now)
            case .earliestMeeting:
                time = wakeTime ?? cal.date(bySettingHour: r.hour, minute: r.minute, second: 0, of: now)
            case .wakeUp:
                let wake = routines.first { $0.enabled && $0.cueType == .wake && $0.id != r.id }
                time = WakeFollowing.start(on: now, plannedWake: wakeTime, wakeRoutine: wake.map { ($0.hour, $0.minute) },
                                           own: (r.hour, r.minute), minutesAfter: r.leadMinutes, calendar: cal)
            case .workoutStart, .manual, .calendarMatch:
                time = nil
            }
            resolved.append((r, time))
        }

        func order(_ pair: (Routine, Date?)) -> Int {
            if let t = pair.1 { return cal.component(.hour, from: t) * 60 + cal.component(.minute, from: t) }
            return pair.0.nominalMinutes
        }
        resolved.sort { order($0) < order($1) }

        return resolved.map { r, t in
            let status: DayMoment.Status
            if let activePodcastID, r.podcastIDs.contains(activePodcastID) {
                status = .active
            } else if r.triggerKind == .manual {
                status = .manual
            } else if let t {
                status = t <= now ? .done : .upcoming
            } else {
                status = .upcoming
            }
            return DayMoment(routine: r, time: t, status: status)
        }
    }

    private func save() {
        guard !saveIsUnsafe else {
            Self.log.fault("save() refused: no backup of a previously-corrupt routines.json exists yet, so writing now would risk destroying the only copy. Resolve by hand and relaunch.")
            return
        }
        if let data = try? JSONEncoder().encode(routines) { try? data.write(to: fileURL, options: .atomic) }
        onChange?()
    }
    private func load() -> Bool {
        var decoded: [Routine]
        switch SnapshotLoader.load(from: fileURL, as: LossyArray<Routine>.self) {
        case .empty:
            return false
        case let .loaded(lossy):
            if lossy.droppedCount > 0 {
                Self.log.error("routines.json: dropped \(lossy.droppedCount, privacy: .public) corrupt routine(s) on load; everything else loaded normally")
            }
            decoded = lossy.elements
        case let .corrupt(error, quarantinedTo):
            if let quarantinedTo {
                Self.log.error("routines.json failed to decode (\(String(describing: error), privacy: .public)); original preserved at \(quarantinedTo.lastPathComponent, privacy: .public). Starting empty (the next launch step reseeds the default cues) — customization is recoverable from the quarantine copy.")
            } else {
                saveIsUnsafe = true
                Self.log.fault("routines.json failed to decode (\(String(describing: error), privacy: .public)) AND could not be quarantined — no backup exists. Refusing to save until this is resolved by hand; the original is still at routines.json, untouched.")
            }
            return false
        }
        routines = decoded
        if let original = try? Data(contentsOf: fileURL),
           let reencoded = try? JSONEncoder().encode(routines), reencoded != original {
            save()
        }
        return true
    }

    static func seed() -> [Routine] {
        [
            CueType.wake.makeRoutine(),
            CueType.workout.makeRoutine(),
            Routine(name: "Commute", icon: "car.fill", color: .blue, triggerKind: .time,
                    hour: 8, minute: 15, weekdays: [2, 3, 4, 5, 6], autonomy: .nudge,
                    sourceLabel: "Not set", group: .day),
            Routine(name: "Focus", icon: "scope", color: .indigo, triggerKind: .time,
                    hour: 9, minute: 30, weekdays: [2, 3, 4, 5, 6], autonomy: .nudge,
                    sourceLabel: "Not set", group: .day),
            CueType.windDown.makeRoutine(),
            CueType.sleep.makeRoutine(),
        ]
    }

    #if DEBUG
    func injectStartableSample(podcastID: UUID) {
        guard !routines.contains(where: { $0.name == "Wind down walk" }) else { return }
        var routine = Routine(name: "Wind down walk", icon: "figure.walk", color: .indigo, triggerKind: .manual,
                              hour: 18, minute: 0, autonomy: .manual, sourceLabel: "Next from your shows", group: .evening)
        routine.podcastIDs = [podcastID]
        routines.append(routine)
    }

    func injectSampleForPreview() {
        routines = Self.seed()
        if ProcessInfo.processInfo.arguments.contains("--wake-following-sample") {
            routines.append(Routine(name: "Stretch", icon: "figure.cooldown", color: .green, triggerKind: .wakeUp,
                                    hour: 7, minute: 0, autonomy: .nudge, sourceLabel: "Not set",
                                    group: .morning, leadMinutes: 15))
        }
    }
    #endif
}

extension RoutineStore: CloudControlSource {
    func cloudItems(_ kind: ControlKind) -> [String: Data] {
        let encoder = JSONEncoder()
        var items: [String: Data] = [:]
        for routine in routines { items[routine.id.uuidString] = try? encoder.encode(routine) }
        return items
    }

    func applyCloud(_ kind: ControlKind, id: String, item: Data?) -> Bool {
        guard let uuid = UUID(uuidString: id) else { return true }
        guard let item else {
            delete(uuid)
            return true
        }
        guard let routine = try? JSONDecoder().decode(Routine.self, from: item), routine.id == uuid else {
            Self.log.error("a routine from another device didn't decode: \(id, privacy: .public)")
            return true
        }
        upsert(routine)
        return true
    }
}

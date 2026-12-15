#if BANANA_MODULE_FOOD
import Foundation

enum WellnessCloudRecord: Equatable {
    case meal(UUID)
    case supplement(UUID)
    case dose(supplementID: UUID, day: String)

    static let mealPrefix = "meal-"
    static let supplementPrefix = "supplement-"
    static let dosePrefix = "dose-"

    var name: String {
        switch self {
        case .meal(let id): Self.mealPrefix + id.uuidString
        case .supplement(let id): Self.supplementPrefix + id.uuidString
        case .dose(let id, let day): "\(Self.dosePrefix)\(id.uuidString)-\(day)"
        }
    }

    static func dose(_ log: SupplementLog, calendar: Calendar = .current) -> WellnessCloudRecord {
        let key = doseKey(log, calendar: calendar)
        return .dose(supplementID: key.supplementID, day: key.day)
    }

    static func doseKey(_ log: SupplementLog, calendar: Calendar = .current) -> WellnessCloudChanges.DoseKey {
        .init(supplementID: log.supplementID, day: log.day ?? dayKey(log.date, calendar: calendar))
    }

    init?(name: String) {
        if name.hasPrefix(Self.mealPrefix), let id = UUID(uuidString: String(name.dropFirst(Self.mealPrefix.count))) {
            self = .meal(id)
        } else if name.hasPrefix(Self.supplementPrefix),
                  let id = UUID(uuidString: String(name.dropFirst(Self.supplementPrefix.count))) {
            self = .supplement(id)
        } else if name.hasPrefix(Self.dosePrefix) {
            let rest = name.dropFirst(Self.dosePrefix.count)
            guard rest.count == 36 + 1 + 8, let id = UUID(uuidString: String(rest.prefix(36))),
                  rest.dropFirst(36).first == "-" else { return nil }
            let day = String(rest.suffix(8))
            guard day.allSatisfy(\.isNumber) else { return nil }
            self = .dose(supplementID: id, day: day)
        } else {
            return nil
        }
    }

    var catalogRecord: (type: String, id: String) {
        switch self {
        case .meal(let id): ("food.meal", id.uuidString)
        case .supplement(let id): ("food.supplement", id.uuidString)
        case .dose(let id, let day): ("food.dose", "\(id.uuidString)-\(day)")
        }
    }

    static func drainResult(local: Set<String>, confirmed: Set<String>, dirty: Set<String>, deletes: Set<String>,
                            present: Set<String>?) -> DrainResult {
        var result = DrainResult()
        for name in dirty.subtracting(deletes) {
            guard let record = WellnessCloudRecord(name: name)?.catalogRecord else { continue }
            result.note(\.dirty, type: record.type, id: record.id)
        }
        for name in deletes {
            guard let record = WellnessCloudRecord(name: name)?.catalogRecord else { continue }
            result.note(\.pendingDeletes, type: record.type, id: record.id)
        }
        if let present, !present.isEmpty {
            for name in local.intersection(confirmed).subtracting(present).subtracting(dirty).subtracting(deletes) {
                guard let record = WellnessCloudRecord(name: name)?.catalogRecord else { continue }
                result.note(\.absent, type: record.type, id: record.id)
            }
        }
        return result
    }

    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

struct WellnessCloudEnvelope<Item: Codable>: Codable {
    var editedAt: Date
    var item: Item
}

enum WellnessCloudPayload {
    static let unedited = Date(timeIntervalSince1970: 0)

    static func encode<Item: Codable>(_ item: Item, editedAt: Date) -> Data? {
        try? JSONEncoder().encode(WellnessCloudEnvelope(editedAt: editedAt, item: item))
    }

    static func decode<Item: Codable>(_ type: Item.Type, from data: Data) -> WellnessCloudEnvelope<Item>? {
        try? JSONDecoder().decode(WellnessCloudEnvelope<Item>.self, from: data)
    }

    static func editedAt(_ data: Data) -> Date? {
        struct Stamp: Decodable { var editedAt: Date }
        return (try? JSONDecoder().decode(Stamp.self, from: data))?.editedAt
    }
}

enum WellnessCloudConflict: Equatable {
    case adopt
    case keepLocal
    case ignore

    static func resolve(localEditedAt: Date?, remoteEditedAt: Date, deletedHere: Bool) -> Self {
        if deletedHere { return .ignore }
        if let localEditedAt, localEditedAt > remoteEditedAt { return .keepLocal }
        return .adopt
    }
}

struct WellnessCloudChanges: Equatable {
    var meals: [MealEntry] = []
    var supplements: [SupplementSchedule] = []
    var doses: [SupplementLog] = []
    var deletedMeals: Set<UUID> = []
    var deletedSupplements: Set<UUID> = []
    var deletedDoses: [DoseKey] = []
    var cascadesDoses = true

    struct DoseKey: Hashable { var supplementID: UUID; var day: String }

    var isEmpty: Bool {
        meals.isEmpty && supplements.isEmpty && doses.isEmpty
            && deletedMeals.isEmpty && deletedSupplements.isEmpty && deletedDoses.isEmpty
    }
}

struct SupplementLogIndex {
    let calendar: Calendar
    private let statuses: [WellnessCloudChanges.DoseKey: SupplementLog.Status]

    init(_ logs: [SupplementLog], calendar: Calendar) {
        self.calendar = calendar
        statuses = Dictionary(logs.lazy.map { (WellnessCloudRecord.doseKey($0, calendar: calendar), $0.status) },
                              uniquingKeysWith: { first, _ in first })
    }

    func status(_ id: UUID, on date: Date) -> SupplementLog.Status? {
        statuses[.init(supplementID: id, day: WellnessCloudRecord.dayKey(date, calendar: calendar))]
    }
}

struct WellnessCloudMerge {
    static let logCap = 2_000
    let meals: [MealEntry]?
    let supplements: [SupplementSchedule]?
    let logs: [SupplementLog]?

    init(_ changes: WellnessCloudChanges, meals: [MealEntry], supplements: [SupplementSchedule], logs: [SupplementLog],
         calendar: Calendar = .current) {
        var updatedMeals = meals, updatedSupplements = supplements, updatedLogs = logs
        Self.apply(changes, meals: &updatedMeals, supplements: &updatedSupplements, logs: &updatedLogs, calendar: calendar)
        self.meals = updatedMeals == meals ? nil : updatedMeals
        self.supplements = updatedSupplements == supplements ? nil : updatedSupplements
        self.logs = updatedLogs == logs ? nil : updatedLogs
    }

    static func apply(_ changes: WellnessCloudChanges,
                      meals: inout [MealEntry],
                      supplements: inout [SupplementSchedule],
                      logs: inout [SupplementLog],
                      calendar: Calendar = .current) {
        if !changes.meals.isEmpty || !changes.deletedMeals.isEmpty {
            var byID = Dictionary(meals.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for meal in changes.meals { byID[meal.id] = meal }
            for id in changes.deletedMeals { byID.removeValue(forKey: id) }
            meals = byID.values.sorted { $0.date > $1.date }
        }

        if !changes.supplements.isEmpty || !changes.deletedSupplements.isEmpty {
            for supplement in changes.supplements {
                if let index = supplements.firstIndex(where: { $0.id == supplement.id }) {
                    supplements[index] = supplement
                } else {
                    supplements.append(supplement)
                }
            }
            supplements.removeAll { changes.deletedSupplements.contains($0.id) }
            supplements.sort { ($0.safeHour, $0.safeMinute, $0.name) < ($1.safeHour, $1.safeMinute, $1.name) }
        }

        let cascaded = changes.cascadesDoses ? changes.deletedSupplements : []
        if !changes.doses.isEmpty || !changes.deletedDoses.isEmpty || !cascaded.isEmpty {
            let replaced = Set(changes.doses.map { WellnessCloudRecord.doseKey($0, calendar: calendar) })
                .union(changes.deletedDoses)
            logs.removeAll { log in
                cascaded.contains(log.supplementID)
                    || replaced.contains(WellnessCloudRecord.doseKey(log, calendar: calendar))
            }
            var latest: [WellnessCloudChanges.DoseKey: SupplementLog] = [:]
            for dose in changes.doses where !cascaded.contains(dose.supplementID) {
                let key = WellnessCloudRecord.doseKey(dose, calendar: calendar)
                if let existing = latest[key], existing.date >= dose.date { continue }
                latest[key] = dose
            }
            logs.append(contentsOf: latest.values)
            logs = Array(logs.sorted { $0.date > $1.date }.prefix(logCap))
        }
    }
}
#endif

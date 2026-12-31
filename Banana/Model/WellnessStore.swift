#if BANANA_MODULE_FOOD
import Foundation
import SwiftUI
import os
#if canImport(UserNotifications)
import UserNotifications
#endif

@MainActor
final class WellnessStore: ObservableObject {
    static let shared = WellnessStore()

    private nonisolated static let log = Logger(subsystem: "com.boris.banana", category: "wellness")

    @Published private(set) var meals: [MealEntry] = [] {
        didSet {
            mealRevision += 1
            portionsTask?.cancel()
            portionsTask = nil
            indexedMeals = nil
        }
    }
    private(set) var mealRevision: Int = 0
    private var portionsTask: Task<LearnedPortions.Lookup, Never>?
    private var indexedMeals: NutritionDays.Index?

    func portionLookup() async -> LearnedPortions.Lookup {
        while !Task.isCancelled {
            let revision = mealRevision
            let task = portionsTask ?? Task.detached(priority: .utility) { [meals] in
                LearnedPortions.lookup(meals, category: { FoodDatabase.food(id: $0)?.category })
            }
            portionsTask = task
            let lookup = await task.value
            if mealRevision == revision { return lookup }
        }
        return { _, _ in nil }
    }

    func mealIndex(calendar: Calendar = .current, hiding hiddenIDs: Set<String>) -> NutritionDays.Index {
        if let indexedMeals, indexedMeals.calendar == calendar, indexedMeals.hiddenIDs == hiddenIDs {
            return indexedMeals
        }
        let index = NutritionDays.Index(meals, calendar: calendar, hiding: hiddenIDs)
        indexedMeals = index
        return index
    }
    @Published private(set) var supplements: [SupplementSchedule] = []
    @Published private(set) var supplementLogs: [SupplementLog] = [] {
        didSet { logIndex = nil }
    }
    private var logIndex: SupplementLogIndex?
    @Published private(set) var workoutPlans: [WorkoutPlan] = []
    @Published private(set) var workoutCompletions: [WorkoutCompletion] = []
    @Published private(set) var foodCorrections: [String: FoodCorrection] = [:]

    var onWorkoutPlansChanged: (() -> Void)?

    private struct DecodedSnapshot: Sendable {
        var meals: [MealEntry] = []
        var supplements: [SupplementSchedule] = []
        var supplementLogs: [SupplementLog] = []
        var workoutPlans: [WorkoutPlan] = []
        var workoutCompletions: [WorkoutCompletion] = []
        var foodCorrections: [String: FoodCorrection] = [:]
    }

    private let fileURL: URL = {
        try? FileManager.default.createDirectory(at: AppSupport.directory, withIntermediateDirectories: true)
        return AppSupport.directory.appending(path: "wellness.json")
    }()
    private let persistence: WellnessPersistenceCoordinator

    private var isLoaded = false
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []
    private var needsFlushAfterLoad = false
    private var saveIsUnsafe = false
    private var saveRevision: UInt64 = 0

    func whenLoaded() async {
        if isLoaded { return }
        await withCheckedContinuation { loadWaiters.append($0) }
    }

    func flush() async {
        await persistence.flush()
    }

    private init() {
        let url = fileURL
        self.persistence = WellnessPersistenceCoordinator(fileURL: url)
        let openedAt = Date()
        Task.detached(priority: .userInitiated) { [weak self] in
            MealRepeatPersistence.cleanAbandonedStages(beside: url, before: openedAt)
            let outcome = Self.decodeAndSort(from: url)
            await MainActor.run { [weak self] in
                guard let self else { return }
                if outcome.mustRefuseSaves { self.saveIsUnsafe = true }
                if let decoded = outcome.decoded { self.merge(decoded) }
                self.isLoaded = true
                self.refreshSupplementNotificationsOnce()
                if self.needsFlushAfterLoad {
                    self.needsFlushAfterLoad = false
                    self.save()
                }
                self.resolveLoadWaiters()
            }
        }
    }

    private func resolveLoadWaiters() {
        for waiter in loadWaiters { waiter.resume() }
        loadWaiters.removeAll()
    }

    private func merge(_ decoded: DecodedSnapshot) {
        meals = Self.merged(meals, decoded.meals, sortedBy: { $0.date > $1.date })
        supplements = Self.merged(supplements, decoded.supplements, sortedBy: {
            ($0.safeHour, $0.safeMinute, $0.name) < ($1.safeHour, $1.safeMinute, $1.name)
        })
        supplementLogs = Self.merged(supplementLogs, decoded.supplementLogs, sortedBy: { $0.date > $1.date }, cap: WellnessCloudMerge.logCap)
        workoutPlans = Self.merged(workoutPlans, decoded.workoutPlans, sortedBy: { $0.createdAt > $1.createdAt })
        workoutCompletions = Self.merged(workoutCompletions, decoded.workoutCompletions, sortedBy: { $0.startedAt > $1.startedAt })
        foodCorrections = decoded.foodCorrections.merging(foodCorrections) { _, inMemory in inMemory }
    }

    private static func merged<T: Identifiable>(
        _ existing: [T], _ decoded: [T], sortedBy areInIncreasingOrder: (T, T) -> Bool, cap: Int? = nil
    ) -> [T] {
        guard !existing.isEmpty else {
            return cap.map { Array(decoded.prefix($0)) } ?? decoded
        }
        guard !decoded.isEmpty else { return existing }
        let existingIDs = Set(existing.map(\.id))
        var merged = existing
        merged.append(contentsOf: decoded.filter { !existingIDs.contains($0.id) })
        merged.sort(by: areInIncreasingOrder)
        return cap.map { Array(merged.prefix($0)) } ?? merged
    }

    private struct LoadOutcome: Sendable {
        var decoded: DecodedSnapshot?
        var mustRefuseSaves = false
    }

    private nonisolated static func decodeAndSort(from url: URL) -> LoadOutcome {
        switch WellnessSnapshotLoader.load(from: url) {
        case .empty:
            return LoadOutcome()

        case let .loaded(snapshot):
            if snapshot.droppedRecordCount > 0 {
                log.error("wellness.json: dropped \(snapshot.droppedRecordCount, privacy: .public) corrupt record(s) on load; everything else loaded normally")
            }
            let decoded = DecodedSnapshot(
                meals: snapshot.meals.sorted { $0.date > $1.date },
                supplements: snapshot.supplements.sorted {
                    ($0.safeHour, $0.safeMinute, $0.name) < ($1.safeHour, $1.safeMinute, $1.name)
                },
                supplementLogs: Array(snapshot.supplementLogs.sorted { $0.date > $1.date }.prefix(WellnessCloudMerge.logCap)),
                workoutPlans: snapshot.workoutPlans.sorted { $0.createdAt > $1.createdAt },
                workoutCompletions: snapshot.workoutCompletions.sorted { $0.startedAt > $1.startedAt },
                foodCorrections: snapshot.foodCorrections
            )
            return LoadOutcome(decoded: decoded)

        case let .corrupt(error, quarantinedTo):
            if let quarantinedTo {
                log.error("wellness.json failed to decode (\(String(describing: error), privacy: .public)); original preserved at \(quarantinedTo.lastPathComponent, privacy: .public). Starting empty — history is recoverable from the quarantine copy, and normal saves will only ever touch wellness.json from here on.")
                return LoadOutcome()
            } else {
                log.fault("wellness.json failed to decode (\(String(describing: error), privacy: .public)) AND could not be quarantined — no backup exists. Refusing to save until this is resolved by hand; the original is still at wellness.json, untouched.")
                return LoadOutcome(mustRefuseSaves: true)
            }
        }
    }

    var latestWorkoutPlan: WorkoutPlan? { workoutPlans.first }

    func addMeal(_ meal: MealEntry) {
        guard FeatureAccessStore.fitnessAllowed else { return }
        var sanitized = meal
        sanitized.name = String(sanitized.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        sanitized.items = sanitized.items.map(MealEntry.sanitizedItem)
        meals.insert(sanitized, at: 0)
        save()
        saved(.meal(sanitized.id))
        Telemetry.shared.record(.feature(.mealLogged, Self.telemetryDetail(sanitized.source)))
    }

    func addMealDurably(_ meal: MealEntry) async throws {
        var sanitized = meal
        sanitized.name = String(meal.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        sanitized.items = meal.items.map(MealEntry.sanitizedItem)
        try await commitMealEdit(.add(sanitized))
    }

    func deleteMealDurably(_ id: UUID) async throws {
        try await commitMealEdit(.remove(id))
    }

    private enum MealEdit { case add(MealEntry), remove(UUID) }

    private func commitMealEdit(_ edit: MealEdit) async throws {
        await whenLoaded()
        while true {
            try Task.checkCancellation()
            guard FeatureAccessStore.fitnessAllowed, !saveIsUnsafe else { throw CocoaError(.fileWriteNoPermission) }
            let revision = saveRevision
            var current = currentSnapshot()
            switch edit {
            case .add(let meal):
                guard !current.meals.contains(where: { $0.id == meal.id }) else { return }
                current.meals.insert(meal, at: 0)
            case .remove(let id):
                guard current.meals.contains(where: { $0.id == id }) else { return }
                current.meals.removeAll { $0.id == id }
            }
            let snapshot = current
            let url = fileURL
            let staged = try await Task.detached(priority: .userInitiated) {
                try MealRepeatPersistence.stage(snapshot, beside: url)
            }.value
            defer { try? FileManager.default.removeItem(at: staged) }
            try Task.checkCancellation()
            guard revision == saveRevision else { continue }
            saveRevision &+= 1
            let commitRevision = saveRevision
            try await persistence.commitStaged(staged, revision: commitRevision)
            guard saveRevision == commitRevision else { continue }
            meals = snapshot.meals
            switch edit {
            case .add(let meal):
                saved(.meal(meal.id))
                Telemetry.shared.record(.feature(.mealLogged, Self.telemetryDetail(meal.source)))
            case .remove(let id): deleted([.meal(id)])
            }
            return
        }
    }

    @discardableResult
    func addAssistantMeal(_ meal: MealEntry) async throws -> MealEntry {
        guard FeatureAccessStore.fitnessAllowed else { throw AssistantFailure(message: "Food is unavailable for this account.") }
        guard isLoaded, !saveIsUnsafe else {
            throw AssistantFailure(message: "Meals are not ready to save. Try again after the existing meals have loaded.")
        }
        var sanitized = meal
        sanitized.name = String(meal.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        sanitized.items = meal.items.map(MealEntry.sanitizedItem)
        guard !sanitized.items.isEmpty else { throw AssistantFailure(message: "Add at least one food before saving.") }
        while true {
            try Task.checkCancellation()
            guard FeatureAccessStore.fitnessAllowed else { throw AssistantFailure(message: "Food is unavailable for this account.") }
            guard isLoaded, !saveIsUnsafe else {
                throw AssistantFailure(message: "Meals are not ready to save. Try again after the existing meals have loaded.")
            }
            if let existing = meals.first(where: { $0.id == meal.id }) {
                var candidate = sanitized
                guard Calendar.current.isDate(existing.date, inSameDayAs: candidate.date), existing.items.count == candidate.items.count else {
                    throw AssistantFailure(message: "This draft was already saved with different contents. Prepare a new draft to save another meal.")
                }
                candidate.date = existing.date
                for index in candidate.items.indices { candidate.items[index].id = existing.items[index].id }
                guard candidate == existing else {
                    throw AssistantFailure(message: "This draft was already saved with different contents. Prepare a new draft to save another meal.")
                }
                return existing
            }
            let updated = [sanitized] + meals
            let targetSnapshot = snapshot(meals: updated)
            saveRevision &+= 1
            let commitRevision = saveRevision
            try await persistence.writeDurable(targetSnapshot, revision: commitRevision)
            guard saveRevision == commitRevision else { continue }
            meals = updated
            saved(.meal(sanitized.id))
            Telemetry.shared.record(.feature(.mealLogged, Self.telemetryDetail(sanitized.source)))
            return sanitized
        }
    }

    #if PI_DEVELOPMENT
    func setPiSampleMeals(loaded: Bool) async throws {
        guard isLoaded, !saveIsUnsafe else { throw AssistantFailure(message: "Meal storage is not ready to update sample data.") }
        while true {
            try Task.checkCancellation()
            guard isLoaded, !saveIsUnsafe else { throw AssistantFailure(message: "Meal storage is not ready to update sample data.") }
            let updated = loaded ? PiSampleMeals.adding(to: meals) : PiSampleMeals.removing(from: meals)
            guard updated.count <= 1_500 else { throw AssistantFailure(message: "There is not enough meal-history space for the sample dataset.") }
            guard updated != meals else { return }
            let targetSnapshot = snapshot(meals: updated)
            saveRevision &+= 1
            let commitRevision = saveRevision
            try await persistence.writeDurable(targetSnapshot, revision: commitRevision)
            guard saveRevision == commitRevision else { continue }
            meals = updated
            return
        }
    }
    #endif

    private func snapshot(meals: [MealEntry]) -> WellnessSnapshot {
        var value = WellnessSnapshot()
        value.meals = meals
        value.supplements = supplements; value.supplementLogs = supplementLogs
        value.workoutPlans = workoutPlans; value.workoutCompletions = workoutCompletions
        value.foodCorrections = foodCorrections
        return value
    }

    private static func telemetryDetail(_ source: MealEntry.Source) -> Telemetry.Signal.Detail {
        switch source {
        case .manual: .byHand
        case .photo: .photo
        case .barcode: .scan
        case .text: .describe
        }
    }

    func updateMeal(id: UUID, items: [MealItem], name: String, date: Date? = nil) {
        guard FeatureAccessStore.fitnessAllowed else { return }
        let updated = MealEntry.applyingUpdate(id: id, items: items, name: name, date: date, to: meals)
        guard updated != meals else { return }
        meals = updated.sorted { $0.date > $1.date }
        save()
        saved(.meal(id))
    }

    func deleteMeal(_ id: UUID) {
        guard FeatureAccessStore.fitnessAllowed else { return }
        meals.removeAll { $0.id == id }
        save()
        deleted([.meal(id)])
    }

    func upsertSupplement(_ supplement: SupplementSchedule) {
        guard FeatureAccessStore.fitnessAllowed else { return }
        var sanitized = supplement
        sanitized.name = String(sanitized.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        if sanitized.name.isEmpty { sanitized.name = sanitized.kind.label }
        sanitized.dose = String(sanitized.dose.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        sanitized.note = String(sanitized.note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        sanitized.ingredients = Array(sanitized.ingredients
            .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) }
            .filter { !$0.isEmpty }.prefix(60))
        sanitized.hour = sanitized.safeHour
        sanitized.minute = sanitized.safeMinute
        if let index = supplements.firstIndex(where: { $0.id == sanitized.id }) {
            supplements[index] = sanitized
        } else {
            supplements.append(sanitized)
        }
        supplements.sort { ($0.safeHour, $0.safeMinute, $0.name) < ($1.safeHour, $1.safeMinute, $1.name) }
        AnchoredTimingHub.shared.refreshSoon()
        save()
        saved(.supplement(sanitized.id))
    }

    func deleteSupplement(_ id: UUID) {
        guard FeatureAccessStore.fitnessAllowed else { return }
        let doses = Set(supplementLogs.filter { $0.supplementID == id }.map { WellnessCloudRecord.dose($0).name })
            .compactMap(WellnessCloudRecord.init(name:))
        supplements.removeAll { $0.id == id }
        supplementLogs.removeAll { $0.supplementID == id }
        removeNotification(id)
        save()
        deleted([.supplement(id)] + doses)
    }

    func supplementStatus(_ id: UUID, on date: Date = Date(), calendar: Calendar = .current) -> SupplementLog.Status? {
        if logIndex?.calendar != calendar { logIndex = SupplementLogIndex(supplementLogs, calendar: calendar) }
        return logIndex?.status(id, on: date)
    }

    func logSupplement(_ id: UUID, status: SupplementLog.Status, at date: Date = Date(), calendar: Calendar = .current) {
        guard FeatureAccessStore.fitnessAllowed else { return }
        let day = WellnessCloudRecord.dayKey(date, calendar: calendar)
        let key = WellnessCloudChanges.DoseKey(supplementID: id, day: day)
        let entry = SupplementLog(supplementID: id, date: date, status: status, day: day)
        let others = supplementLogs.lazy.filter { WellnessCloudRecord.doseKey($0, calendar: calendar) != key }
        supplementLogs = [entry] + others.prefix(WellnessCloudMerge.logCap - 1)
        save()
        saved(.dose(supplementID: id, day: day))
    }

    func importSupplementLogs(_ logs: [SupplementLog], calendar: Calendar = .current) {
        guard FeatureAccessStore.fitnessAllowed else { return }
        var taken = Set(supplementLogs.map { WellnessCloudRecord.doseKey($0, calendar: calendar) })
        let fresh = logs.filter { taken.insert(WellnessCloudRecord.doseKey($0, calendar: calendar)).inserted }
        guard !fresh.isEmpty else { return }
        supplementLogs = Array((supplementLogs + fresh).sorted { $0.date > $1.date }.prefix(WellnessCloudMerge.logCap))
        save()
        for log in fresh { saved(WellnessCloudRecord.dose(log, calendar: calendar)) }
    }

    func applySpaceChanges(_ changes: WellnessCloudChanges) {
        guard !changes.isEmpty else { return }
        let update = WellnessCloudMerge(changes, meals: meals, supplements: supplements, logs: supplementLogs)
        for id in changes.deletedSupplements { removeNotification(id) }
        guard update.meals != nil || update.supplements != nil || update.logs != nil else { return }
        if let updated = update.meals { meals = updated }
        if let updated = update.supplements {
            supplements = updated
            AnchoredTimingHub.shared.refreshSoon()
        }
        if let updated = update.logs { supplementLogs = updated }
        save()
    }

    private func saved(_ record: WellnessCloudRecord) {
        if SpaceSyncFlag.isOn, case .supplement(let id) = record { noteSupplementEdited(id) }
        let (type, id) = record.catalogRecord
        MoveOver.changed(type: type, ids: [id])
    }

    private func deleted(_ records: [WellnessCloudRecord]) {
        for (type, ids) in Self.byType(records) { MoveOver.deleted(type: type, ids: ids) }
    }

    private static func byType(_ records: [WellnessCloudRecord]) -> [(String, [String])] {
        Dictionary(grouping: records.map { $0.catalogRecord }, by: { $0.type })
            .map { ($0.key, $0.value.map { $0.id }) }.sorted { $0.0 < $1.0 }
    }

    func todaysIntakes(on date: Date = Date(), calendar: Calendar = .current) -> [SupplementInteractions.TimedIntake] {
        let scheduled = supplements.filter(\.enabled).map { supplement in
            SupplementInteractions.TimedIntake(
                name: supplement.name,
                minuteOfDay: supplement.safeHour * 60 + supplement.safeMinute,
                substances: SupplementInteractions.substances(
                    in: ([supplement.name, supplement.dose] + supplement.ingredients).joined(separator: " ")),
                origin: supplement.kind == .medication ? .medication : .supplement)
        }
        let eaten = meals.filter { calendar.isDate($0.date, inSameDayAs: date) }.map { meal in
            let components = calendar.dateComponents([.hour, .minute], from: meal.date)
            let names = meal.items.map(\.name).joined(separator: " ")
            return SupplementInteractions.TimedIntake(
                name: meal.name.isEmpty ? meal.items.first?.name ?? "Meal" : meal.name,
                minuteOfDay: (components.hour ?? 0) * 60 + (components.minute ?? 0),
                substances: SupplementInteractions.substances(in: "\(meal.name) \(names)"),
                origin: .food)
        }
        return scheduled + eaten
    }

    func saveWorkoutPlan(_ plan: WorkoutPlan) {
        guard FeatureAccessStore.fitnessAllowed else { return }
        workoutPlans.removeAll { $0.id == plan.id }
        workoutPlans.insert(plan, at: 0)
        workoutPlans = Array(workoutPlans.prefix(30))
        save()
        onWorkoutPlansChanged?()
        ControlChangeReporter.changed(.workoutPlan, plan.id.uuidString)
    }

    @discardableResult
    func deleteWorkoutPlan(_ id: UUID) -> Removed<WorkoutPlan>? {
        guard FeatureAccessStore.fitnessAllowed else { return nil }
        let removed = workoutPlans.take { $0.id == id }
        save()
        onWorkoutPlansChanged?()
        ControlChangeReporter.deleted(.workoutPlan, id.uuidString)
        return removed
    }

    func restoreWorkoutPlan(_ removed: Removed<WorkoutPlan>) {
        guard FeatureAccessStore.fitnessAllowed else { return }
        workoutPlans.putBack(removed)
        save()
        onWorkoutPlansChanged?()
        ControlChangeReporter.changed(.workoutPlan, removed.item.id.uuidString)
    }

    func recordWorkoutCompletion(_ completion: WorkoutCompletion) {
        guard FeatureAccessStore.fitnessAllowed else { return }
        workoutCompletions.insert(completion, at: 0)
        workoutCompletions = Array(workoutCompletions.prefix(100))
        save()
        ControlChangeReporter.changed(.workoutCompletion, completion.id.uuidString)
    }

    func learnedLookup() -> @Sendable (String) -> FoodCorrection? {
        let corrections = foodCorrections
        return { FoodCorrectionBook.lookup($0, in: corrections) }
    }

    func recordEdit(name: String, macros: NutritionMacros, serving: String, grams: Double? = nil) {
        guard FeatureAccessStore.fitnessAllowed else { return }
        FoodCorrectionBook.recordEdit(name: name, macros: macros, serving: serving, grams: grams, into: &foodCorrections)
        save()
        let key = FoodCorrectionBook.normalize(name)
        if !key.isEmpty { ControlChangeReporter.changed(.foodCorrection, key) }
    }

    private func save() {
        saveRevision &+= 1
        guard isLoaded else { needsFlushAfterLoad = true; return }
        guard !saveIsUnsafe else {
            Self.log.fault("save() refused: no backup of a previously-corrupt wellness.json exists yet, so writing now would risk destroying the only copy. Resolve by hand and relaunch.")
            return
        }
        let snapshot = currentSnapshot()
        persistence.scheduleSave(snapshot, revision: saveRevision)
    }

    private func currentSnapshot() -> WellnessSnapshot {
        var snapshot = WellnessSnapshot()
        snapshot.meals = meals
        snapshot.supplements = supplements
        snapshot.supplementLogs = supplementLogs
        snapshot.workoutPlans = workoutPlans
        snapshot.workoutCompletions = workoutCompletions
        snapshot.foodCorrections = foodCorrections
        return snapshot
    }

    private func refreshSupplementNotificationsOnce() {
        let key = "supplementNotifications.timeSensitive.v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        if !supplements.isEmpty { AnchoredTimingHub.shared.refreshSoon() }
        UserDefaults.standard.set(true, forKey: key)
    }

    private func removeNotification(_ id: UUID) {
        #if canImport(UserNotifications)
        NotificationWrites.removePending(SupplementSchedule.reminderIDs(id, from: Date()))
        #endif
    }

    #if DEBUG
    private static func previewID(_ slot: Int) -> UUID {
        UUID(uuidString: String(format: "BA9A9A00-0000-4000-8000-%012d", slot))!
    }

    #if DEBUG
    func attachPreviewPhotos(_ ids: [UUID]) {
        guard !meals.isEmpty else { return }
        meals[0].photoIDs = ids
    }
    #endif

    static var previewMealID: UUID { previewID(1) }

    func injectPreviewData() {
        meals = [
            MealEntry(id: Self.previewID(1), date: Date(), items: [
                MealItem(name: "Chicken grain bowl", serving: "1 bowl",
                         macros: .init(calories: 640, proteinGrams: 43, carbohydrateGrams: 68, fatGrams: 21),
                         confidence: 0.82),
                MealItem(name: "Greek yogurt", serving: "1 cup",
                         macros: .init(calories: 160, proteinGrams: 18, carbohydrateGrams: 9, fatGrams: 4),
                         confidence: 0.91),
            ], source: .photo),
        ]
        supplements = [
            SupplementSchedule(id: Self.previewID(10), name: "Vitamin D", dose: "1 capsule", hour: 8, minute: 0),
            SupplementSchedule(id: Self.previewID(11), name: "Magnesium", dose: "200 mg", hour: 21, minute: 30),
        ]
        if ProcessInfo.processInfo.arguments.contains("--wellness-taken") {
            supplements.insert(
                SupplementSchedule(id: Self.previewID(12), name: "Levothyroxine", kind: .medication,
                                   dose: "100 mcg", hour: 7, minute: 0),
                at: 0)
            supplements.insert(
                SupplementSchedule(id: Self.previewID(13), name: "Calcium Citrate",
                                   dose: "500 mg", hour: 7, minute: 30),
                at: 1)
        }
        supplementLogs = [.init(id: Self.previewID(20), supplementID: supplements[0].id, status: .taken)]
        workoutPlans = [DeterministicWorkoutBuilder.build(
            preferences: .init(focus: .mixed, experience: .beginner, durationMinutes: 30,
                               equipment: [.bodyweight], notes: ""))]
    }

    func injectWeekPreview(now: Date = Date(), calendar: Calendar = .current) {
        func item(_ name: String, _ serving: String, _ kcal: Double, _ p: Double, _ c: Double, _ f: Double) -> MealItem {
            MealItem(name: name, serving: serving,
                     macros: .init(calories: kcal, proteinGrams: p, carbohydrateGrams: c, fatGrams: f), confidence: 0.9)
        }
        let day = calendar.startOfDay(for: now)
        func at(_ offset: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(byAdding: .minute, value: hour * 60 + minute,
                          to: calendar.date(byAdding: .day, value: -offset, to: day) ?? day) ?? day
        }
        var slot = 100
        func meal(_ date: Date, _ name: String, _ items: [MealItem]) -> MealEntry {
            slot += 1
            return MealEntry(id: Self.previewID(slot), date: date, items: items, source: .text, name: name)
        }
        var week: [MealEntry] = [
            meal(at(0, 7, 45), "", [item("Eggs", "2 large", 156, 13, 1, 11), item("Sourdough toast", "1 slice", 120, 4, 23, 1),
                                    item("Flat white", "1 cup", 110, 6, 9, 6)]),
            meal(at(0, 12, 30), "Lunch", [item("Chicken grain bowl", "1 bowl", 640, 43, 68, 21)]),
            meal(at(0, 16, 10), "", [item("Greek yogurt", "1 cup", 160, 18, 9, 4), item("Blueberries", "\u{00BD} cup", 42, 1, 11, 0)]),
        ]
        for offset in 1...5 {
            week.append(meal(at(offset, 8, 0), "", [item("Oatmeal", "1 bowl", 310, 11, 54, 6)]))
            week.append(meal(at(offset, 13, 0), "", [item("Turkey sandwich", "1", 480 + Double(offset * 20), 32, 46, 16)]))
            if offset != 3 {
                week.append(meal(at(offset, 19, 30), "Dinner", [item("Salmon", "150 g", 310, 34, 0, 19),
                                                                item("Rice", "1 cup", 205, 4, 45, 0)]))
            }
        }
        meals = (week + meals.filter { !week.map(\.id).contains($0.id) }).sorted { $0.date > $1.date }
    }

    func injectPreviewMeals(_ extra: [MealEntry]) {
        let ids = Set(extra.map(\.id))
        meals = (extra + meals.filter { !ids.contains($0.id) }).sorted { $0.date > $1.date }
    }
    #endif
}

extension WellnessStore: CloudControlSource {
    func cloudItem(_ kind: ControlKind, id: String) -> Data? {
        let encoder = JSONEncoder()
        switch kind {
        case .workoutPlan: return workoutPlans.first { $0.id.uuidString == id }.flatMap { try? encoder.encode($0) }
        case .workoutCompletion: return workoutCompletions.first { $0.id.uuidString == id }.flatMap { try? encoder.encode($0) }
        case .foodCorrection: return foodCorrections[id].flatMap { try? encoder.encode($0) }
        default: return nil
        }
    }

    func cloudItems(_ kind: ControlKind) -> [String: Data] {
        let encoder = JSONEncoder()
        var items: [String: Data] = [:]
        switch kind {
        case .workoutPlan: for plan in workoutPlans { items[plan.id.uuidString] = try? encoder.encode(plan) }
        case .workoutCompletion: for done in workoutCompletions { items[done.id.uuidString] = try? encoder.encode(done) }
        case .foodCorrection: for (key, fix) in foodCorrections { items[key] = try? encoder.encode(fix) }
        default: break
        }
        return items
    }

    func applyCloud(_ kind: ControlKind, id: String, item: Data?) -> Bool {
        let decoder = JSONDecoder()
        switch kind {
        case .workoutPlan:
            let plan = item.flatMap { try? decoder.decode(WorkoutPlan.self, from: $0) }
            if item != nil, plan == nil { return true }
            workoutPlans.removeAll { $0.id.uuidString == id }
            if let plan {
                workoutPlans.append(plan)
                workoutPlans.sort { $0.createdAt > $1.createdAt }
            }
            save()
            onWorkoutPlansChanged?()
        case .workoutCompletion:
            let done = item.flatMap { try? decoder.decode(WorkoutCompletion.self, from: $0) }
            if item != nil, done == nil { return true }
            workoutCompletions.removeAll { $0.id.uuidString == id }
            if let done {
                workoutCompletions.append(done)
                workoutCompletions.sort { $0.startedAt > $1.startedAt }
                workoutCompletions = Array(workoutCompletions.prefix(100))
            }
            save()
        case .foodCorrection:
            let fix = item.flatMap { try? decoder.decode(FoodCorrection.self, from: $0) }
            if item != nil, fix == nil { return true }
            foodCorrections[id] = fix
            save()
        default:
            break
        }
        return true
    }
}

extension WellnessStore: HealthFood.BatchSource {
    func applyCloudBatch(_ kind: ControlKind, _ items: [(id: String, item: Data?)]) -> [String: Bool] {
        let decoder = JSONDecoder()
        var changed = false
        for (id, item) in items {
            switch kind {
            case .workoutPlan:
                let plan = item.flatMap { try? decoder.decode(WorkoutPlan.self, from: $0) }
                if item != nil, plan == nil { continue }
                workoutPlans.removeAll { $0.id.uuidString == id }
                if let plan { workoutPlans.append(plan) }
                changed = true
            case .workoutCompletion:
                let done = item.flatMap { try? decoder.decode(WorkoutCompletion.self, from: $0) }
                if item != nil, done == nil { continue }
                workoutCompletions.removeAll { $0.id.uuidString == id }
                if let done { workoutCompletions.append(done) }
                changed = true
            case .foodCorrection:
                let fix = item.flatMap { try? decoder.decode(FoodCorrection.self, from: $0) }
                if item != nil, fix == nil { continue }
                foodCorrections[id] = fix
                changed = true
            default:
                break
            }
        }
        if changed {
            switch kind {
            case .workoutPlan:
                workoutPlans.sort { $0.createdAt > $1.createdAt }
            case .workoutCompletion:
                workoutCompletions.sort { $0.startedAt > $1.startedAt }
                workoutCompletions = Array(workoutCompletions.prefix(100))
            default:
                break
            }
            save()
            if kind == .workoutPlan { onWorkoutPlansChanged?() }
        }
        return Dictionary(items.map { ($0.id, true) }, uniquingKeysWith: { first, _ in first })
    }
}

extension WellnessStore: WellnessSyncPort {
    func editedAt(_ record: WellnessCloudRecord) -> Date? {
        if case .supplement(let id) = record { return Self.supplementEdits[id.uuidString] }
        return nil
    }

    private static let supplementEditsKey = "spaceSync.supplementEditedAt"
    private static var supplementEdits: [String: Date] {
        (UserDefaults.standard.dictionary(forKey: supplementEditsKey) as? [String: Date]) ?? [:]
    }

    fileprivate func noteSupplementEdited(_ id: UUID) {
        var edits = Self.supplementEdits
        edits[id.uuidString] = Date()
        let live = Set(supplements.map(\.id.uuidString))
        UserDefaults.standard.set(edits.filter { live.contains($0.key) }, forKey: Self.supplementEditsKey)
    }
}

#endif

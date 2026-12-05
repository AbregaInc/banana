#if BANANA_MODULE_FOOD
import Foundation

struct NutritionMacros: Codable, Hashable, Sendable {
    var calories: Double = 0
    var proteinGrams: Double = 0
    var carbohydrateGrams: Double = 0
    var fatGrams: Double = 0

    private enum CodingKeys: String, CodingKey { case calories, proteinGrams, carbohydrateGrams, fatGrams }

    init(calories: Double = 0, proteinGrams: Double = 0, carbohydrateGrams: Double = 0, fatGrams: Double = 0) {
        self.calories = calories
        self.proteinGrams = proteinGrams
        self.carbohydrateGrams = carbohydrateGrams
        self.fatGrams = fatGrams
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        calories = try container.decodeIfPresent(Double.self, forKey: .calories) ?? 0
        proteinGrams = try container.decodeIfPresent(Double.self, forKey: .proteinGrams) ?? 0
        carbohydrateGrams = try container.decodeIfPresent(Double.self, forKey: .carbohydrateGrams) ?? 0
        fatGrams = try container.decodeIfPresent(Double.self, forKey: .fatGrams) ?? 0
    }

    static func + (lhs: Self, rhs: Self) -> Self {
        .init(
            calories: lhs.calories + rhs.calories,
            proteinGrams: lhs.proteinGrams + rhs.proteinGrams,
            carbohydrateGrams: lhs.carbohydrateGrams + rhs.carbohydrateGrams,
            fatGrams: lhs.fatGrams + rhs.fatGrams)
    }

    var sanitized: Self {
        .init(
            calories: calories.isFinite ? max(0, calories) : 0,
            proteinGrams: proteinGrams.isFinite ? max(0, proteinGrams) : 0,
            carbohydrateGrams: carbohydrateGrams.isFinite ? max(0, carbohydrateGrams) : 0,
            fatGrams: fatGrams.isFinite ? max(0, fatGrams) : 0)
    }
}

struct FoodReference: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var per100g: NutritionMacros

    var sourceName: String {
        switch id.split(separator: ":").first {
        case "fndds": "USDA survey foods"
        case "sr": "USDA SR Legacy"
        case "foundation": "USDA Foundation"
        case "branded": "USDA branded"
        case "myfood": "your foods"
        case "off": "Open Food Facts"
        default: "USDA"
        }
    }

    func macros(grams: Double) -> NutritionMacros {
        let factor = max(0, grams) / 100
        return NutritionMacros(calories: per100g.calories * factor,
                               proteinGrams: per100g.proteinGrams * factor,
                               carbohydrateGrams: per100g.carbohydrateGrams * factor,
                               fatGrams: per100g.fatGrams * factor)
    }
}

struct MealItem: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var serving = ""
    var macros = NutritionMacros()
    var confidence: Double?
    var grams: Double?
    var reference: FoodReference?

    private enum CodingKeys: String, CodingKey { case id, name, serving, macros, confidence, grams, reference }

    init(id: UUID = UUID(), name: String, serving: String, macros: NutritionMacros, confidence: Double? = nil,
         grams: Double? = nil, reference: FoodReference? = nil) {
        self.id = id
        self.name = name
        self.serving = serving
        self.macros = macros
        self.confidence = confidence
        self.grams = grams
        self.reference = reference
    }

    func withGrams(_ newGrams: Double) -> MealItem {
        var copy = self
        let newGrams = max(0, newGrams)
        if let reference {
            copy.macros = reference.macros(grams: newGrams)
        } else if let grams, grams > 0 {
            let factor = newGrams / grams
            copy.macros = NutritionMacros(calories: macros.calories * factor,
                                          proteinGrams: macros.proteinGrams * factor,
                                          carbohydrateGrams: macros.carbohydrateGrams * factor,
                                          fatGrams: macros.fatGrams * factor)
        }
        copy.grams = newGrams
        return copy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        serving = try container.decodeIfPresent(String.self, forKey: .serving) ?? ""
        macros = try container.decodeIfPresent(NutritionMacros.self, forKey: .macros) ?? NutritionMacros()
        confidence = try container.decodeIfPresent(Double.self, forKey: .confidence)
        grams = try? container.decodeIfPresent(Double.self, forKey: .grams)
        reference = try? container.decodeIfPresent(FoodReference.self, forKey: .reference)
    }
}

struct MealEntry: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var date = Date()
    var items: [MealItem]
    var note = ""
    var source: Source = .manual
    var name = ""
    var photoIDs: [UUID] = []
    var estimate: MealEstimate?

    enum Source: String, Codable, Hashable, Sendable { case manual, photo, barcode, text }

    init(id: UUID = UUID(), date: Date = Date(), items: [MealItem], note: String = "",
        source: Source = .manual, name: String = "", photoIDs: [UUID] = [], estimate: MealEstimate? = nil) {
        self.id = id
        self.date = date
        self.items = items
        self.note = note
        self.source = source
        self.name = name
        self.photoIDs = photoIDs
        self.estimate = estimate
    }

    private enum CodingKeys: String, CodingKey { case id, date, items, note, source, name, photoIDs, estimate }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        date = try container.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        items = try container.decode([MealItem].self, forKey: .items)
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        source = try container.decodeIfPresent(Source.self, forKey: .source) ?? .manual
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        photoIDs = (try? container.decodeIfPresent([UUID].self, forKey: .photoIDs)) ?? []
        estimate = try? container.decodeIfPresent(MealEstimate.self, forKey: .estimate)
    }

    var totals: NutritionMacros {
        items.reduce(.init()) { $0 + $1.macros.sanitized }
    }

    static func isConfident(_ items: [MealItem]) -> Bool {
        items.allSatisfy { ($0.confidence ?? 1) >= 0.9 }
    }

    var isConfident: Bool { Self.isConfident(items) }

    static func sanitizedItem(_ item: MealItem) -> MealItem {
        var item = item
        item.name = String(item.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        if item.name.isEmpty { item.name = "Food" }
        item.serving = String(item.serving.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        if item.serving.isEmpty { item.serving = "1 serving" }
        item.macros = item.macros.sanitized
        item.confidence = item.confidence.map { $0.isFinite ? min(1, max(0, $0)) : 0 }
        item.grams = item.grams.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        return item
    }

    func updating(items: [MealItem], name: String, date: Date? = nil) -> MealEntry {
        var updated = self
        updated.items = items.map(Self.sanitizedItem)
        updated.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        if let date, date.timeIntervalSinceReferenceDate.isFinite { updated.date = date }
        return updated
    }

    static func applyingUpdate(id: UUID, items: [MealItem], name: String, date: Date? = nil, to meals: [MealEntry]) -> [MealEntry] {
        guard let index = meals.firstIndex(where: { $0.id == id }) else { return meals }
        var updated = meals
        updated[index] = updated[index].updating(items: items, name: name, date: date)
        return updated
    }
}

struct MealEstimate: Codable, Hashable, Sendable {
    enum From: String, Codable, Sendable {
        case photo, words, photoAndWords
        case repeatedWords
        case repeatedPhoto
        case typed
    }

    var estimator: Int?
    var from: From
    var measured = false
    var foods: [EstimatedFood]
    var madeAt = Date()
    var confirmed: [UUID] = []

    init(estimator: Int?, from: From, measured: Bool = false, foods: [EstimatedFood], madeAt: Date = Date(),
         confirmed: [UUID] = []) {
        self.estimator = estimator
        self.from = from
        self.measured = measured
        self.foods = foods
        self.madeAt = madeAt
        self.confirmed = confirmed
    }

    private enum CodingKeys: String, CodingKey { case estimator, from, measured, foods, madeAt, confirmed }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        estimator = try? c.decodeIfPresent(Int.self, forKey: .estimator)
        from = (try? c.decodeIfPresent(From.self, forKey: .from)) ?? .words
        measured = (try? c.decodeIfPresent(Bool.self, forKey: .measured)) ?? false
        foods = (try? c.decodeIfPresent([EstimatedFood].self, forKey: .foods)) ?? []
        madeAt = (try? c.decodeIfPresent(Date.self, forKey: .madeAt)) ?? Date()
        confirmed = (try? c.decodeIfPresent([UUID].self, forKey: .confirmed)) ?? []
    }
}

struct EstimatedFood: Codable, Hashable, Sendable {
    enum Amount: String, Codable, Sendable {
        case words
        case usual
        case learned
        case guess
        case repeated
        case typed
    }

    var itemID: UUID
    var name: String
    var grams: Double?
    var calories: Double
    var referenceID: String?
    var amount: Amount
    var factor: Double?

    init(itemID: UUID, name: String, grams: Double?, calories: Double, referenceID: String?,
         amount: Amount, factor: Double? = nil) {
        self.itemID = itemID
        self.name = name
        self.grams = grams
        self.calories = calories
        self.referenceID = referenceID
        self.amount = amount
        self.factor = factor
    }

    init(_ item: MealItem, amount: Amount, factor: Double? = nil) {
        self.init(itemID: item.id, name: item.name, grams: item.grams, calories: item.macros.sanitized.calories,
                  referenceID: item.reference?.id, amount: amount, factor: factor)
    }

    private enum CodingKeys: String, CodingKey { case itemID, name, grams, calories, referenceID, amount, factor }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemID = try c.decode(UUID.self, forKey: .itemID)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        grams = try? c.decodeIfPresent(Double.self, forKey: .grams)
        calories = (try? c.decodeIfPresent(Double.self, forKey: .calories)) ?? 0
        referenceID = try? c.decodeIfPresent(String.self, forKey: .referenceID)
        amount = (try? c.decodeIfPresent(Amount.self, forKey: .amount)) ?? .guess
        factor = try? c.decodeIfPresent(Double.self, forKey: .factor)
    }
}

struct FoodCorrection: Codable, Hashable, Sendable {
    var macros: NutritionMacros
    var serving = ""
    var observedCount = 1
    var grams: Double?

    private enum CodingKeys: String, CodingKey { case macros, serving, observedCount, grams }

    init(macros: NutritionMacros, serving: String = "", observedCount: Int = 1, grams: Double? = nil) {
        self.macros = macros
        self.serving = serving
        self.observedCount = observedCount
        self.grams = grams
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        macros = try container.decode(NutritionMacros.self, forKey: .macros)
        serving = try container.decodeIfPresent(String.self, forKey: .serving) ?? ""
        observedCount = try container.decodeIfPresent(Int.self, forKey: .observedCount) ?? 1
        grams = (try? container.decodeIfPresent(Double.self, forKey: .grams)).flatMap { $0 }
    }
}

enum FoodCorrectionBook {
    static let promotionThreshold = 2
    static let toleranceFraction = 0.15

    static func normalize(_ name: String) -> String {
        name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func lookup(_ name: String, in corrections: [String: FoodCorrection]) -> FoodCorrection? {
        guard let correction = corrections[normalize(name)], correction.observedCount >= promotionThreshold else {
            return nil
        }
        return correction
    }

    static func recordEdit(name: String, macros: NutritionMacros, serving: String, grams: Double? = nil,
                            into corrections: inout [String: FoodCorrection]) {
        let key = normalize(name)
        guard !key.isEmpty else { return }
        let sanitizedMacros = macros.sanitized
        let trimmedServing = serving.trimmingCharacters(in: .whitespacesAndNewlines)
        let weight = grams.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let same: Bool
        if let existing = corrections[key] {
            if let weight, let before = existing.grams, before > 0 {
                same = caloriesWithinTolerance(existing.macros.calories / before, sanitizedMacros.calories / weight)
            } else {
                same = caloriesWithinTolerance(existing.macros.calories, sanitizedMacros.calories)
            }
        } else {
            same = false
        }
        let count = same ? (corrections[key]?.observedCount ?? 0) + 1 : 1
        corrections[key] = FoodCorrection(macros: sanitizedMacros, serving: trimmedServing, observedCount: count,
                                          grams: weight)
    }

    private static func caloriesWithinTolerance(_ a: Double, _ b: Double) -> Bool {
        guard a.isFinite, b.isFinite else { return false }
        if a == 0, b == 0 { return true }
        let reference = max(abs(a), abs(b), 1)
        return abs(a - b) / reference <= toleranceFraction
    }
}

extension SupplementSchedule {
    static let notificationPrefix = "banana.supplement."

    static func isReminder(notificationID: String) -> Bool { notificationID.hasPrefix(notificationPrefix) }

    static func reminderID(_ id: UUID, on day: Date, calendar: Calendar = .current) -> String {
        notificationPrefix + "\(id.uuidString).\(Int(calendar.startOfDay(for: day).timeIntervalSince1970))"
    }

    static func reminderIDs(_ id: UUID, from day: Date, daysAhead: Int = 7, calendar: Calendar = .current) -> [String] {
        (0...daysAhead).compactMap { calendar.date(byAdding: .day, value: $0, to: day) }
            .map { reminderID(id, on: $0, calendar: calendar) } + [notificationPrefix + id.uuidString]
    }
}

struct SupplementSchedule: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable, CaseIterable {
        case medication, supplement

        var label: String { self == .medication ? "Medication" : "Supplement" }
        var plural: String { self == .medication ? "Medications" : "Supplements" }
        var symbol: String { self == .medication ? "cross.case.fill" : "pills.fill" }
    }

    var id = UUID()
    var name: String
    var kind: Kind = .supplement
    var dose = ""
    var hour = 8
    var minute = 0
    var enabled = true
    var note = ""
    var ingredients: [String] = []
    var anchor: TimingAnchor?

    var safeHour: Int { min(23, max(0, hour)) }
    var safeMinute: Int { min(59, max(0, minute)) }

    private enum CodingKeys: String, CodingKey { case id, name, kind, dose, hour, minute, enabled, note, ingredients, anchor }

    init(id: UUID = UUID(), name: String, kind: Kind = .supplement, dose: String = "", hour: Int = 8,
         minute: Int = 0, enabled: Bool = true, note: String = "", ingredients: [String] = [],
         anchor: TimingAnchor? = nil) {
        self.anchor = anchor
        self.id = id
        self.name = name
        self.kind = kind
        self.dose = dose
        self.hour = hour
        self.minute = minute
        self.enabled = enabled
        self.note = note
        self.ingredients = ingredients
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .supplement
        dose = try container.decodeIfPresent(String.self, forKey: .dose) ?? ""
        hour = try container.decodeIfPresent(Int.self, forKey: .hour) ?? 8
        minute = try container.decodeIfPresent(Int.self, forKey: .minute) ?? 0
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        ingredients = try container.decodeIfPresent([String].self, forKey: .ingredients) ?? []
        anchor = try? container.decodeIfPresent(TimingAnchor.self, forKey: .anchor)
    }
}

struct SupplementLog: Codable, Hashable, Identifiable, Sendable {
    enum Status: String, Codable, Hashable, Sendable { case taken, skipped }

    var id = UUID()
    var supplementID: UUID
    var date = Date()
    var status: Status
    var day: String?

    private enum CodingKeys: String, CodingKey { case id, supplementID, date, status, day }

    init(id: UUID = UUID(), supplementID: UUID, date: Date = Date(), status: Status, day: String? = nil) {
        self.id = id
        self.supplementID = supplementID
        self.date = date
        self.status = status
        self.day = day
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        supplementID = try container.decode(UUID.self, forKey: .supplementID)
        date = try container.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        status = try container.decode(Status.self, forKey: .status)
        day = try? container.decodeIfPresent(String.self, forKey: .day)
    }
}

enum WorkoutFocus: String, Codable, CaseIterable, Hashable, Sendable {
    case strength, mobility, mixed

    var title: String {
        switch self {
        case .strength: return "Strength"
        case .mobility: return "Stretch"
        case .mixed: return "Strength + stretch"
        }
    }
}

enum WorkoutExperience: String, Codable, CaseIterable, Hashable, Sendable {
    case beginner, intermediate, advanced

    var title: String { rawValue.capitalized }
}

enum WorkoutEquipment: String, Codable, CaseIterable, Hashable, Sendable {
    case bodyweight, dumbbells, bench, resistanceBand

    var title: String {
        switch self {
        case .bodyweight: return "Bodyweight"
        case .dumbbells: return "Dumbbells"
        case .bench: return "Bench"
        case .resistanceBand: return "Resistance band"
        }
    }
}

struct WorkoutPreferences: Codable, Hashable, Sendable {
    var focus: WorkoutFocus = .mixed
    var experience: WorkoutExperience = .beginner
    var durationMinutes: Int = 30
    var equipment: Set<WorkoutEquipment> = [.bodyweight]
    var avoidExerciseIDs: Set<String> = []
    var notes = ""

    var sanitizedDuration: Int { min(90, max(10, durationMinutes)) }
}

enum ExerciseCategory: String, Codable, Hashable, Sendable { case strength, mobility }

enum ExerciseVisualKind: String, Codable, Hashable, Sendable {
    case squat, lunge, pushup, plank, bridge, deadBug, birdDog
    case row, overheadPress, curl
    case hipFlexorStretch, hamstringStretch, calfStretch, childPose, thoracicRotation, chestStretch
}

struct ExerciseDefinition: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var category: ExerciseCategory
    var equipment: Set<WorkoutEquipment>
    var visual: ExerciseVisualKind
    var primaryMuscles: [String]
    var instructions: [String]
    var formCues: [String]
    var defaultSets: Int
    var defaultReps: Int? = nil
    var defaultDurationSeconds: Int? = nil
    var defaultRestSeconds: Int
}

struct ExercisePrescription: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var exerciseID: String
    var sets: Int
    var reps: Int?
    var durationSeconds: Int?
    var restSeconds: Int
}

struct WorkoutPlan: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var title = ""
    var createdAt = Date()
    var focus: WorkoutFocus = .mixed
    var targetMinutes = 30
    var exercises: [ExercisePrescription]
    var rationale = ""

    private enum CodingKeys: String, CodingKey {
        case id, title, createdAt, focus, targetMinutes, exercises, rationale
    }

    init(id: UUID = UUID(), title: String, createdAt: Date = Date(), focus: WorkoutFocus,
         targetMinutes: Int, exercises: [ExercisePrescription], rationale: String = "") {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.focus = focus
        self.targetMinutes = targetMinutes
        self.exercises = exercises
        self.rationale = rationale
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        focus = try container.decodeIfPresent(WorkoutFocus.self, forKey: .focus) ?? .mixed
        targetMinutes = try container.decodeIfPresent(Int.self, forKey: .targetMinutes) ?? 30
        exercises = try container.decode([ExercisePrescription].self, forKey: .exercises)
        rationale = try container.decodeIfPresent(String.self, forKey: .rationale) ?? ""
    }
}

struct WorkoutCompletion: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var planID: UUID
    var startedAt: Date
    var endedAt: Date
    var completedExerciseIDs: [String] = []

    private enum CodingKeys: String, CodingKey { case id, planID, startedAt, endedAt, completedExerciseIDs }

    init(id: UUID = UUID(), planID: UUID, startedAt: Date, endedAt: Date, completedExerciseIDs: [String] = []) {
        self.id = id
        self.planID = planID
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.completedExerciseIDs = completedExerciseIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        planID = try container.decode(UUID.self, forKey: .planID)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        endedAt = try container.decode(Date.self, forKey: .endedAt)
        completedExerciseIDs = try container.decodeIfPresent([String].self, forKey: .completedExerciseIDs) ?? []
    }
}

enum ExerciseCatalog {
    static let all: [ExerciseDefinition] = [
        .init(id: "bodyweight-squat", name: "Bodyweight squat", category: .strength,
              equipment: [.bodyweight], visual: .squat,
              primaryMuscles: ["Quads", "Glutes"],
              instructions: ["Stand with feet about shoulder-width apart.", "Sit hips down and back while keeping the whole foot planted.", "Stand tall by driving through the floor."],
              formCues: ["Knees track in the same direction as toes.", "Keep ribs stacked over pelvis.", "Use only a depth you can control."],
              defaultSets: 3, defaultReps: 10, defaultRestSeconds: 60),
        .init(id: "reverse-lunge", name: "Reverse lunge", category: .strength,
              equipment: [.bodyweight], visual: .lunge,
              primaryMuscles: ["Quads", "Glutes"],
              instructions: ["Step one foot back and land softly on the ball of the foot.", "Lower both knees under control.", "Push through the front foot to return."],
              formCues: ["Keep the front heel down.", "Keep the front knee tracking over the foot.", "Stay tall rather than pitching forward."],
              defaultSets: 3, defaultReps: 8, defaultRestSeconds: 60),
        .init(id: "incline-pushup", name: "Incline push-up", category: .strength,
              equipment: [.bodyweight, .bench], visual: .pushup,
              primaryMuscles: ["Chest", "Triceps", "Shoulders"],
              instructions: ["Place hands on a stable raised surface.", "Lower the chest between the hands.", "Press the surface away until elbows are straight."],
              formCues: ["Keep head, ribs, hips, and heels in one line.", "Let elbows travel diagonally, not straight sideways.", "Use a higher surface if alignment breaks."],
              defaultSets: 3, defaultReps: 8, defaultRestSeconds: 60),
        .init(id: "pushup", name: "Push-up", category: .strength,
              equipment: [.bodyweight], visual: .pushup,
              primaryMuscles: ["Chest", "Triceps", "Shoulders"],
              instructions: ["Start in a strong plank with hands below shoulders.", "Lower the chest under control.", "Press back to the plank."],
              formCues: ["Keep the body moving as one unit.", "Do not let hips sag.", "Shorten the range or use an incline if needed."],
              defaultSets: 3, defaultReps: 8, defaultRestSeconds: 75),
        .init(id: "glute-bridge", name: "Glute bridge", category: .strength,
              equipment: [.bodyweight], visual: .bridge,
              primaryMuscles: ["Glutes", "Hamstrings"],
              instructions: ["Lie on your back with knees bent and feet planted.", "Drive through the feet and lift the hips.", "Pause, then lower under control."],
              formCues: ["Finish with ribs and pelvis stacked.", "Do not force the lower back into an arch.", "Keep knees tracking over feet."],
              defaultSets: 3, defaultReps: 12, defaultRestSeconds: 45),
        .init(id: "front-plank", name: "Front plank", category: .strength,
              equipment: [.bodyweight], visual: .plank,
              primaryMuscles: ["Core", "Shoulders"],
              instructions: ["Set elbows below shoulders.", "Lift knees and make a straight line from head to heels.", "Breathe while holding tension."],
              formCues: ["Keep hips level with shoulders.", "Press the floor away.", "Stop the set when alignment changes."],
              defaultSets: 3, defaultDurationSeconds: 25, defaultRestSeconds: 45),
        .init(id: "dead-bug", name: "Dead bug", category: .strength,
              equipment: [.bodyweight], visual: .deadBug,
              primaryMuscles: ["Core"],
              instructions: ["Lie on your back with hips and knees bent.", "Reach opposite arm and leg away slowly.", "Return and alternate sides."],
              formCues: ["Keep the lower ribs heavy.", "Move only as far as the trunk stays still.", "Exhale during the reach."],
              defaultSets: 3, defaultReps: 8, defaultRestSeconds: 45),
        .init(id: "bird-dog", name: "Bird dog", category: .strength,
              equipment: [.bodyweight], visual: .birdDog,
              primaryMuscles: ["Core", "Glutes", "Back"],
              instructions: ["Start on hands and knees.", "Reach opposite arm and leg long.", "Return without shifting and alternate."],
              formCues: ["Keep hips square to the floor.", "Reach long rather than high.", "Move slowly enough to stay balanced."],
              defaultSets: 3, defaultReps: 8, defaultRestSeconds: 45),
        .init(id: "one-arm-dumbbell-row", name: "One-arm dumbbell row", category: .strength,
              equipment: [.dumbbells, .bench], visual: .row,
              primaryMuscles: ["Upper back", "Biceps"],
              instructions: ["Support one hand on a stable bench and hinge at the hips.", "Pull the dumbbell toward the hip.", "Lower it until the arm is long."],
              formCues: ["Keep shoulders and hips square.", "Avoid twisting to lift the weight.", "Keep the neck in line with the spine."],
              defaultSets: 3, defaultReps: 10, defaultRestSeconds: 60),
        .init(id: "dumbbell-overhead-press", name: "Dumbbell overhead press", category: .strength,
              equipment: [.dumbbells], visual: .overheadPress,
              primaryMuscles: ["Shoulders", "Triceps"],
              instructions: ["Stand tall with dumbbells near shoulder height.", "Press overhead without leaning back.", "Lower under control."],
              formCues: ["Keep ribs stacked over pelvis.", "Finish with weights over the shoulders.", "Use a load you can control without arching."],
              defaultSets: 3, defaultReps: 8, defaultRestSeconds: 75),
        .init(id: "dumbbell-curl", name: "Dumbbell curl", category: .strength,
              equipment: [.dumbbells], visual: .curl,
              primaryMuscles: ["Biceps"],
              instructions: ["Stand tall with arms by your sides.", "Bend the elbows to raise the weights.", "Lower fully under control."],
              formCues: ["Keep elbows close to the ribs.", "Do not swing the torso.", "Use the same controlled speed both ways."],
              defaultSets: 2, defaultReps: 12, defaultRestSeconds: 45),
        .init(id: "hip-flexor-stretch", name: "Half-kneeling hip flexor stretch", category: .mobility,
              equipment: [.bodyweight], visual: .hipFlexorStretch,
              primaryMuscles: ["Hip flexors"],
              instructions: ["Kneel with one foot in front.", "Gently tuck the pelvis.", "Shift forward slightly until the front of the rear hip feels a mild stretch."],
              formCues: ["Keep the torso tall.", "Avoid arching the lower back.", "A stretch should feel mild, never sharp."],
              defaultSets: 2, defaultDurationSeconds: 30, defaultRestSeconds: 15),
        .init(id: "hamstring-stretch", name: "Supported hamstring stretch", category: .mobility,
              equipment: [.bodyweight], visual: .hamstringStretch,
              primaryMuscles: ["Hamstrings"],
              instructions: ["Extend one leg with heel down and knee softly bent.", "Hinge forward from the hips.", "Hold a mild stretch behind the thigh."],
              formCues: ["Keep the spine long.", "Do not force the knee straight.", "Back off if you feel tingling or sharp pain."],
              defaultSets: 2, defaultDurationSeconds: 30, defaultRestSeconds: 15),
        .init(id: "calf-stretch", name: "Wall calf stretch", category: .mobility,
              equipment: [.bodyweight], visual: .calfStretch,
              primaryMuscles: ["Calves"],
              instructions: ["Place hands on a wall and step one foot back.", "Keep the rear heel planted.", "Lean forward until the rear calf feels a mild stretch."],
              formCues: ["Point both feet forward.", "Keep the rear knee straight but not locked.", "Do not bounce."],
              defaultSets: 2, defaultDurationSeconds: 30, defaultRestSeconds: 15),
        .init(id: "child-pose", name: "Child's pose", category: .mobility,
              equipment: [.bodyweight], visual: .childPose,
              primaryMuscles: ["Back", "Shoulders", "Hips"],
              instructions: ["Start on hands and knees.", "Sit hips toward heels while reaching arms forward.", "Breathe into a comfortable position."],
              formCues: ["Use a smaller range if knees or hips feel pinched.", "Keep the neck relaxed.", "The position should be comfortable enough to breathe."],
              defaultSets: 2, defaultDurationSeconds: 40, defaultRestSeconds: 15),
        .init(id: "thoracic-rotation", name: "Open-book rotation", category: .mobility,
              equipment: [.bodyweight], visual: .thoracicRotation,
              primaryMuscles: ["Upper back", "Chest"],
              instructions: ["Lie on your side with knees bent and arms together.", "Rotate the top arm and chest open.", "Return slowly and repeat."],
              formCues: ["Keep knees stacked.", "Follow the moving hand with your eyes.", "Use a range that stays smooth and pain-free."],
              defaultSets: 2, defaultReps: 6, defaultRestSeconds: 15),
        .init(id: "doorway-chest-stretch", name: "Doorway chest stretch", category: .mobility,
              equipment: [.bodyweight], visual: .chestStretch,
              primaryMuscles: ["Chest", "Front shoulders"],
              instructions: ["Place a forearm on a stable doorway below shoulder height.", "Step forward gently.", "Hold a mild stretch across the chest."],
              formCues: ["Keep the shoulder down away from the ear.", "Do not force the arm behind you.", "Stop for pinching or sharp discomfort."],
              defaultSets: 2, defaultDurationSeconds: 25, defaultRestSeconds: 15),
    ]

    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    static func exercise(_ id: String) -> ExerciseDefinition? { byID[id] }
}

enum WorkoutPlanValidator {
    static func validate(_ plan: WorkoutPlan, preferences: WorkoutPreferences) -> WorkoutPlan? {
        let allowedEquipment = preferences.equipment.union([.bodyweight])
        var seen = Set<String>()
        let validated = plan.exercises.compactMap { item -> ExercisePrescription? in
            guard seen.insert(item.exerciseID).inserted,
                  let exercise = ExerciseCatalog.exercise(item.exerciseID),
                  !preferences.avoidExerciseIDs.contains(item.exerciseID),
                  exercise.equipment.isSubset(of: allowedEquipment) else { return nil }

            var copy = item
            copy.sets = min(6, max(1, copy.sets))
            copy.restSeconds = min(180, max(10, copy.restSeconds))
            if exercise.defaultReps != nil {
                copy.reps = min(30, max(1, copy.reps ?? exercise.defaultReps ?? 8))
                copy.durationSeconds = nil
            } else {
                copy.durationSeconds = min(180, max(10, copy.durationSeconds ?? exercise.defaultDurationSeconds ?? 30))
                copy.reps = nil
            }
            return copy
        }
        guard !validated.isEmpty else { return nil }

        var result = plan
        result.targetMinutes = preferences.sanitizedDuration
        result.exercises = Array(validated.prefix(12))
        result.title = String(result.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        if result.title.isEmpty { result.title = preferences.focus.title }
        result.rationale = String(result.rationale.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        return result
    }
}

enum DeterministicWorkoutBuilder {
    static func build(preferences: WorkoutPreferences, date: Date = Date()) -> WorkoutPlan {
        let allowedEquipment = preferences.equipment.union([.bodyweight])
        let categories: Set<ExerciseCategory>
        switch preferences.focus {
        case .strength: categories = [.strength]
        case .mobility: categories = [.mobility]
        case .mixed: categories = [.strength, .mobility]
        }
        let eligible = ExerciseCatalog.all.filter {
            categories.contains($0.category)
                && $0.equipment.isSubset(of: allowedEquipment)
                && !preferences.avoidExerciseIDs.contains($0.id)
        }

        let targetCount = min(10, max(3, preferences.sanitizedDuration / 6))
        var selected: [ExerciseDefinition] = []
        if preferences.focus == .mixed {
            let strength = eligible.filter { $0.category == .strength }
            let mobility = eligible.filter { $0.category == .mobility }
            selected = Array(strength.prefix(max(2, targetCount - 2))) + Array(mobility.prefix(2))
        } else {
            selected = Array(eligible.prefix(targetCount))
        }

        let prescriptions = selected.map { exercise in
            ExercisePrescription(
                exerciseID: exercise.id,
                sets: preferences.experience == .beginner ? min(2, exercise.defaultSets) : exercise.defaultSets,
                reps: exercise.defaultReps,
                durationSeconds: exercise.defaultDurationSeconds,
                restSeconds: exercise.defaultRestSeconds)
        }
        return WorkoutPlan(
            title: preferences.focus.title,
            createdAt: date,
            focus: preferences.focus,
            targetMinutes: preferences.sanitizedDuration,
            exercises: prescriptions,
            rationale: "Built from your available equipment, experience, time, and excluded movements.")
    }
}

struct WellnessSnapshot: Sendable {
    var version = 1
    var meals: [MealEntry] = []
    var supplements: [SupplementSchedule] = []
    var supplementLogs: [SupplementLog] = []
    var workoutPlans: [WorkoutPlan] = []
    var workoutCompletions: [WorkoutCompletion] = []
    var foodCorrections: [String: FoodCorrection] = [:]
    var droppedRecordCount = 0

    init() {}
}

extension WellnessSnapshot: Codable {
    private enum CodingKeys: String, CodingKey {
        case version, meals, supplements, supplementLogs, workoutPlans, workoutCompletions, foodCorrections
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1

        var dropped = 0
        func array<T: Decodable & Sendable>(_ key: CodingKeys) throws -> [T] {
            let lossy = try container.decodeIfPresent(LossyArray<T>.self, forKey: key)
            dropped += lossy?.droppedCount ?? 0
            return lossy?.elements ?? []
        }

        meals = try array(.meals)
        supplements = try array(.supplements)
        supplementLogs = try array(.supplementLogs)
        workoutPlans = try array(.workoutPlans)
        workoutCompletions = try array(.workoutCompletions)

        let corrections = try container.decodeIfPresent(LossyDictionary<FoodCorrection>.self, forKey: .foodCorrections)
        foodCorrections = corrections?.elements ?? [:]
        dropped += corrections?.droppedCount ?? 0

        droppedRecordCount = dropped
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(meals, forKey: .meals)
        try container.encode(supplements, forKey: .supplements)
        try container.encode(supplementLogs, forKey: .supplementLogs)
        try container.encode(workoutPlans, forKey: .workoutPlans)
        try container.encode(workoutCompletions, forKey: .workoutCompletions)
        try container.encode(foodCorrections, forKey: .foodCorrections)
    }
}

typealias WellnessSnapshotLoadResult = SnapshotLoadResult<WellnessSnapshot>

enum WellnessSnapshotLoader {
    static func load(from url: URL, now: Date = Date()) -> WellnessSnapshotLoadResult {
        SnapshotLoader.load(from: url, as: WellnessSnapshot.self, now: now)
    }
}
#endif

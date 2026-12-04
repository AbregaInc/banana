#if BANANA_MODULE_FOOD
import Combine
import Foundation

@MainActor
final class MealInboxStore: ObservableObject {
    static let shared = MealInboxStore()

    @Published private(set) var items: [MealInboxItem] = []

    var onChange: (() -> Void)?

    private let fileURL: URL
    private let photos: MealPhotoStore

    init(fileURL: URL = AppSupport.directory.appendingPathComponent("meal-inbox.json"),
         photos: MealPhotoStore = .shared) {
        self.fileURL = fileURL
        self.photos = photos
        load()
    }

    static let installID: String = {
        let key = "mealBacklog.installID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    func item(_ id: UUID) -> MealInboxItem? { items.first { $0.id == id } }

    var awaitingNote: [MealInboxItem] {
        items.filter { $0.state == .awaitingNote }.sorted { $0.eatenAt < $1.eatenAt }
    }

    var knownAssetIDs: Set<String> { Set(items.flatMap { $0.photos.compactMap(\.assetID) }) }

    var knownCloudKeys: Set<String> { Set(items.flatMap { $0.photos.compactMap(\.cloudKey) }) }

    func add(_ new: [MealInboxItem], offer: Bool = false) {
        guard !new.isEmpty else { return }
        var added = false
        for var item in new {
            if offer, items.contains(where: { $0.id == item.id }) { continue }
            if item.state == .ready { stampReady(&item) }
            items.removeAll { $0.id == item.id }
            items.append(item)
            if offer {
                ControlChangeReporter.offered(.mealInbox, item.id.uuidString)
            } else {
                report(item)
            }
            added = true
        }
        if added { commit() }
    }

    func addPhotos(_ refs: [MealPhotoRef], to id: UUID) {
        mutate(id) { item in
            let known = Set(item.photos.map(\.id))
            item.photos += refs.filter { !known.contains($0.id) }
            if let first = item.photos.compactMap(\.takenAt).min() { item.eatenAt = first }
        }
    }

    func answer(_ id: UUID, note: String) {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return }
        mutate(id) { item in
            item.note = note
            item.state = .ready
            item.failure = nil
            item.proposal = nil
            stampReady(&item)
        }
    }

    @discardableResult
    func changeNote(_ id: UUID, to note: String) -> MealInboxItem? {
        guard let before = item(id), var changed = before.withNote(note) else { return nil }
        stampReady(&changed)
        mutate(id) { $0 = changed }
        return before
    }

    func restore(_ previous: MealInboxItem) {
        mutate(previous.id) { $0 = previous }
    }

    func usePhotoOnly(_ id: UUID) {
        mutate(id) { item in
            guard item.hasPhotos else { return }
            item.state = .ready
            item.failure = nil
            stampReady(&item)
        }
    }

    func retry(_ id: UUID) {
        mutate(id) { item in
            guard item.state == .failed || item.state == .proposed else { return }
            if item.hasPhotos || !item.trimmedNote.isEmpty {
                item.state = .ready
                item.failure = nil
                item.proposal = nil
                stampReady(&item)
            } else {
                item.state = .awaitingNote
            }
        }
    }

    func notTheSame(_ id: UUID) {
        mutate(id) { item in
            item = RepeatPhotoMeal.notTheSame(item)
            stampReady(&item)
        }
    }

    func setEatenAt(_ id: UUID, _ date: Date) {
        mutate(id) { $0.eatenAt = date }
    }

    func propose(_ id: UUID, _ proposal: MealProposal, forNote note: String) {
        mutate(id) { item in
            guard item.state == .ready, item.note == note else { return }
            item.proposal = proposal
            item.state = .proposed
            item.failure = nil
        }
    }

    func fail(_ id: UUID, _ reason: String, forNote note: String) {
        mutate(id) { item in
            guard item.state == .ready, item.note == note else { return }
            item.state = .failed
            item.failure = reason
        }
    }

    func editProposal(_ id: UUID, items newItems: [MealItem], name: String) {
        mutate(id) { item in
            var proposal = item.proposal ?? MealProposal(name: "", items: [])
            proposal.items = newItems
            proposal.name = name
            proposal.warnings = NutritionSanity.warnings(for: newItems)
            item.proposal = proposal
            item.state = .proposed
        }
    }

    func answerPortion(_ id: UUID, itemID: UUID, grams: Double, serving: String) {
        mutate(id) { item in
            guard var proposal = item.proposal,
                  let index = proposal.items.firstIndex(where: { $0.id == itemID }) else { return }
            var food = proposal.items[index].withGrams(grams)
            food.serving = GroundedFoodEstimate.serving(serving, grams: grams)
            proposal.items[index] = food
            proposal.warnings = NutritionSanity.warnings(for: proposal.items)
            if var estimate = proposal.estimate, !estimate.confirmed.contains(itemID) {
                estimate.confirmed.append(itemID)
                proposal.estimate = estimate
            }
            item.proposal = proposal
        }
    }

    func dismiss(_ id: UUID) {
        guard let item = takeOut(id) else { return }
        discardPhotos(of: item)
    }

    @discardableResult
    func takeOut(_ id: UUID) -> MealInboxItem? {
        guard let item = item(id) else { return nil }
        items.removeAll { $0.id == id }
        ControlChangeReporter.deleted(.mealInbox, id.uuidString)
        commit()
        return item
    }

    func putBack(_ item: MealInboxItem) {
        items.removeAll { $0.id == item.id }
        items.append(item)
        ControlChangeReporter.changed(.mealInbox, item.id.uuidString)
        commit()
    }

    func discardPhotos(of item: MealInboxItem) {
        for photo in item.photos { photos.delete(photo.id) }
    }

    @discardableResult
    func log(_ ids: [UUID], into wellness: WellnessStore) -> [MealEntry] {
        var logged: [MealEntry] = []
        for id in ids {
            guard let item = item(id), let proposal = item.proposal, !proposal.items.isEmpty else { continue }
            let entry = MealBacklogDays.entry(for: item, items: proposal.items, name: proposal.name)
            wellness.addMeal(entry)
            logged.append(entry)
            items.removeAll { $0.id == id }
            ControlChangeReporter.deleted(.mealInbox, id.uuidString)
        }
        if !logged.isEmpty { commit() }
        return logged
    }

    private func stampReady(_ item: inout MealInboxItem) {
        item.readiedBy = Self.installID
        item.readiedAt = Date()
    }

    private func mutate(_ id: UUID, _ change: (inout MealInboxItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        change(&item)
        guard item != items[index] else { return }
        items[index] = item
        report(item)
        commit()
    }

    private func report(_ item: MealInboxItem) {
        ControlChangeReporter.changed(.mealInbox, item.id.uuidString)
    }

    private func commit() {
        items.sort { $0.eatenAt > $1.eatenAt }
        save()
        onChange?()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return }
        items = raw.compactMap { element in
            guard let json = try? JSONSerialization.data(withJSONObject: element) else { return nil }
            return try? JSONDecoder().decode(MealInboxItem.self, from: json)
        }
        items.sort { $0.eatenAt > $1.eatenAt }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? HealthFileProtection.write(data, to: fileURL)
    }
}

extension MealInboxStore: CloudControlSource {
    func cloudItems(_ kind: ControlKind) -> [String: Data] {
        guard kind == .mealInbox else { return [:] }
        let encoder = JSONEncoder()
        var out: [String: Data] = [:]
        for item in items { out[item.id.uuidString] = try? encoder.encode(item) }
        return out
    }

    func cloudItem(_ kind: ControlKind, id: String) -> Data? {
        guard kind == .mealInbox else { return nil }
        return items.first { $0.id.uuidString == id }.flatMap { try? JSONEncoder().encode($0) }
    }

    func applyCloud(_ kind: ControlKind, id: String, item: Data?) -> Bool {
        applyCloudBatch(kind, [(id, item)])[id] ?? true
    }
}

extension MealInboxStore: HealthFood.BatchSource {
    func applyCloudBatch(_ kind: ControlKind, _ batch: [(id: String, item: Data?)]) -> [String: Bool] {
        var changed = false
        for (id, item) in batch where kind == .mealInbox {
            guard let uuid = UUID(uuidString: id) else { continue }
            if let item {
                guard let decoded = try? JSONDecoder().decode(MealInboxItem.self, from: item) else { continue }
                items.removeAll { $0.id == uuid }
                items.append(decoded)
            } else {
                items.removeAll { $0.id == uuid }
            }
            changed = true
        }
        if changed { commit() }
        return Dictionary(batch.map { ($0.id, true) }, uniquingKeysWith: { a, _ in a })
    }
}

#if DEBUG
import CoreGraphics

extension MealInboxStore {
    func injectPreview(now: Date = Date(), calendar: Calendar = .current) {
        var slot = 0
        func previewID() -> UUID {
            slot += 1
            return UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", 900 + slot))!
        }
        func photo(_ hue: (Double, Double, Double)) -> MealPhotoRef {
            let ref = MealPhotoRef(id: previewID(), takenAt: now)
            let context = CGContext(data: nil, width: 480, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(CGColor(red: 0.55, green: 0.4, blue: 0.3, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 480, height: 480))
            context.setFillColor(CGColor(red: 0.97, green: 0.97, blue: 0.95, alpha: 1))
            context.fillEllipse(in: CGRect(x: 40, y: 40, width: 400, height: 400))
            context.setFillColor(CGColor(red: hue.0, green: hue.1, blue: hue.2, alpha: 1))
            context.fillEllipse(in: CGRect(x: 120, y: 150, width: 220, height: 160))
            context.setFillColor(CGColor(red: 0.95, green: 0.93, blue: 0.85, alpha: 1))
            context.fillEllipse(in: CGRect(x: 170, y: 250, width: 150, height: 110))
            if let image = context.makeImage(), let jpeg = MealPhotoImage.jpeg(image) {
                photos.save(jpeg, id: ref.id)
            }
            return ref
        }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        let lunch = calendar.date(bySettingHour: 12, minute: 40, second: 0, of: yesterday) ?? yesterday
        let dinner = calendar.date(bySettingHour: 19, minute: 15, second: 0, of: yesterday) ?? yesterday
        let rice = FoodReference(id: "fndds:2708403", name: "Rice, white, cooked",
                                 per100g: .init(calories: 130, proteinGrams: 2.7, carbohydrateGrams: 28.2, fatGrams: 0.3))
        let curry = FoodReference(id: "fndds:27146360", name: "Chicken curry",
                                  per100g: .init(calories: 146, proteinGrams: 12.6, carbohydrateGrams: 5.4, fatGrams: 8.4))
        let items = [
            MealItem(name: "Chicken curry", serving: "1 cup \u{00B7} 240 g", macros: curry.macros(grams: 240),
                     confidence: 0.8, grams: 240, reference: curry),
            MealItem(name: "White rice", serving: "240 g", macros: rice.macros(grams: 240),
                     confidence: 0.8, grams: 240, reference: rice),
            MealItem(name: "Mango lassi", serving: "1 glass", macros: .init(calories: 260, proteinGrams: 7, carbohydrateGrams: 45, fatGrams: 6),
                     confidence: 0.35, grams: 300),
        ]
        let logged = [photo((0.75, 0.35, 0.2)), photo((0.95, 0.85, 0.6))].map(\.id)
        WellnessStore.shared.attachPreviewPhotos(logged)
        add([
            MealInboxItem(id: previewID(), eatenAt: now.addingTimeInterval(-50 * 60), photos: [photo((0.85, 0.55, 0.2))],
                          state: .awaitingNote, origin: .scanned),
            MealInboxItem(id: previewID(), eatenAt: now.addingTimeInterval(-4 * 3_600), photos: [photo((0.3, 0.6, 0.25))],
                          note: "caesar salad, extra chicken", state: .failed, origin: .picked,
                          failure: "Apple Intelligence is busy. Try again in a bit."),
            MealInboxItem(id: previewID(), eatenAt: dinner, note: "two beers and a burger", state: .ready, origin: .typed),
            MealInboxItem(id: previewID(), eatenAt: lunch, photos: [photo((0.8, 0.5, 0.15)), photo((0.9, 0.8, 0.5))], note: "curry and rice from the indian place",
                          state: .proposed, origin: .scanned,
                          proposal: MealProposal(name: "Chicken curry with rice", items: items,
                                                 warnings: NutritionSanity.warnings(for: items),
                                                 estimate: MealEstimate(estimator: GroundedFoodEstimate.version, from: .photo, foods: [
                                                    EstimatedFood(items[0], amount: .learned, factor: 1.2),
                                                    EstimatedFood(items[1], amount: .guess),
                                                    EstimatedFood(items[2], amount: .guess),
                                                 ]))),
        ])
        if ProcessInfo.processInfo.arguments.contains("--meal-amount-preview") {
            let cucumber = Self.previewCucumber
            let snack = calendar.date(bySettingHour: 15, minute: 30, second: 0, of: yesterday) ?? yesterday
            add([MealInboxItem(id: previewID(), eatenAt: snack, photos: [photo((0.35, 0.65, 0.3))], state: .proposed,
                               origin: .scanned,
                               proposal: MealProposal(name: "Cucumber wrapped seaweed", items: [cucumber],
                                                      estimate: MealEstimate(estimator: GroundedFoodEstimate.version,
                                                                             from: .photo,
                                                                             foods: [EstimatedFood(cucumber, amount: .guess)])))])
        }
    }

    static var previewCucumber: MealItem {
        let reference = FoodReference(id: "fndds:2709784", name: "Cucumber, raw",
                                      per100g: .init(calories: 16, proteinGrams: 0.62, carbohydrateGrams: 2.95, fatGrams: 0.18))
        return MealItem(name: "Cucumber", serving: "1/2 cup \u{00B7} 60 g", macros: reference.macros(grams: 60),
                        confidence: 0.8, grams: 60, reference: reference)
    }
}
#endif
#endif

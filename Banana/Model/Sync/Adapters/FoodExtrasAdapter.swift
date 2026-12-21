#if BANANA_MODULE_FOOD
import Foundation

enum FoodKinds {
    typealias Kind = HealthFood.ControlSourceAdapter.Kind

    static let workoutPlan = Kind.codable(WorkoutPlan.self, type: "health.workoutPlan", kind: .workoutPlan) { $0.createdAt }
    static let workoutCompletion = Kind.codable(WorkoutCompletion.self, type: "health.workoutCompletion",
                                                kind: .workoutCompletion) { $0.endedAt }
    static let correction = Kind.codable(FoodCorrection.self, type: "food.correction", kind: .foodCorrection)
    static let myFood = Kind.codable(MyFood.self, type: "food.myFood", kind: .myFood) { food in
        ([food.addedAt] + food.bought).max()
    }
    static let mealInbox = Kind.codable(MealInboxItem.self, type: "food.mealInbox", kind: .mealInbox) { item in
        [item.createdAt, item.readiedAt].compactMap { $0 }.max()
    }
    static let mealPhotoFound = Kind(
        type: "food.mealPhotoFound", kind: .mealPhotoFound,
        item: { data in (try? JSONDecoder().decode(Date.self, from: data)).map { (Found(takenAt: $0), nil) } },
        data: { fields in HealthFood.decode(Found.self, fields).flatMap { try? JSONEncoder().encode($0.takenAt) } })

    struct Found: Codable, Sendable { var takenAt: Date }

    static let wellnessControls = [workoutPlan, workoutCompletion, correction]
}

@MainActor
final class MealPhotoAdapter: RecordAdapter {
    static let type = "food.mealPhoto"

    let photos: MealPhotoStore
    private let editedAt: (ControlKind, String) -> Date?
    private let hashes: HealthFood.BlobHashes

    init(photos: MealPhotoStore, editedAt: @escaping (ControlKind, String) -> Date? = { _, _ in nil },
         hashes: HealthFood.BlobHashes = .shared) {
        self.photos = photos
        self.editedAt = editedAt
        self.hashes = hashes
    }

    var types: [String] { [Self.type] }

    private func item(_ id: String) -> (any Encodable & Sendable)? {
        guard let uuid = UUID(uuidString: id), photos.has(uuid) else { return nil }
        return HealthFood.Whole(v: HealthFood.FileBlob(url: photos.url(uuid), ext: "jpg", hashes: hashes))
    }

    func snapshot(_ type: String) -> [String: any Encodable & Sendable] {
        guard type == Self.type else { return [:] }
        var items: [String: any Encodable & Sendable] = [:]
        for id in photos.cloudItemIDs(.mealPhoto) { if let item = item(id) { items[id] = item } }
        return items
    }

    func items(_ type: String, ids: Set<String>) -> [String: any Encodable & Sendable] {
        guard type == Self.type else { return [:] }
        var items: [String: any Encodable & Sendable] = [:]
        for id in ids { if let item = item(id) { items[id] = item } }
        return items
    }

    func seedClock(_ type: String, id: String) -> Date? {
        if let edited = HealthFood.ownTime(editedAt(.mealPhoto, id)) { return edited }
        guard let uuid = UUID(uuidString: id) else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: photos.url(uuid).path(percentEncoded: false)))?[.modificationDate] as? Date
    }

    func apply(_ type: String, records: [(id: String, fields: [String: JSONValue])]) -> [String: Bool] {
        Dictionary(records.map { ($0.id, true) }, uniquingKeysWith: { first, _ in first })
    }

    func remove(_ type: String, ids: [String]) {
        for id in ids { photos.applyCloud(.mealPhoto, id: id, item: nil) }
    }

    func blobFile(_ type: String, id: String, field: String) -> URL? {
        guard field == "v", let uuid = UUID(uuidString: id), photos.has(uuid) else { return nil }
        return photos.url(uuid)
    }

    func storeBlob(_ type: String, id: String, field: String, file: URL) {
        guard field == "v", let data = try? Data(contentsOf: file) else { return }
        photos.applyCloud(.mealPhoto, id: id, item: data)
    }
}
#endif

#if BANANA_MODULE_FOOD
import Combine
import Foundation
import ImageIO

@MainActor
final class MealPhotoStore: ObservableObject {
    static let shared = MealPhotoStore()

    @Published private(set) var version = 0

    let directory: URL
    private let thumbnails = NSCache<NSString, CGImage>()

    init(directory: URL = AppSupport.directory.appending(path: "MealPhotos", directoryHint: .isDirectory)) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        HealthFileProtection.protectExisting(directory)
    }

    func url(_ id: UUID) -> URL { directory.appending(path: id.uuidString + ".jpg") }

    func has(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: url(id).path(percentEncoded: false)) }

    func data(_ id: UUID) -> Data? { try? Data(contentsOf: url(id)) }

    func image(_ id: UUID) -> CGImage? {
        guard let data = data(id) else { return nil }
        return MealPhotoImage.downscaled(data, maxPixels: MealPhotoImage.keptPixels)
    }

    func thumbnail(_ id: UUID, maxPixels: Int = 240) -> CGImage? {
        let key = "\(id.uuidString)-\(maxPixels)" as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }
        guard let data = data(id), let image = MealPhotoImage.downscaled(data, maxPixels: maxPixels) else { return nil }
        thumbnails.setObject(image, forKey: key)
        return image
    }

    func save(_ jpeg: Data, id: UUID, offer: Bool = false) {
        write(jpeg, id: id)
        if offer {
            ControlChangeReporter.offered(.mealPhoto, id.uuidString)
        } else {
            ControlChangeReporter.changed(.mealPhoto, id.uuidString)
        }
    }

    func delete(_ id: UUID) {
        remove(id)
        ControlChangeReporter.deleted(.mealPhoto, id.uuidString)
    }

    func pruneOrphans(keeping referenced: Set<UUID>, now: Date = Date()) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.pathExtension == "jpg" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !referenced.contains(id) else { continue }
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            if now.timeIntervalSince(modified) > 86_400 { remove(id) }
        }
    }

    private var storedIDs: [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        return files.filter { $0.hasSuffix(".jpg") }.map { String($0.dropLast(4)) }
    }

    private func write(_ jpeg: Data, id: UUID) {
        try? HealthFileProtection.write(jpeg, to: url(id))
        version += 1
    }

    private func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: url(id))
        for size in [120, 240, 480] { thumbnails.removeObject(forKey: "\(id.uuidString)-\(size)" as NSString) }
        version += 1
    }
}

extension MealPhotoStore: CloudControlSource {
    func cloudItemIDs(_ kind: ControlKind) -> [String] {
        kind == .mealPhoto ? storedIDs : []
    }

    func cloudItem(_ kind: ControlKind, id: String) -> Data? {
        guard kind == .mealPhoto, let uuid = UUID(uuidString: id) else { return nil }
        return data(uuid)
    }

    func applyCloud(_ kind: ControlKind, id: String, item: Data?) -> Bool {
        guard kind == .mealPhoto, let uuid = UUID(uuidString: id) else { return true }
        if let item { write(item, id: uuid) } else { remove(uuid) }
        return true
    }
}
#endif

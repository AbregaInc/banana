#if BANANA_MODULE_WORKOUTS
import Foundation

enum WorkoutMotionDiskCache {
    static let version = 3

    static func load(from url: URL, sampleFileSize: Int) -> WorkoutMotionCacheEntry? {
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(WorkoutMotionCacheEntry.self, from: data),
              entry.isFresh(version: version, sampleFileSize: sampleFileSize)
        else { return nil }
        return entry
    }

    static func save(_ entry: WorkoutMotionCacheEntry, to url: URL) {
        guard let data = try? JSONEncoder().encode(entry) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

struct WorkoutMotionCacheEntry: Sendable, Codable {
    var version: Int
    var sampleFileSize: Int
    var result: WorkoutMotionAnalysis.Result?
    var handPath: WorkoutHandPath.Analysis?

    func isFresh(version: Int, sampleFileSize: Int) -> Bool {
        self.version == version && self.sampleFileSize == sampleFileSize
    }
}
#endif

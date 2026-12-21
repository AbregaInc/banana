#if BANANA_MODULE_WORKOUTS
import Foundation

struct WorkoutRecoveryCheckpoint: Codable, Equatable, Sendable {
    var sessionID: UUID
    var start: Date
    var activityType: UInt
    var name: String
    var indoor: Bool
    var paceWindowMeters: Double
    var splitDistanceMeters: Double?
    var splits: [Split] = []
    var splitSampleElapsed: TimeInterval = 0
    var splitSampleDistance: Double = 0

    struct Split: Codable, Equatable, Sendable {
        var number: Int
        var duration: TimeInterval
        var elapsed: TimeInterval
    }

    func matches(start: Date, activityType: UInt) -> Bool {
        self.activityType == activityType && abs(self.start.timeIntervalSince(start)) < 1
    }
}

struct WorkoutRecoveryStore {
    let directory: URL
    var url: URL { directory.appending(path: "active-workout.json") }

    func load() throws -> WorkoutRecoveryCheckpoint? {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        return try JSONDecoder().decode(WorkoutRecoveryCheckpoint.self, from: Data(contentsOf: url))
    }

    func save(_ value: WorkoutRecoveryCheckpoint) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try HealthFileProtection.exclude(directory)
        if let previous = try load(), previous.sessionID != value.sessionID {
            let archived = directory.appending(path: previous.sessionID.uuidString + ".interrupted.json")
            try HealthFileProtection.write(try JSONEncoder().encode(previous), to: archived)
        }
        try HealthFileProtection.write(try JSONEncoder().encode(value), to: url)
    }

    func remove(sessionID: UUID) throws {
        guard try load()?.sessionID == sessionID else { return }
        try FileManager.default.removeItem(at: url)
    }
}
#endif

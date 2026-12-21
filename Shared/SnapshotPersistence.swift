import Foundation
import Darwin

struct FailableDecodable<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

struct LossyArray<Element: Decodable & Sendable>: Decodable, Sendable {
    var elements: [Element]
    var droppedCount: Int

    init(from decoder: Decoder) throws {
        let wrapped = try [FailableDecodable<Element>](from: decoder)
        elements = wrapped.compactMap(\.value)
        droppedCount = wrapped.count - elements.count
    }
}

struct LossyDictionary<Value: Decodable & Sendable>: Decodable, Sendable {
    var elements: [String: Value]
    var droppedCount: Int

    init(from decoder: Decoder) throws {
        let wrapped = try [String: FailableDecodable<Value>](from: decoder)
        elements = wrapped.compactMapValues(\.value)
        droppedCount = wrapped.count - elements.count
    }
}

enum SnapshotLoadResult<Snapshot: Sendable>: Sendable {
    case empty
    case loaded(Snapshot)
    case corrupt(error: Error, quarantinedTo: URL?)
}

enum SnapshotLoader {
    static func load<Snapshot: Decodable & Sendable>(
        from url: URL, as type: Snapshot.Type = Snapshot.self, now: Date = Date()
    ) -> SnapshotLoadResult<Snapshot> {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return .empty }
        guard let data = try? Data(contentsOf: url) else {
            return .corrupt(error: CocoaError(.fileReadUnknown), quarantinedTo: quarantine(fileAt: url, now: now))
        }
        do {
            return .loaded(try JSONDecoder().decode(Snapshot.self, from: data))
        } catch {
            return .corrupt(error: error, quarantinedTo: quarantine(fileAt: url, now: now))
        }
    }

    @discardableResult
    static func quarantine(fileAt url: URL, now: Date = Date()) -> URL? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let stamp = formatter.string(from: now).replacingOccurrences(of: ":", with: "-")
        let base = url.deletingPathExtension().lastPathComponent
        let quarantineURL = url.deletingLastPathComponent().appending(path: "\(base).corrupt-\(stamp).json")
        guard (try? FileManager.default.copyItem(at: url, to: quarantineURL)) != nil else { return nil }
        return quarantineURL
    }
}

enum HealthFileProtection {
    static func exclude(_ url: URL) throws {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    static func protectExisting(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return }
        try? exclude(url)
    }

    static func protectApplicationPreferences() {
        #if os(macOS)
        guard ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil else { return }
        #endif
        guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        do { try protectPreferences(in: library) }
        catch { NSLog("Banana: device-backup exclusion for application preferences failed: %@", error.localizedDescription) }
    }

    static func protectPreferences(in library: URL) throws {
        let preferences = library.appending(path: "Preferences", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: true)
        try exclude(preferences)
    }

    static func stagingDirectory(beside url: URL) throws -> URL {
        let parent = url.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path(percentEncoded: false), isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CocoaError(.fileNoSuchFile)
        }
        let directory = parent.appending(path: "HealthStaging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try exclude(directory)
        return directory
    }

    static func write(_ data: Data, to url: URL) throws {
        let staged = try stagingDirectory(beside: url).appending(path: UUID().uuidString + ".tmp")
        defer { try? FileManager.default.removeItem(at: staged) }
        try data.write(to: staged, options: .atomic)
        try exclude(staged)
        try replace(staged, destination: url)
    }

    static func replace(_ staged: URL, destination: URL) throws {
        try exclude(staged)
        let result = staged.path(percentEncoded: false).withCString { source in
            destination.path(percentEncoded: false).withCString { target in Darwin.rename(source, target) }
        }
        guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    static func protectLegacyFiles(in directory: URL) {
        let names: Set<String> = ["health.json", "wellness.json", "night-motion.json",
            "meal-inbox.json", "my-foods.json", "meal-photo-found.json", "meal-photo-scan.json",
            "meal-estimate-in-flight", "Fitness", "MealPhotos", "MealPhotoPrints", "cloud-health", "SpaceSync", "HealthStaging"]
        for name in names { protectExisting(directory.appending(path: name)) }
        let bases = names.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) + ".corrupt-" }
        for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            if bases.contains(where: { file.lastPathComponent.hasPrefix($0) }) { protectExisting(file) }
        }
    }
}

#if BANANA_MODULE_PODCASTS
import Foundation
import os

@MainActor
final class NarratorVoiceStore: ObservableObject {
    static let shared = NarratorVoiceStore()

    struct Reading: Codable, Sendable {
        var gender: VoiceGender
        var confidence: Double
        var windowsUsed: Int
        var decidedAt: Date
    }

    @Published private(set) var readings: [String: Reading] = [:]

    @Published private(set) var narratorGenders: [String: Reading] = [:]

    @Published private(set) var narratorOverrides: [String: VoiceGender] = [:]

    private let log = Logger(subsystem: "com.boris.banana", category: "voice")
    private let url: URL
    private var saveTask: Task<Void, Never>?

    init(directory: URL = AppSupport.directory) {
        self.url = directory.appendingPathComponent("narrator-voices.json")
        switch SnapshotLoader.load(from: url, as: Stored.self) {
        case .empty:
            readings = [:]
        case .loaded(let stored):
            readings = stored.readings
            narratorGenders = stored.narratorGenders ?? [:]
            narratorOverrides = stored.narratorOverrides ?? [:]
        case .corrupt(let error, let quarantinedTo):
            if let legacy = Self.legacyReadings(at: url) {
                readings = legacy
                log.notice("[voice] migrated \(legacy.count, privacy: .public) episode verdict(s) from the old format")
                break
            }
            readings = [:]
            log.error("""
                [voice] could not decode \(self.url.lastPathComponent, privacy: .public) \
                (\(String(describing: error), privacy: .public)); preserved at \
                \(quarantinedTo?.lastPathComponent ?? "nowhere", privacy: .public)
                """)
        }
    }

    func reading(for episodeID: String) -> Reading? { readings[episodeID] }

    func gender(for episodeID: String) -> VoiceGender? { readings[episodeID]?.gender }

    func reading(forNarrator name: String) -> Reading? { narratorGenders[Self.key(name)] }

    func override(forNarrator name: String) -> VoiceGender? { narratorOverrides[Self.key(name)] }

    func setOverride(_ gender: VoiceGender?, forNarrator name: String) {
        let key = Self.key(name)
        guard !key.isEmpty else { return }
        if let gender { narratorOverrides[key] = gender } else { narratorOverrides[key] = nil }
        revision &+= 1
        saveSoon()
        if gender == nil { ControlChangeReporter.deleted(.narratorOverride, key) }
        else { ControlChangeReporter.changed(.narratorOverride, key) }
    }

    func voice(episodeID: String, narrator: String?) -> VoiceGender? {
        if let narrator, let byName = gender(forNarrator: narrator) { return byName }
        return gender(for: episodeID)
    }

    func gender(forNarrator name: String) -> VoiceGender? {
        narratorOverrides[Self.key(name)] ?? narratorGenders[Self.key(name)]?.gender
    }

    func record(_ reading: Reading, for episodeID: String, narrator: String? = nil) {
        readings[episodeID] = reading
        revision &+= 1
        ControlChangeReporter.changed(.narratorReading, episodeID)
        if let narrator {
            let key = Self.key(narrator)
            if !key.isEmpty, narratorGenders[key] == nil {
                narratorGenders[key] = reading
                ControlChangeReporter.changed(.narratorGender, key)
            }
        }
        saveSoon()
    }

    func narratorsNeedingAVerdict(from roster: Set<String>) -> Set<String> {
        roster.filter { narratorGenders[Self.key($0)] == nil }
    }

    private static func legacyReadings(at url: URL) -> [String: Reading]? {
        let candidates = [url] + ((try? FileManager.default.contentsOfDirectory(
            at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("narrator-voices") }
        for candidate in candidates {
            guard let data = try? Data(contentsOf: candidate),
                  let decoded = try? JSONDecoder().decode([String: Reading].self, from: data),
                  !decoded.isEmpty
            else { continue }
            return decoded
        }
        return nil
    }

    func lookup() -> @Sendable (_ episodeID: String, _ narrator: String?) -> VoiceGender? {
        let episodes = readings.mapValues(\.gender)
        let narrators = narratorGenders.mapValues(\.gender)
        let overrides = narratorOverrides
        return { episodeID, narrator in
            if let narrator {
                let key = Self.key(narrator)
                if let gender = overrides[key] ?? narrators[key] { return gender }
            }
            return episodes[episodeID]
        }
    }

    private(set) var revision = 0

    private nonisolated static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func forget(episodeID: String) {
        guard readings.removeValue(forKey: episodeID) != nil else { return }
        revision &+= 1
        saveSoon()
    }

    private struct Stored: Codable {
        var readings: [String: Reading]
        var narratorGenders: [String: Reading]?
        var narratorOverrides: [String: VoiceGender]?
    }

    private func saveSoon() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            let snapshot = Stored(readings: self.readings,
                                  narratorGenders: self.narratorGenders,
                                  narratorOverrides: self.narratorOverrides)
            do { try JSONEncoder().encode(snapshot).write(to: self.url, options: .atomic) }
            catch { self.log.error("[voice] save failed: \(error.localizedDescription, privacy: .public)") }
        }
    }
}

extension NarratorVoiceStore: CloudControlSource {
    func cloudItems(_ kind: ControlKind) -> [String: Data] {
        let encoder = JSONEncoder()
        var items: [String: Data] = [:]
        switch kind {
        case .narratorReading: for (id, reading) in readings { items[id] = try? encoder.encode(reading) }
        case .narratorGender: for (id, reading) in narratorGenders { items[id] = try? encoder.encode(reading) }
        case .narratorOverride: for (id, gender) in narratorOverrides { items[id] = try? encoder.encode(gender) }
        default: break
        }
        return items
    }

    func applyCloud(_ kind: ControlKind, id: String, item: Data?) -> Bool {
        let decoder = JSONDecoder()
        switch kind {
        case .narratorReading:
            let reading = item.flatMap { try? decoder.decode(Reading.self, from: $0) }
            if item != nil, reading == nil { return true }
            readings[id] = reading
        case .narratorGender:
            let reading = item.flatMap { try? decoder.decode(Reading.self, from: $0) }
            if item != nil, reading == nil { return true }
            narratorGenders[id] = reading
        case .narratorOverride:
            let gender = item.flatMap { try? decoder.decode(VoiceGender.self, from: $0) }
            if item != nil, gender == nil { return true }
            narratorOverrides[id] = gender
        default:
            return true
        }
        revision &+= 1
        saveSoon()
        return true
    }
}

#endif

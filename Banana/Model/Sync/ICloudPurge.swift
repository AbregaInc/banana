import Foundation

@MainActor
final class ICloudPurge {
    static let zones = ["Controls", "Meals", "Wellness", "Settings", "Fitness", "Progress"]
    static let mealsSubscriptionID = "meals-zone-changes"
    static var keys: [String] { LegacyInventory.keys.keys.filter { !LegacyKVS.keptKeys.contains($0) }.sorted() }
    static let driveItems = ["backup.plist", "previous-backup.plist", "Transcripts", "VoiceNotes"]
    static let legacyDriveItems = ["backup.plist", "previous-backup.plist"]
    static let repeatInterval: TimeInterval = 7 * 86_400

    enum LocalState {
        static let prefixes = ["ckSyncEngine.", "zonePoll."]
        static let keys = ["dbChanges.private.token", "mealsPush.subscribed.v1"]
        static let files = [
            "cloud-controls-sync.plist", "cloud-controls-fields.plist",
            "cloud-meals-sync.plist", "cloud-meals-fields.plist",
            "cloud-wellness-sync.plist", "cloud-wellness-fields.plist",
            "ckProgressRecords.json", "ckProgressConfirmed.json",
        ]
    }

    struct Situation {
        var asked: Bool
        var icloud: String?
        var move: MoveOver.State
    }

    enum Skip: Equatable {
        case notAsked
        case notFlagged
        case notFlipped(LegacyTier)
        case readersBusy(LegacyTier)
        case ranThisLaunch
        case notDue
        case noICloud
    }

    struct Report: Equatable {
        var subscriptions = 0
        var zonesDeleted = 0
        var zonesGone = 0
        var keysRemoved = 0
        var driveFiles = 0
        var legacyFiles = 0
        var legacyReachable: Bool?
        var localCleared = 0
        var failures: [String] = []
    }

    enum Outcome: Equatable {
        case skipped(Skip)
        case done(Report)
        case incomplete(Report)
    }

    struct Record: Codable, Equatable {
        var purgedAt: Date?
        var firstPurgedAt: Date?
    }

    final class LaunchMemory {
        static let shared = LaunchMemory()
        var accounts: Set<String> = []
        init() {}
    }

    struct Dependencies {
        var cloudKit: any ICloudPurgeCloudKit
        var drive: any ICloudPurgeDrive
        var keyValues: any LegacyKeyValueStore
        var keyValueCopies: UserDefaults
        var container: String
        var legacyContainer: String?
        var iCloudAllowed: Bool
        var localDefaults: UserDefaults
        var supportDirectory: URL
        var account: String
        var defaults: UserDefaults
        var mode: @MainActor (LegacyTier) -> LegacyCloudMode
        var turnOff: @MainActor (LegacyTier) -> Void
        var launch: LaunchMemory = .shared
        var now: () -> Date = { Date() }
        var log: (String) -> Void = { _ in }
    }

    let deps: Dependencies

    init(_ deps: Dependencies) { self.deps = deps }

    static func stateKey(account: String) -> String { "iCloudPurge.\(account)" }

    var record: Record {
        deps.defaults.data(forKey: Self.stateKey(account: deps.account))
            .flatMap { try? JSONDecoder().decode(Record.self, from: $0) } ?? Record()
    }

    private func save(_ record: Record) {
        if let data = try? JSONEncoder().encode(record) { deps.defaults.set(data, forKey: Self.stateKey(account: deps.account)) }
    }

    func gate(_ situation: Situation) -> Skip? {
        guard situation.asked else { return .notAsked }
        guard situation.icloud == "purge" else { return .notFlagged }
        for tier in LegacyTier.allCases {
            let phase = situation.move[tier].phase
            guard !deps.mode(tier).writes, [.flipped, .held, .off].contains(phase) else { return .notFlipped(tier) }
        }
        for tier in LegacyTier.allCases where deps.mode(tier) == .readOnly {
            let move = situation.move[tier]
            if !move.pendingDeletes.isEmpty || !move.absent.isEmpty { return .readersBusy(tier) }
        }
        return nil
    }

    private var writesNowhere: Bool { LegacyTier.allCases.allSatisfy { !deps.mode($0).writes } }

    @discardableResult
    func runIfDue(_ situation: Situation) async -> Outcome {
        if let skip = gate(situation) { return .skipped(skip) }
        guard !deps.launch.accounts.contains(deps.account) else { return .skipped(.ranThisLaunch) }
        if let last = record.purgedAt, deps.now().timeIntervalSince(last) < Self.repeatInterval { return .skipped(.notDue) }
        deps.launch.accounts.insert(deps.account)
        guard deps.iCloudAllowed else {
            deps.log("not purged: this process can't use iCloud")
            return .skipped(.noICloud)
        }
        deps.log("purging what Banana left in iCloud")
        var report = Report()

        for tier in LegacyTier.allCases where deps.mode(tier) != .off { deps.turnOff(tier) }

        if step("the meals zone's subscription", &report) {
            do {
                if try await deps.cloudKit.subscriptionIDs(container: deps.container).contains(Self.mealsSubscriptionID) {
                    switch try await deps.cloudKit.deleteSubscriptions([Self.mealsSubscriptionID], container: deps.container)[Self.mealsSubscriptionID] {
                    case .deleted?: report.subscriptions += 1
                    case .failed(let why)?: report.failures.append("subscription: \(why)")
                    case .missing?, nil: break
                    }
                }
                deps.log("meals zone subscription: \(report.subscriptions) deleted")
            } catch {
                report.failures.append("subscription: \(error.localizedDescription)")
            }
        }
        if step("the zones", &report) {
            do {
                let present = try await deps.cloudKit.zoneNames(container: deps.container).intersection(Self.zones)
                report.zonesGone = Self.zones.count - present.count
                if !present.isEmpty {
                    let results = try await deps.cloudKit.deleteZones(present.sorted(), container: deps.container)
                    for name in present.sorted() {
                        switch results[name] {
                        case .deleted?: report.zonesDeleted += 1
                        case .missing?: report.zonesGone += 1
                        case .failed(let why)?: report.failures.append("zone \(name): \(why)")
                        case nil: report.failures.append("zone \(name): no answer")
                        }
                    }
                }
                deps.log("zones: \(report.zonesDeleted) deleted, \(report.zonesGone) already gone")
            } catch {
                report.failures.append("zones: \(error.localizedDescription)")
            }
        }

        if step("the key-value keys", &report) {
            for key in Self.keys {
                LegacyKVS.keepCopyIfMissing(forKey: key, from: deps.keyValues, local: deps.keyValueCopies)
                guard deps.keyValues.object(forKey: key) != nil else { continue }
                deps.keyValues.removeObject(forKey: key)
                report.keysRemoved += 1
            }
            deps.keyValues.synchronize()
            deps.log("key-value store: \(report.keysRemoved) of \(Self.keys.count) key(s) removed, \(LegacyKVS.keptKeys.count) kept")
        }

        if step("iCloud Drive", &report) {
            if let documents = await deps.drive.documents(container: deps.container) {
                for item in Self.driveItems {
                    do { report.driveFiles += try await deps.drive.remove(documents.appendingPathComponent(item)) } catch {
                        report.failures.append("Drive \(item): \(error.localizedDescription)")
                    }
                }
                deps.log("iCloud Drive: \(report.driveFiles) file(s) removed")
            } else {
                report.failures.append("iCloud Drive isn't available")
            }
        }

        if let legacy = deps.legacyContainer, step("the legacy container", &report) {
            if let documents = await deps.drive.documents(container: legacy) {
                report.legacyReachable = true
                for item in Self.legacyDriveItems {
                    do { report.legacyFiles += try await deps.drive.remove(documents.appendingPathComponent(item)) } catch {
                        report.failures.append("legacy \(item): \(error.localizedDescription)")
                    }
                }
                deps.log("legacy container \(legacy): \(report.legacyFiles) file(s) removed")
            } else {
                report.legacyReachable = false
                deps.log("⚠️ legacy container \(legacy): this build can't reach it (not in its entitlements); nothing deleted there")
            }
        }

        report.localCleared = clearLocalState()
        deps.log("local sync state: \(report.localCleared) item(s) cleared")

        guard report.failures.isEmpty else {
            deps.log("purge incomplete, tried again at the next launch: \(report.failures.joined(separator: "; "))")
            return .incomplete(report)
        }
        let now = deps.now()
        var kept = record
        kept.purgedAt = now
        kept.firstPurgedAt = kept.firstPurgedAt ?? now
        save(kept)
        deps.log("purged; again in a week while the account asks (kept on this device: the service has no field for it)")
        return .done(report)
    }

    private func step(_ name: String, _ report: inout Report) -> Bool {
        guard writesNowhere else {
            report.failures.append("\(name): a tier writes iCloud again")
            deps.log("⚠️ not deleting \(name): a tier on this device writes iCloud")
            return false
        }
        return true
    }

    private func clearLocalState() -> Int {
        var cleared = 0
        let defaults = deps.localDefaults
        for key in defaults.dictionaryRepresentation().keys
        where LocalState.prefixes.contains(where: key.hasPrefix) || LocalState.keys.contains(key) {
            defaults.removeObject(forKey: key)
            if defaults.object(forKey: key) == nil { cleared += 1 }
        }
        for name in LocalState.files {
            let url = deps.supportDirectory.appendingPathComponent(name)
            if (try? FileManager.default.removeItem(at: url)) != nil { cleared += 1 }
        }
        return cleared
    }
}

enum ICloudPurgeOutcome: Equatable {
    case deleted
    case missing
    case failed(String)
}

@MainActor protocol ICloudPurgeCloudKit {
    func zoneNames(container: String) async throws -> Set<String>
    func deleteZones(_ names: [String], container: String) async throws -> [String: ICloudPurgeOutcome]
    func subscriptionIDs(container: String) async throws -> Set<String>
    func deleteSubscriptions(_ ids: [String], container: String) async throws -> [String: ICloudPurgeOutcome]
}

@MainActor protocol ICloudPurgeDrive {
    func documents(container: String) async -> URL?
    func remove(_ url: URL) async throws -> Int
}

#if BANANA_MODULE_WORKOUTS
import Foundation

@MainActor protocol HealthSnapshotPort: AnyObject {
    var hasData: Bool { get }
    func snapshotMaker() -> @Sendable () -> Data?
    var snapshotDate: Date? { get }
    func adoptSnapshot(file: URL) async throws
}

struct SnapshotPace: Codable, Equatable, Sendable {
    static let interval: TimeInterval = 60 * 60

    var lastPublished: Date?
    var due: Date?

    mutating func changed(urgent: Bool, now: Date) -> Date {
        if urgent || lastPublished.map({ now.timeIntervalSince($0) >= Self.interval }) ?? true {
            due = nil
            return now
        }
        let next = lastPublished!.addingTimeInterval(Self.interval)
        due = min(due ?? next, next)
        return due!
    }

    mutating func published(at now: Date) {
        lastPublished = now
        due = nil
    }
}

@MainActor
final class HealthSnapshotAdapter: RecordAdapter {
    static let type = "health.snapshot"
    static let id = "health-cache"

    let port: any HealthSnapshotPort
    let isHub: Bool
    var reports: HealthFood.Reports
    private let files: SnapshotFiles
    private let now: () -> Date
    private let schedule: (_ at: Date, _ work: @escaping @MainActor () -> Void) -> Void
    private let defaults: UserDefaults
    private static let paceKey = "spaceSync.healthSnapshotPace"
    private(set) var pace: SnapshotPace
    private var scheduled = false

    init(port: any HealthSnapshotPort, isHub: Bool, directory: URL, reports: HealthFood.Reports = .moveOver,
         defaults: UserDefaults = .standard, now: @escaping () -> Date = { Date() },
         schedule: ((Date, @escaping @MainActor () -> Void) -> Void)? = nil) {
        self.port = port
        self.isHub = isHub
        self.reports = reports
        files = SnapshotFiles(directory: directory)
        self.defaults = defaults
        self.now = now
        self.schedule = schedule ?? { date, work in
            Task { @MainActor in
                let wait = max(0, date.timeIntervalSinceNow)
                try? await Task.sleep(for: .seconds(wait))
                work()
            }
        }
        pace = defaults.data(forKey: Self.paceKey).flatMap { try? JSONDecoder().decode(SnapshotPace.self, from: $0) }
            ?? SnapshotPace()
        if isHub, let due = pace.due { wait(until: max(due, now().addingTimeInterval(5))) }
    }

    var types: [String] { [Self.type] }

    func snapshotChanged(urgent: Bool) {
        guard isHub else { return }
        let at = pace.changed(urgent: urgent, now: now())
        if at <= now() {
            publish()
        } else {
            wait(until: at)
        }
        savePace()
    }

    private func wait(until at: Date) {
        guard !scheduled else { return }
        scheduled = true
        schedule(at) { [weak self] in
            guard let self else { return }
            self.scheduled = false
            guard let due = self.pace.due else { return }
            if due <= self.now() { self.publish() } else { self.wait(until: due) }
        }
    }

    private func publish() {
        pace.published(at: now())
        savePace()
        reports.changed(Self.type, [Self.id])
    }

    private func savePace() {
        if let data = try? JSONEncoder().encode(pace) { defaults.set(data, forKey: Self.paceKey) }
    }

    func snapshot(_ type: String) -> [String: any Encodable & Sendable] {
        guard type == Self.type, isHub, port.hasData else { return [:] }
        return [Self.id: HealthFood.Whole(v: SnapshotBlob(make: port.snapshotMaker(), files: files))]
    }

    func seedClock(_ type: String, id: String) -> Date? { port.snapshotDate }

    func apply(_ type: String, records: [(id: String, fields: [String: JSONValue])]) -> [String: Bool] {
        Dictionary(records.map { ($0.id, true) }, uniquingKeysWith: { first, _ in first })
    }

    func remove(_ type: String, ids: [String]) {}

    func blobFile(_ type: String, id: String, field: String) -> URL? {
        guard field == "v", isHub else { return nil }
        return files.latest
    }

    func blobFile(_ type: String, id: String, field: String, sha: String) -> URL? {
        guard field == "v", isHub else { return nil }
        return files.file(sha: sha)
    }

    func installBlob(_ type: String, id: String, field: String, file: URL) async throws {
        guard field == "v", !isHub else { return }
        try await port.adoptSnapshot(file: file)
    }
}

final class SnapshotFiles: @unchecked Sendable {
    private let lock = NSLock()
    private let directory: URL
    private var newest: URL?

    init(directory: URL) {
        self.directory = directory
        HealthFood.makeUnbackedDirectory(directory)
    }

    var latest: URL? {
        lock.lock()
        defer { lock.unlock() }
        return newest
    }

    func file(sha: String) -> URL? {
        let url = directory.appending(path: "health-\(sha).packed")
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
    }

    func write(_ data: Data) -> BlobReference? {
        let sha = HealthFood.BlobHashes.sha256(of: data)
        let url = directory.appending(path: "health-\(sha).packed")
        if !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        }
        lock.lock()
        let previous = newest
        newest = url
        lock.unlock()
        let keep = Set([url.lastPathComponent, previous?.lastPathComponent].compactMap { $0 })
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        for name in names where name.hasPrefix("health-") && name.hasSuffix(".packed") && !keep.contains(name) {
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
        return BlobReference(sha256: sha, size: Int64(data.count), ext: "packed")
    }
}

struct SnapshotBlob: Encodable, Sendable {
    let make: @Sendable () -> Data?
    let files: SnapshotFiles

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let data = make(), let reference = files.write(data) {
            try container.encode(reference.value)
        } else {
            try container.encodeNil()
        }
    }
}

@MainActor protocol WorkoutSyncPort: AnyObject {
    var summaries: [FitnessSessionSummary] { get }
    func samplesFile(_ id: UUID) -> URL?
    func adoptSpaceSummaries(_ summaries: [FitnessSessionSummary])
    func adoptSpaceWorkout(_ summary: FitnessSessionSummary, samples: URL) async -> Bool
    func removeSpaceWorkouts(_ ids: [UUID])
    @discardableResult func installSpaceSamples(_ id: UUID, from file: URL) -> Bool
    func editedAt(_ id: UUID) -> Date?
}

@MainActor
final class WorkoutAdapter: RecordAdapter {
    static let type = "health.workout"
    static let samples = "samples"

    let port: any WorkoutSyncPort
    let isHub: Bool
    var hooks: HealthFood.EngineHooks
    private let hashes: HealthFood.BlobHashes
    private let staging: URL
    private let refsFile: URL?
    private var known: [String: BlobReference]
    private var replacing: [String: FitnessSessionSummary] = [:]
    private var staged: [String: URL] = [:]
    private var ownTimes: [String: Date] = [:]
    private var confirmed: Set<String> = []
    private var wanted: [String: Want]
    private let wantedFile: URL?
    private var pumping = false
    private var wake: Task<Void, Never>?
    private var replaceAttempts: [String: Int] = [:]
    var now: () -> Date = { Date() }
    var retryBase: TimeInterval = 5

    private struct Want: Codable { var attempts = 0; var notBefore = Date.distantPast }

    private func backoff(_ attempts: Int) -> TimeInterval {
        min(retryBase * pow(2, Double(max(0, attempts - 1))), 1_800)
    }

    init(port: any WorkoutSyncPort, isHub: Bool, hooks: HealthFood.EngineHooks = .none, directory: URL,
         hashes: HealthFood.BlobHashes = .shared) {
        self.port = port
        self.isHub = isHub
        self.hooks = hooks
        self.hashes = hashes
        staging = directory.appending(path: "staged", directoryHint: .isDirectory)
        refsFile = directory.appending(path: "workout-samples.json")
        HealthFood.makeUnbackedDirectory(staging)
        known = refsFile.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: KnownRef].self, from: $0) }?
            .mapValues { BlobReference(sha256: $0.sha, size: $0.size, ext: "samples") } ?? [:]
        wantedFile = directory.appending(path: "workout-samples-wanted.json")
        wanted = wantedFile.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: Want].self, from: $0) } ?? [:]
        if isHub, !wanted.isEmpty { wakeUp(at: Date().addingTimeInterval(10)) }
    }

    private struct KnownRef: Codable { var sha: String; var size: Int64 }

    var types: [String] { [Self.type] }

    private func item(_ summary: FitnessSessionSummary) -> any Encodable & Sendable {
        let id = summary.id.uuidString
        return WorkoutItem(summary: summary,
                           samples: HealthFood.FileBlob(url: port.samplesFile(summary.id), ext: "samples",
                                                        known: known[id], hashes: hashes))
    }

    func snapshot(_ type: String) -> [String: any Encodable & Sendable] {
        guard type == Self.type else { return [:] }
        var items: [String: any Encodable & Sendable] = [:]
        var own: [String: Date] = [:]
        for summary in port.summaries {
            items[summary.id.uuidString] = item(summary)
            own[summary.id.uuidString] = summary.edit?.editedAt ?? summary.end ?? summary.start
        }
        ownTimes = own
        return items
    }

    func items(_ type: String, ids: Set<String>) -> [String: any Encodable & Sendable] {
        guard type == Self.type else { return [:] }
        var items: [String: any Encodable & Sendable] = [:]
        for summary in port.summaries where ids.contains(summary.id.uuidString) {
            items[summary.id.uuidString] = item(summary)
            ownTimes[summary.id.uuidString] = summary.edit?.editedAt ?? summary.end ?? summary.start
        }
        return items
    }

    func seedClock(_ type: String, id: String) -> Date? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        return HealthFood.ownTime(port.editedAt(uuid)) ?? ownTimes[id]
    }

    func apply(_ type: String, records: [(id: String, fields: [String: JSONValue])]) -> [String: Bool] {
        var results: [String: Bool] = [:]
        var plain: [FitnessSessionSummary] = []
        var fetch: [String] = [], want: [String] = []
        var knownChanged = false
        let local = Dictionary(port.summaries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for record in records {
            guard let summary = HealthFood.decode(FitnessSessionSummary.self, record.fields),
                  summary.id.uuidString == record.id, summary.hasPlausibleStart else {
                results[record.id] = true
                continue
            }
            let reference = record.fields[Self.samples]?.blobReference
            if let reference, known[record.id] != reference {
                known[record.id] = reference
                knownChanged = true
            }
            let file = port.samplesFile(summary.id)
            let sameFile = confirmed.remove(record.id) != nil
                || (file.flatMap { hashes.cachedReference(of: $0, ext: "samples") }?.sha256 == reference?.sha256)
            if let reference, file != nil, !sameFile, let mine = local[summary.id], !WorkoutEdits.sameRecording(mine, summary) {
                if let ready = staged[record.id] {
                    replacing[record.id] = nil
                    staged[record.id] = nil
                    results[record.id] = false
                    replace(summary, with: ready)
                } else {
                    results[record.id] = false
                    if replacing[record.id] == nil { fetch.append(record.id) }
                    replacing[record.id] = summary
                }
                continue
            }
            plain.append(summary)
            results[record.id] = true
            if isHub, file == nil, reference != nil { want.append(record.id) }
        }
        if !plain.isEmpty { port.adoptSpaceSummaries(plain) }
        if knownChanged { saveKnown() }
        for id in fetch { fetchRecording(id) }
        if !want.isEmpty {
            for id in want where wanted[id] == nil { wanted[id] = Want() }
            saveWanted()
            pump()
        }
        return results
    }

    private func pump() {
        guard !pumping else { return }
        pumping = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            while let id = self.wanted.filter({ $0.value.notBefore <= self.now() }).keys.sorted().first {
                guard let uuid = UUID(uuidString: id), self.port.summaries.contains(where: { $0.id == uuid }) else {
                    self.wanted[id] = nil
                    continue
                }
                let fetched = await self.hooks.ensureBlob(Self.type, id, Self.samples)
                if fetched || self.port.samplesFile(uuid) != nil {
                    self.wanted[id] = nil
                } else {
                    var want = self.wanted[id] ?? Want()
                    want.attempts += 1
                    want.notBefore = self.now().addingTimeInterval(self.backoff(want.attempts))
                    self.wanted[id] = want
                }
                self.saveWanted()
            }
            self.pumping = false
            if let next = self.wanted.values.map(\.notBefore).min() { self.wakeUp(at: next) }
        }
    }

    private func wakeUp(at date: Date) {
        wake?.cancel()
        wake = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.pump()
        }
    }

    private func saveWanted() {
        guard let wantedFile else { return }
        if let data = try? JSONEncoder().encode(wanted) { try? data.write(to: wantedFile, options: .atomic) }
    }

    var wantedRecordings: Set<String> { Set(wanted.keys) }

    private func fetchRecording(_ id: String) {
        let hooks = self.hooks
        Task { @MainActor [weak self] in
            guard await hooks.ensureBlob(Self.type, id, Self.samples) else {
                guard let self else { return }
                self.replacing[id] = nil
                let attempts = (self.replaceAttempts[id] ?? 0) + 1
                self.replaceAttempts[id] = attempts
                try? await Task.sleep(for: .seconds(self.backoff(attempts)))
                await hooks.replay([Self.type])
                return
            }
            guard let self else { return }
            self.replaceAttempts[id] = nil
            guard let summary = self.replacing[id] else { return }
            self.replacing[id] = nil
            guard let file = self.staged[id] else {
                self.confirmed.insert(id)
                await hooks.replay([Self.type])
                return
            }
            self.staged[id] = nil
            self.replace(summary, with: file)
        }
    }

    private func replace(_ summary: FitnessSessionSummary, with file: URL) {
        let hooks = self.hooks
        let port = self.port
        Task { @MainActor in
            _ = await port.adoptSpaceWorkout(summary, samples: file)
            try? FileManager.default.removeItem(at: file)
            await hooks.replay([Self.type])
        }
    }

    func remove(_ type: String, ids: [String]) {
        let uuids = ids.compactMap(UUID.init(uuidString:))
        guard !uuids.isEmpty else { return }
        port.removeSpaceWorkouts(uuids)
        for id in ids { known[id] = nil }
        saveKnown()
    }

    func blobFile(_ type: String, id: String, field: String) -> URL? {
        guard field == Self.samples, let uuid = UUID(uuidString: id) else { return nil }
        return port.samplesFile(uuid)
    }

    func storeBlob(_ type: String, id: String, field: String, file: URL) {
        guard field == Self.samples, let uuid = UUID(uuidString: id) else { return }
        if replacing[id] != nil {
            let kept = staging.appending(path: "\(id).samples")
            try? FileManager.default.removeItem(at: kept)
            guard (try? FileManager.default.moveItem(at: file, to: kept)) != nil
                    || (try? FileManager.default.copyItem(at: file, to: kept)) != nil else { return }
            staged[id] = kept
        } else if port.samplesFile(uuid) == nil {
            port.installSpaceSamples(uuid, from: file)
        }
    }

    private func saveKnown() {
        guard let refsFile else { return }
        let plain = known.mapValues { KnownRef(sha: $0.sha256, size: $0.size) }
        if let data = try? JSONEncoder().encode(plain) { try? data.write(to: refsFile, options: .atomic) }
    }
}

struct WorkoutItem: Encodable, Sendable {
    let summary: FitnessSessionSummary
    let samples: HealthFood.FileBlob

    private enum Keys: String, CodingKey { case samples }

    func encode(to encoder: Encoder) throws {
        try summary.encode(to: encoder)
        guard let reference = samples.reference else { return }
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(reference.value, forKey: .samples)
    }
}

@MainActor protocol HealthRequestPort: AnyObject {
    associatedtype Request: Codable & Sendable & Identifiable where Request.ID == UUID
    var requests: [Request] { get }
    var outcomes: [UUID: String] { get }
    func adoptRequests(_ requests: [Request], done: Set<UUID>)
    func removeRequests(_ ids: [UUID])
    func askedAt(_ request: Request) -> Date
}

@MainActor
final class HealthRequestsAdapter<Port: HealthRequestPort>: RecordAdapter {
    let type: String
    let port: Port

    init(type: String, port: Port) {
        self.type = type
        self.port = port
    }

    var types: [String] { [type] }

    func snapshot(_ type: String) -> [String: any Encodable & Sendable] {
        guard type == self.type else { return [:] }
        let outcomes = port.outcomes
        var items: [String: any Encodable & Sendable] = [:]
        for request in port.requests {
            items[request.id.uuidString] = RequestItem(request: request, outcome: outcomes[request.id])
            ownTimes[request.id.uuidString] = port.askedAt(request)
        }
        return items
    }

    private var ownTimes: [String: Date] = [:]

    func seedClock(_ type: String, id: String) -> Date? { ownTimes[id] }

    func apply(_ type: String, records: [(id: String, fields: [String: JSONValue])]) -> [String: Bool] {
        let requests = records.compactMap { record -> Port.Request? in
            guard let value = record.fields["request"], !value.isNull,
                  let request = try? CanonicalJSON.decode(Port.Request.self, from: value),
                  request.id.uuidString == record.id else { return nil }
            return request
        }
        let done = Set(records.filter { !($0.fields["outcome"]?.isNull ?? true) }.compactMap { UUID(uuidString: $0.id) })
        if !requests.isEmpty { port.adoptRequests(requests, done: done) }
        return Dictionary(records.map { ($0.id, true) }, uniquingKeysWith: { first, _ in first })
    }

    func remove(_ type: String, ids: [String]) {
        let uuids = ids.compactMap(UUID.init(uuidString:))
        if !uuids.isEmpty { port.removeRequests(uuids) }
    }

    func blobFile(_ type: String, id: String, field: String) -> URL? { nil }
    func storeBlob(_ type: String, id: String, field: String, file: URL) {}
}

struct RequestItem<R: Encodable & Sendable>: Encodable, Sendable {
    let request: R
    let outcome: String?

    private enum Keys: String, CodingKey { case request, outcome }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(request, forKey: .request)
        try container.encodeIfPresent(outcome, forKey: .outcome)
    }
}
#endif

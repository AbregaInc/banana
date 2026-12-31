import Foundation
import os

actor SpaceSync {
    struct Configuration: Sendable {
        var device: String
        var isHub: Bool
        var catalog: DataCatalog
        var space: String?
        var debounce: Duration = .seconds(2)
        var batchSize = 500
        var batchBytes = 1_500_000
        var blobRetryBase: Double = 5
        var storageRetryMilliseconds: Int64 = 900_000
        var now: @Sendable () -> Date = { Date() }
        var log: @Sendable (String) -> Void = { _ in }
        var holdWhilePassing: (@Sendable (_ reason: String) async -> @Sendable () async -> Void)?
        var bodyAccess: @Sendable () -> Bool = { true }
        var historyStatusChanged: @MainActor @Sendable (SpaceSync, Set<String>) -> Void = { _, _ in }
        var uploadsAtOnce = 4
        var downloadsAtOnce = 4

        init(device: String, isHub: Bool, catalog: DataCatalog, space: String? = nil) {
            self.device = device
            self.isHub = isHub
            self.catalog = catalog
            self.space = space
        }
    }

    enum HubPresence: Sendable, Equatable {
        case unknown
        case seeded(Set<String>)
        case none
    }

    struct Status: Sendable, Equatable {
        var cursor: Int64
        var epoch: String?
        var pendingRecords: Int
        var seeded: Set<String>
        var waitingToSeed: Set<String>
        var awaitingPhoneSet: Set<String>
        var healthConsent: Bool
        var offset: Int64
        var isSeeded: Bool
        var refused: Int
        var blobsWanted: Int
        var historyBlocked: Bool
    }

    let mirror: RecordMirror
    let transport: SyncTransport
    let config: Configuration
    nonisolated let journal: LocalEditJournal?

    private var clock: HLCClock
    private var adapters: [String: AdapterRef] = [:]
    private nonisolated let intents: LocalIntents
    private var hub: HubPresence = .unknown
    private(set) var healthConsent = false
    private var consentWithdrawnAt: Int64?
    private var withdrawalConfirmedAt: Int64?
    private var healthRows = false
    private var seeded: Set<String> = []
    private var wantSeed: Set<String> = []
    private var awaitingPhoneSet: Set<String> = []
    private var arrivals: [String: Set<String>] = [:]
    private var cursor: Int64 = 0
    private var storageRetries: [RecordKey: Int64] = [:]
    private var storageWake: Task<Void, Never>?
    private var blockedTypes: Set<String> = []
    private var historyBlocked: Bool { !blockedTypes.isEmpty }
    private var blobRetryAfter: Int64 = 0
    private var epoch: String?
    private var seedAcknowledgedReported = false
    private var onSeedAcknowledged: (@Sendable () async -> Void)?
    private var onHealthConsent: (@Sendable (Bool) async -> Void)?
    private var stopped = false

    private var locked = false
    private var lockWaiters: [CheckedContinuation<Void, Never>] = []
    private var requested = 0
    private var completed = 0
    private var passAgain = false
    private var debounceTask: Task<Void, Never>?
    private var batchLimit = 500

    private var blobBackoff: [String: (attempts: Int, notBefore: Int64)] = [:]
    private var blobDrain: Task<Void, Never>?
    private var blobWake: Task<Void, Never>?

    private static let logger = Logger(subsystem: "com.boris.banana", category: "space-sync")

    init(mirror: RecordMirror, transport: SyncTransport, config: Configuration, journal: LocalEditJournal? = nil) throws {
        self.mirror = mirror
        self.transport = transport
        self.config = config
        self.journal = journal
        intents = LocalIntents(journal: journal)
        let health = config.catalog.healthTypes
        let saved = try mirror.read { tx -> SavedState in
            SavedState(
                hlc: try tx.meta(Meta.hlc, as: HLCState.self) ?? HLCState(),
                cursor: try tx.meta(Meta.cursor, as: Int64.self) ?? 0,
                epoch: try tx.meta(Meta.epoch, as: String.self),
                seeded: try tx.meta(Meta.seeded, as: Set<String>.self) ?? [],
                wantSeed: try tx.meta(Meta.wantSeed, as: Set<String>.self) ?? [],
                awaitingPhoneSet: try tx.meta(Meta.awaitingPhoneSet, as: Set<String>.self) ?? [],
                healthConsent: try tx.meta(Meta.healthConsent, as: Bool.self) ?? false,
                consentWithdrawnAt: try tx.meta(Meta.consentWithdrawnAt, as: Int64.self),
                withdrawalConfirmedAt: try tx.meta(Meta.withdrawalConfirmedAt, as: Int64.self),
                seedAcknowledged: try tx.meta(Meta.seedAcknowledged, as: Bool.self) ?? false,
                healthRows: try tx.hasRecords(types: health))
        }
        clock = HLCClock(device: config.device, state: saved.hlc)
        cursor = saved.cursor
        epoch = saved.epoch
        seeded = saved.seeded
        wantSeed = saved.wantSeed
        awaitingPhoneSet = saved.awaitingPhoneSet
        healthConsent = saved.healthConsent
        consentWithdrawnAt = saved.consentWithdrawnAt
        withdrawalConfirmedAt = saved.withdrawalConfirmedAt
        seedAcknowledgedReported = saved.seedAcknowledged
        healthRows = saved.healthRows
        batchLimit = config.batchSize
    }

    private struct SavedState {
        var hlc: HLCState, cursor: Int64, epoch: String?, seeded: Set<String>, wantSeed: Set<String>
        var awaitingPhoneSet: Set<String>, healthConsent: Bool, consentWithdrawnAt: Int64?
        var withdrawalConfirmedAt: Int64?, seedAcknowledged: Bool, healthRows: Bool
    }

    private enum Meta {
        static let hlc = "hlc", cursor = "cursor", epoch = "epoch", seeded = "seeded", wantSeed = "wantSeed"
        static let awaitingPhoneSet = "awaitingPhoneSet", healthConsent = "healthConsent"
        static let consentWithdrawnAt = "consentWithdrawnAt", withdrawalConfirmedAt = "withdrawalConfirmedAt"
        static let seedAcknowledged = "seedAcknowledged"
        static let touchedAwaiting = "touchedAwaiting"
    }

    private var nowMs: Int64 { HLCClock.ms(config.now()) }

    func registerAdapter(_ adapter: any RecordAdapter) async {
        let ref = AdapterRef(adapter)
        let types = await MainActor.run { ref.adapter.types }
        var joined: [String] = []
        for type in types {
            if config.catalog[type] == nil { log("adapter type \(type) is not in the catalog: ignored"); continue }
            adapters[type] = ref
            joined.append(type)
        }
        await replay(types: joined)
    }

    func stop() {
        stopped = true
        debounceTask?.cancel()
        storageWake?.cancel()
        blobDrain?.cancel()
        blobWake?.cancel()
    }

    func setHealthConsent(_ granted: Bool) async {
        if granted {
            consentWithdrawnAt = nil
            withdrawalConfirmedAt = nil
            saveMeta { tx in
                try tx.setMeta(Meta.consentWithdrawnAt, Optional<Int64>.none)
                try tx.setMeta(Meta.withdrawalConfirmedAt, Optional<Int64>.none)
            }
            guard !healthConsent else { return }
            healthConsent = true
            saveMeta { try $0.setMeta(Meta.healthConsent, true) }
        } else {
            guard healthConsent || healthRows else { return }
            withdraw(confirmedAt: nil)
        }
        notifyConsent(granted)
    }

    func consentWithdrawalConfirmed() {
        withdrawalConfirmedAt = nowMs
        saveMeta { try $0.setMeta(Meta.withdrawalConfirmedAt, self.withdrawalConfirmedAt) }
    }

    private func notifyConsent(_ granted: Bool) {
        if let handler = onHealthConsent { Task { await handler(granted) } }
    }

    func setHubPresence(_ presence: HubPresence) async {
        guard presence != hub else { return }
        hub = presence
        if !wantSeed.isEmpty || !awaitingPhoneSet.isEmpty { await syncNow(reason: "hub seeded") }
    }

    func setSeedAcknowledgedHandler(_ handler: (@Sendable () async -> Void)?) { onSeedAcknowledged = handler }
    func setHealthConsentHandler(_ handler: (@Sendable (Bool) async -> Void)?) { onHealthConsent = handler }

    nonisolated func isApplying(type: String, id: String) -> Bool { intents.isSuppressed(type, id) }

    nonisolated func changed(type: String, ids: [String]) {
        if intents.note(type, ids, .changed) { Task { await self.scheduleDebounced() } }
    }

    nonisolated func deleted(type: String, ids: [String]) {
        if intents.note(type, ids, .deleted) { Task { await self.scheduleDebounced() } }
    }

    nonisolated func offered(type: String, ids: [String]) {
        if intents.note(type, ids, .offered) { Task { await self.scheduleDebounced() } }
    }

    private var seedsWithoutHub: Set<String> = []
    private var refusalsRechecked: Set<String> = []

    func seed(types: [String], waitsForHub: Bool = true) async {
        if !waitsForHub { seedsWithoutHub.formUnion(types) }
        wantSeed.formUnion(types)
        saveMeta { try $0.setMeta(Meta.wantSeed, self.wantSeed) }
        await syncNow(reason: "seed")
    }

    func seedArrived(type: String, ids: [String]) async {
        arrivals[type, default: []].formUnion(ids)
        await syncNow(reason: "drain")
    }

    func replay(types: [String]) async {
        await acquire()
        defer { release() }
        for type in types.sorted() { await replayWaiting(type: type, only: nil) }
    }

    private var pullsCompleted = 0

    func exchange(type: String, sent: [String], reason: String) async -> [String: Int64]? {
        await acquire()
        defer { release() }
        guard !stopped else { return nil }
        let before = pullsCompleted
        await pass(reason: reason)
        guard pullsCompleted > before else { return nil }
        guard intents.pendingIDs(type).union(journal?.ids(type: type) ?? []).isDisjoint(with: sent) else { return nil }
        let unsent = read { tx in try sent.contains { try tx.pending(RecordKey(type: type, id: $0)) != nil } } ?? true
        return unsent ? nil : accountOrder(type: type)
    }

    func accountOrder(type: String) -> [String: Int64] {
        let stored = read { try $0.records(type: type) } ?? []
        return Dictionary(uniqueKeysWithValues: stored.compactMap { record in
            record.state.isVisible ? record.seq.map { (record.key.id, $0) } : nil
        })
    }

    var isSeeded: Bool { computeIsSeeded() }
    var hasPulledEverything: Bool { pullsCompleted > 0 }

    var holdsRecordsFromAnotherDevice: Bool {
        read { try $0.hasRecord(notWrittenBy: config.device) } ?? false
    }

    func status() -> Status {
        let counts = read { tx in (try tx.pendingCount(), try tx.refusedCount(), try tx.wantedCount()) } ?? (0, 0, 0)
        return Status(cursor: cursor, epoch: epoch, pendingRecords: counts.0, seeded: seeded, waitingToSeed: wantSeed,
                      awaitingPhoneSet: awaitingPhoneSet, healthConsent: healthConsent, offset: clock.state.offset,
                      isSeeded: computeIsSeeded(), refused: counts.1, blobsWanted: counts.2, historyBlocked: historyBlocked)
    }

    private func scheduleDebounced() {
        guard !stopped else { return }
        debounceTask?.cancel()
        let quiet = config.debounce
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: quiet)
            guard !Task.isCancelled else { return }
            await self?.syncNow(reason: "change")
        }
    }

    func syncNow(reason: String) async {
        requested += 1
        let ticket = requested
        await acquire()
        defer { release() }
        guard completed < ticket, !stopped else { return }
        let letGo = await config.holdWhilePassing?(reason)
        var rounds = 0
        repeat {
            let target = requested
            passAgain = false
            await pass(reason: reason)
            completed = target
            rounds += 1
        } while passAgain && rounds < 3 && !stopped
        await letGo?()
    }

    private func acquire() async {
        guard locked else { locked = true; return }
        await withCheckedContinuation { lockWaiters.append($0) }
    }

    private func release() {
        if lockWaiters.isEmpty { locked = false } else { lockWaiters.removeFirst().resume() }
    }

    private func reportStorageHolds() async {
        let types = Set(storageRetries.keys.map(\.type))
        guard !stopped, blockedTypes != types else { return }
        blockedTypes = types
        await config.historyStatusChanged(self, types)
    }

    private func scheduleStorageRetry() {
        storageWake?.cancel()
        storageWake = nil
        guard !stopped, !storageRetries.isEmpty else { return }
        let now = nowMs
        let next = storageRetries.values.lazy.filter { $0 > now }.min()
        let wait = next.map { $0 - now } ?? config.storageRetryMilliseconds
        storageWake = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(wait))
            await self?.retryWaitingRecords()
        }
    }

    private func retryWaitingRecords() async {
        guard !Task.isCancelled, !stopped else { return }
        storageWake = nil
        await syncNow(reason: "cloud storage retry")
    }

    private func pass(reason: String) async {
        batchLimit = config.batchSize
        blobsSentThisPass = 0
        var recordsSent = 0
        defer {
            scheduleStorageRetry()
            if recordsSent > 0 || blobsSentThisPass > 0 {
                let waiting = read { try $0.pendingCount() } ?? 0
                log("\(reason): sent \(recordsSent) record(s) and \(blobsSentThisPass) blob(s); \(waiting) record(s) waiting")
            }
        }
        await seedWaitingTypes()
        await seedArrivals()
        await resendRefusalsTheAppNowEncodesDifferently()
        await collectLocalEdits()
        for type in adapters.keys.sorted() where seeded.contains(type) {
            await replayWaiting(type: type, only: .redeliver)
        }

        var sentThisPass = Set<RecordKey>(), restampedThisPass = Set<RecordKey>()
        var pullComplete = false
        var rounds = 0
        while rounds < 100_000, !stopped {
            rounds += 1
            let (changes, keys) = await nextBatch(excluding: &sentThisPass)
            let sentAt = config.now()
            let answer: SyncAnswer
            do {
                answer = try await transport.sync(SyncRequest(space: config.space, device: config.device,
                                                              since: cursor, changes: changes))
            } catch let error as SyncTransportError where error.isTooLarge && !changes.isEmpty {
                if changes.count > 1 {
                    batchLimit = max(1, changes.count / 2)
                    sentThisPass.subtract(keys)
                    log("\(reason): request too large; \(batchLimit) record(s) a request from now on in this pass")
                } else {
                    refuseLocally(keys[0], reason: "too_large")
                }
                continue
            } catch {
                log(Self.failureLine(reason: reason, changes: changes, error: error))
                return
            }
            recordsSent += answer.applied.count
            let outcome = await process(answer, sentAt: sentAt, receivedAt: config.now())
            if outcome.restart {
                passAgain = true
                return
            }
            for key in outcome.restamped where !restampedThisPass.contains(key) {
                restampedThisPass.insert(key)
                sentThisPass.remove(key)
            }
            if changes.isEmpty && !answer.more {
                pullComplete = true
                pullsCompleted += 1
                break
            }
        }
        if pullComplete {
            if historyBlocked, let pending = read({ try Set($0.pendingKeys()) }) {
                storageRetries = storageRetries.filter { pending.contains($0.key) }
                await reportStorageHolds()
            }
            await adoptPhoneSets()
            await tellPullCompleted()
        }
        await reportSeedIfAcknowledged()
        kickBlobDrain()
    }

    private func nextBatch(excluding sent: inout Set<RecordKey>) async -> ([SyncRequest.Change], [RecordKey]) {
        guard let pendingKeys = read({ try $0.pendingKeys() }) else { return ([], []) }
        let now = nowMs
        let keys = storageRetries.isEmpty ? pendingKeys : pendingKeys.filter { (storageRetries[$0] ?? 0) <= now }
        await uploadAhead(Array(keys.filter { !sent.contains($0) && mayWrite($0.type) }.prefix(batchLimit)))
        var changes: [SyncRequest.Change] = [], included: [RecordKey] = []
        var bytes = 0
        for key in keys where !sent.contains(key) && mayWrite(key.type) {
            if changes.count >= batchLimit { break }
            guard let pending = read({ try $0.pending(key) }) ?? nil else { sent.insert(key); continue }
            guard let change = await prepare(pending) else { sent.insert(key); continue }
            let size = (try? CanonicalJSON.string(CanonicalJSON.value(of: change)).utf8.count) ?? 0
            if !changes.isEmpty && bytes + size > config.batchBytes { break }
            sent.insert(key)
            bytes += size
            changes.append(change)
            included.append(key)
        }
        if blobConsentRefused {
            blobConsentRefused = false
            withdraw(confirmedAt: nowMs)
            notifyConsent(false)
            let health = config.catalog.healthTypes
            return (changes.filter { !health.contains($0.type) }, included.filter { !health.contains($0.type) })
        }
        return (changes.filter { hasAccess($0.type) }, included.filter { hasAccess($0.type) })
    }

    private var blobConsentRefused = false

    private func prepare(_ pending: RecordMirror.Pending) async -> SyncRequest.Change? {
        let key = pending.key
        let blobFields = config.catalog[key.type]?.blobFields ?? [:]
        var set: [String: JSONValue] = [:], clocks: [String: String] = [:]
        for (field, entry) in pending.fields {
            if blobFields[field] != nil, let ref = entry.value.blobReference {
                switch await upload(ref, key: key, field: field) {
                case .ready: break
                case .notYet: continue
                case .failed: return nil
                }
            }
            set[field] = entry.value
            clocks[field] = entry.clock.clock
        }
        guard !set.isEmpty || pending.delete != nil else { return nil }
        return SyncRequest.Change(type: key.type, id: key.id, set: set, clocks: clocks, delete: pending.delete?.clock)
    }

    private enum UploadOutcome { case ready, notYet, failed }

    private var blobsSentThisPass = 0

    private func uploadAhead(_ keys: [RecordKey]) async {
        var jobs: [(ref: BlobReference, key: RecordKey, field: String)] = []
        var shas = Set<String>()
        for key in keys {
            guard let blobFields = config.catalog[key.type]?.blobFields, !blobFields.isEmpty,
                  let pending = read({ try $0.pending(key) }) ?? nil else { continue }
            for (field, entry) in pending.fields where blobFields[field] != nil {
                guard let ref = entry.value.blobReference, read({ try $0.isUploaded(ref.sha256) }) != true,
                      shas.insert(ref.sha256).inserted else { continue }
                jobs.append((ref, key, field))
            }
        }
        guard jobs.count > 1 else { return }
        let most = max(1, config.uploadsAtOnce)
        await withTaskGroup(of: Void.self) { group in
            var running = 0
            for job in jobs {
                if running >= most {
                    await group.next()
                    running -= 1
                }
                group.addTask { _ = await self.upload(job.ref, key: job.key, field: job.field) }
                running += 1
            }
        }
    }

    private func backoff(_ attempts: Int) -> Int64 {
        Int64(min(config.blobRetryBase * pow(2.0, Double(max(0, attempts - 1))), 1_800) * 1000)
    }

    private func upload(_ ref: BlobReference, key: RecordKey, field: String) async -> UploadOutcome {
        if read({ try $0.isUploaded(ref.sha256) }) == true { return .ready }
        guard hasAccess(key.type), nowMs >= blobRetryAfter else { return .failed }
        if blobConsentRefused, config.catalog[key.type]?.isHealth == true { return .failed }
        if read({ try $0.isBlobRefused(key, field: field, sha: ref.sha256) }) == true { return .notYet }
        if let wait = blobBackoff[ref.sha256], wait.notBefore > nowMs { return .failed }
        guard let adapter = adapters[key.type] else { return .notYet }
        let file = await MainActor.run { adapter.adapter.blobFile(key.type, id: key.id, field: field, sha: ref.sha256) }
        guard let file else { return .notYet }
        do {
            guard hasAccess(key.type) else { return .failed }
            try await transport.putBlob(sha256: ref.sha256, file: file, type: key.type)
            blobBackoff[ref.sha256] = nil
            blobsSentThisPass += 1
            saveMeta { tx in
                try tx.setUploaded(ref.sha256, true)
                try tx.setLocalBlob(key, field: field, sha: ref.sha256)
            }
            return .ready
        } catch let error as SyncTransportError where error.isConsent {
            blobConsentRefused = true
            log("blob for \(key.type) \(key.id).\(field) refused for want of the Health consent")
            return .failed
        } catch SyncTransportError.status(507, "storage_limit") {
            blobRetryAfter = nowMs + 900_000
            log("Cloud file storage is full. Uploads will retry in 15 minutes.")
            return .failed
        } catch let error as SyncTransportError where error.isPermanent {
            saveMeta { try $0.refuseBlob(key, field: field, sha: ref.sha256, reason: "\(error)", at: self.nowMs) }
            log("blob for \(key.type) \(key.id).\(field) refused: \(error); its field waits for the next change")
            return .notYet
        } catch {
            let attempts = (blobBackoff[ref.sha256]?.attempts ?? 0) + 1
            blobBackoff[ref.sha256] = (attempts, nowMs + backoff(attempts))
            log("blob for \(key.type) \(key.id).\(field) didn't go up (try \(attempts)), its record waits: \(error)")
            return .failed
        }
    }

    private func refuseLocally(_ key: RecordKey, reason: String) {
        saveMeta { tx in
            try tx.dropPending(key)
            try tx.rejectSeed(key)
            try tx.refuse(key, reason: reason, at: self.nowMs)
        }
        log("\(key.type) \(key.id) refused: \(reason)")
        tellRefused([(key, reason)])
    }

    private func tellRefused(_ refusals: [(RecordKey, String)]) {
        let byAdapter = refusals.compactMap { key, reason in adapters[key.type].map { ($0, key, reason) } }
        guard !byAdapter.isEmpty else { return }
        Task { @MainActor in
            for (adapter, key, reason) in byAdapter { adapter.adapter.refused(type: key.type, id: key.id, reason: reason) }
        }
    }

    private struct Outcome {
        var restamped: Set<RecordKey> = []
        var restart = false
    }

    private func process(_ answer: SyncAnswer, sentAt: Date, receivedAt: Date) async -> Outcome {
        clock.learn(serverNow: answer.now, sent: sentAt, received: receivedAt)
        if let answered = answer.epoch, answered != epoch {
            if epoch != nil {
                startOver(epoch: answered)
                await reportStorageHolds()
                return Outcome(restart: true)
            }
            epoch = answered
            saveMeta { try $0.setMeta(Meta.epoch, answered) }
        }
        if let health = answer.consents?.health { takeConsent(health, sentAt: sentAt, receivedAt: receivedAt) }

        var deliver: [String: [String]] = [:]
        var tooFast: [RecordKey] = []
        var refusals: [(RecordKey, String)] = []
        var restored = false
        let catalog = config.catalog
        let health = catalog.healthTypes
        saveMeta { tx in
            for applied in answer.applied {
                let key = RecordKey(type: applied.type, id: applied.id)
                applied.clocks.values.forEach { self.clock.observe($0, fromService: true) }
                if let deleted = applied.deleted { self.clock.observe(deleted, fromService: true) }
                try tx.acknowledge(key, clocks: applied.clocks, deleted: applied.deleted)
                try tx.clearSeedPending(key)
            }
            for rejected in answer.rejected {
                let key = RecordKey(type: rejected.type, id: rejected.id)
                self.log("\(rejected.type) \(rejected.id) refused: \(rejected.reason)")
                switch rejected.reason {
                case "blob_missing":
                    for (field, entry) in try tx.pending(key)?.fields ?? [:] where catalog[key.type]?.blobFields[field] != nil {
                        if let sha = entry.value.blobReference?.sha256 { try tx.setUploaded(sha, false) }
                    }
                case "storage_limit":
                    self.storageRetries[key] = self.nowMs + self.config.storageRetryMilliseconds
                case "consent":
                    break
                case "clock":
                    tooFast.append(key)
                default:
                    try tx.dropPending(key)
                    try tx.rejectSeed(key)
                    try tx.refuse(key, reason: rejected.reason, at: self.nowMs)
                    refusals.append((key, rejected.reason))
                }
            }
            for record in answer.changes {
                let key = RecordKey(type: record.type, id: record.id)
                record.clocks.values.forEach { self.clock.observe($0, fromService: true) }
                if let deleted = record.deleted { self.clock.observe(deleted, fromService: true) }
                let kind = catalog[record.type]?.merge ?? .field
                let current = try tx.record(key)
                let server = RecordState(fields: record.fields, clocks: record.clocks, deleted: record.deleted)
                let (merged, changed) = RecordMerge.join(current?.state, server, kind: kind)
                try tx.save(RecordMirror.Stored(key: key, state: merged, seq: record.seq,
                                               localEncoding: current?.localEncoding, waiting: current?.waiting ?? .no))
                if health.contains(record.type) { self.healthRows = true }
                if let deleted = record.deleted { try tx.acknowledge(key, clocks: [:], deleted: deleted) }
                if changed || current == nil || current?.waiting == .redeliver {
                    deliver[record.type, default: []].append(record.id)
                }
            }
            if let head = answer.head, head < self.cursor {
                self.log("the space's head \(head) is behind this device's cursor \(self.cursor): restored; reading from the start and sending what this device holds")
                self.cursor = 0
                try tx.setMeta(Meta.cursor, Int64(0))
                restored = true
            }
            if let next = answer.next, next > self.cursor {
                self.cursor = next
                try tx.setMeta(Meta.cursor, next)
            }
            try tx.setMeta(Meta.hlc, self.clock.state)
        }
        if answer.rejected.contains(where: { $0.reason == "consent" }), healthConsent || healthRows {
            withdraw(confirmedAt: HLCClock.ms(receivedAt))
            notifyConsent(false)
        }
        if restored { resendEverything() }
        var outcome = Outcome()
        if !tooFast.isEmpty { outcome.restamped = restampTooFast(serverNow: answer.now, refused: tooFast.count) }
        if answer.rejected.contains(where: { $0.reason == "storage_limit" }) {
            log("Cloud storage limit reached. Affected records will retry in \(config.storageRetryMilliseconds / 1_000) seconds.")
            await reportStorageHolds()
        }
        tellRefused(refusals)
        for type in deliver.keys.sorted() {
            let taken = await deliverRecords(type: type, ids: deliver[type]!)
            if taken > 0 {
                for child in catalog.replayed(after: type) { await replayWaiting(type: child, only: nil) }
            }
        }
        return outcome
    }

    private func takeConsent(_ granted: Bool, sentAt: Date, receivedAt: Date) {
        if !granted {
            if healthConsent || healthRows {
                withdraw(confirmedAt: HLCClock.ms(receivedAt))
                notifyConsent(false)
            } else if consentWithdrawnAt != nil, withdrawalConfirmedAt == nil {
                withdrawalConfirmedAt = HLCClock.ms(receivedAt)
                saveMeta { try $0.setMeta(Meta.withdrawalConfirmedAt, self.withdrawalConfirmedAt) }
            }
            return
        }
        guard !healthConsent else { return }
        if consentWithdrawnAt != nil {
            guard let confirmed = withdrawalConfirmedAt, HLCClock.ms(sentAt) > confirmed else { return }
        }
        healthConsent = true
        consentWithdrawnAt = nil
        withdrawalConfirmedAt = nil
        saveMeta { tx in
            try tx.setMeta(Meta.healthConsent, true)
            try tx.setMeta(Meta.consentWithdrawnAt, Optional<Int64>.none)
            try tx.setMeta(Meta.withdrawalConfirmedAt, Optional<Int64>.none)
        }
        passAgain = true
        notifyConsent(true)
    }

    private func restampTooFast(serverNow: Int64, refused: Int) -> Set<RecordKey> {
        let most = serverNow + HLCClock.mostAhead
        let clock = self.clock
        let now = config.now()
        var restamped = Set<RecordKey>()
        saveMeta { tx in
            for key in try tx.pendingKeys() {
                let moved = try tx.restamp(key, offset: clock.state.offset) {
                    clock.restamped($0.clock, offsetAtIssue: $0.offset, mostMs: most, now: now)
                }
                if moved { restamped.insert(key) }
            }
        }
        self.clock.lower(mostMs: most)
        saveMeta { try $0.setMeta(Meta.hlc, self.clock.state) }
        log("\(refused) record(s) refused for a fast clock: \(restamped.count) stamped again (offset \(self.clock.state.offset) ms)")
        return restamped
    }

    private func startOver(epoch new: String) {
        log("the space was started over (epoch \(epoch ?? "?") → \(new)): seeding again from the stores")
        saveMeta { try $0.clearForNewEpoch() }
        epoch = new
        cursor = 0
        storageRetries.removeAll()
        wantSeed.formUnion(seeded.union(awaitingPhoneSet))
        seeded = []
        awaitingPhoneSet = []
        seedAcknowledgedReported = false
        healthRows = false
        blobBackoff = [:]
        saveMeta { tx in
            try tx.setMeta(Meta.epoch, new)
            try tx.setMeta(Meta.cursor, Int64(0))
            try tx.setMeta(Meta.wantSeed, self.wantSeed)
            try tx.setMeta(Meta.seeded, self.seeded)
            try tx.setMeta(Meta.awaitingPhoneSet, self.awaitingPhoneSet)
            try tx.setMeta(Meta.seedAcknowledged, false)
            try tx.setMeta(Meta.touchedAwaiting, Optional<[String: Set<String>]>.none)
        }
    }

    private func resendEverything() {
        let offset = clock.state.offset
        saveMeta { tx in
            for record in try tx.allRecords() where self.mayWrite(record.key.type) {
                for (field, value) in record.state.fields {
                    guard let at = record.state.clocks[field] else { continue }
                    try tx.enqueue(record.key, fields: [field: value], clock: at, offset: offset)
                }
                if let deleted = record.state.deleted { try tx.enqueueDelete(record.key, clock: deleted, offset: offset) }
            }
        }
        passAgain = true
    }

    @discardableResult
    private func deliverRecords(type: String, ids: [String]) async -> Int {
        guard !ids.isEmpty, !stopped else { return 0 }
        guard hasAccess(type), let adapter = adapters[type], seeded.contains(type),
              let stored = read({ try $0.records(type: type, ids: ids) }) else {
            saveMeta { tx in
                for id in ids {
                    let key = RecordKey(type: type, id: id)
                    if try tx.record(key)?.waiting != .refused { try tx.setWaiting(key, .redeliver) }
                }
            }
            return 0
        }
        let intents = self.intents
        let kept = journal?.ids(type: type) ?? []
        let visible = stored.filter(\.state.isVisible).map { (id: $0.key.id, fields: $0.state.fields) }
        let gone = stored.filter { !$0.state.isVisible }.map(\.key.id)
        let outcome = await MainActor.run { () -> DeliveryOutcome in
            let editedHere = intents.pendingIDs(type).union(kept)
            let applying = visible.filter { !editedHere.contains($0.id) }
            let removing = gone.filter { !editedHere.contains($0) }
            intents.suppress(type, Set(applying.map(\.id)).union(removing))
            defer { intents.suppress(type, []) }
            let results = applying.isEmpty ? [:] : adapter.adapter.apply(type, records: applying)
            if !removing.isEmpty { adapter.adapter.remove(type, ids: removing) }
            let taken = Set(applying.map(\.id).filter { results[$0] ?? false })
            let kept = applying.isEmpty ? [] : adapter.adapter.keptOwn(type).intersection(taken)
            let items = taken.isEmpty ? [:] : adapter.adapter.items(type, ids: taken)
            return DeliveryOutcome(taken: taken, refused: Set(applying.map(\.id)).subtracting(taken),
                                   removed: Set(removing), deferred: editedHere.intersection(ids), kept: kept, items: items)
        }
        let encoded = outcome.items.compactMapValues { try? CanonicalJSON.fields(of: $0) }
        let eager = (config.catalog[type]?.blobFields ?? [:]).filter { $0.value == .eager }.map(\.key)
        saveMeta { tx in
            for record in stored where outcome.taken.contains(record.key.id) {
                try tx.setWaiting(record.key, .no)
                try tx.setLocalEncoding(record.key, outcome.kept.contains(record.key.id)
                                        ? record.state.fields : encoded[record.key.id])
                for field in eager {
                    guard let sha = record.state.fields[field]?.blobReference?.sha256,
                          try tx.localBlob(record.key, field: field) != sha else { continue }
                    try tx.want(record.key, field: field, sha: sha)
                }
            }
            for id in outcome.removed {
                let key = RecordKey(type: type, id: id)
                try tx.setWaiting(key, .no)
                try tx.setLocalEncoding(key, nil)
            }
            for id in outcome.refused { try tx.setWaiting(RecordKey(type: type, id: id), .refused) }
            for id in outcome.deferred { try tx.setWaiting(RecordKey(type: type, id: id), .redeliver) }
        }
        if !outcome.kept.isEmpty {
            log("\(type): the store kept its own copy of \(outcome.kept.count) record(s); they go up")
            changed(type: type, ids: outcome.kept.sorted())
            passAgain = true
        }
        return outcome.taken.count
    }

    private struct DeliveryOutcome: Sendable {
        var taken: Set<String>, refused: Set<String>, removed: Set<String>, deferred: Set<String>, kept: Set<String>
        var items: [String: any Encodable & Sendable]
    }

    private func replayWaiting(type: String, only state: RecordMirror.Waiting?) async {
        guard let ids = read({ try $0.waitingIDs(type: type, state) }), !ids.isEmpty else { return }
        for start in stride(from: 0, to: ids.count, by: config.batchSize) {
            await deliverRecords(type: type, ids: Array(ids[start..<min(start + config.batchSize, ids.count)]))
        }
    }

    private func kickBlobDrain() {
        guard blobDrain == nil, !stopped else { return }
        blobDrain = Task { [weak self] in await self?.drainBlobs() }
    }

    func blobsSettled() async {
        kickBlobDrain()
        await blobDrain?.value
    }

    private func drainBlobs() async {
        let most = max(1, config.downloadsAtOnce)
        while !stopped, !Task.isCancelled {
            guard let due = read({ try $0.dueBlobs(now: self.nowMs, limit: 20) }), !due.isEmpty else { break }
            await withTaskGroup(of: Void.self) { group in
                var running = 0
                for wanted in due {
                    guard !stopped, !Task.isCancelled else { break }
                    if running >= most {
                        await group.next()
                        running -= 1
                    }
                    guard !stopped, !Task.isCancelled else { break }
                    group.addTask { await self.fetch(wanted) }
                    running += 1
                }
            }
        }
        blobDrain = nil
        blobWake?.cancel()
        if !stopped, let next = read({ try $0.nextBlobDue() }) ?? nil {
            let wait = max(0, next - nowMs)
            blobWake = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled else { return }
                await self?.kickBlobDrain()
            }
        }
    }

    private func fetch(_ wanted: RecordMirror.WantedBlob) async {
        let key = wanted.key
        let current = read { tx in (try tx.record(key)?.state.fields[wanted.field]?.blobReference?.sha256, try tx.localBlob(key, field: wanted.field)) }
        guard let current, current.0 == wanted.sha, current.1 != wanted.sha else {
            saveMeta { try $0.blobFetched(wanted) }
            return
        }
        guard hasAccess(key.type) else {
            saveMeta { try $0.blobFailed(wanted, notBefore: self.nowMs + 60_000) }
            return
        }
        guard let adapter = adapters[key.type] else {
            saveMeta { try $0.blobFailed(wanted, notBefore: self.nowMs + backoff(wanted.attempts + 1)) }
            return
        }
        do {
            let file = try await transport.getBlob(sha256: wanted.sha)
            defer { try? FileManager.default.removeItem(at: file) }
            guard !stopped, read({ try $0.record(key)?.state.fields[wanted.field]?.blobReference?.sha256 }) == wanted.sha else { return }
            try await adapter.adapter.installBlob(key.type, id: key.id, field: wanted.field, file: file)
            guard !stopped, read({ try $0.record(key)?.state.fields[wanted.field]?.blobReference?.sha256 }) == wanted.sha else { return }
            saveMeta { tx in
                try tx.setLocalBlob(key, field: wanted.field, sha: wanted.sha)
                try tx.blobFetched(wanted)
            }
        } catch {
            log("blob for \(key.type) \(key.id).\(wanted.field) didn't come down (try \(wanted.attempts + 1)): \(error)")
            saveMeta { try $0.blobFailed(wanted, notBefore: self.nowMs + backoff(wanted.attempts + 1)) }
        }
    }

    func ensureBlob(type: String, id: String, field: String) async -> Bool {
        guard hasAccess(type) else { return false }
        let key = RecordKey(type: type, id: id)
        guard let record = read({ try $0.record(key) }) ?? nil, let ref = record.state.fields[field]?.blobReference else { return false }
        if read({ try $0.localBlob(key, field: field) }) == ref.sha256 { return true }
        guard let adapter = adapters[type] else { return false }
        do {
            let file = try await transport.getBlob(sha256: ref.sha256)
            defer { try? FileManager.default.removeItem(at: file) }
            guard !stopped, read({ try $0.record(key)?.state.fields[field]?.blobReference?.sha256 }) == ref.sha256 else { return false }
            try await adapter.adapter.installBlob(type, id: id, field: field, file: file)
            guard !stopped, read({ try $0.record(key)?.state.fields[field]?.blobReference?.sha256 }) == ref.sha256 else { return false }
            saveMeta { try $0.setLocalBlob(key, field: field, sha: ref.sha256) }
            return true
        } catch {
            log("blob for \(type) \(id).\(field) didn't come down: \(error)")
            return false
        }
    }

    private func hasAccess(_ type: String) -> Bool {
        !(type.hasPrefix("food.") || type.hasPrefix("health.")) || config.bodyAccess()
    }

    private func mayWrite(_ type: String) -> Bool {
        guard hasAccess(type) else { return false }
        guard let entry = config.catalog[type] else { return false }
        if entry.isHealth && !healthConsent { return false }
        if entry.writers == .hub && !config.isHub { return false }
        return true
    }

    private func encode(_ item: any Encodable & Sendable, _ key: RecordKey) -> [String: JSONValue]? {
        do {
            let (fields, nonFinite) = try CanonicalJSON.fieldsReporting(of: item)
            if !nonFinite.isEmpty {
                log("\(key.type) \(key.id): not a finite number at \(nonFinite.joined(separator: ", ")), sent as null")
            }
            return fields
        } catch {
            log("\(key.type) \(key.id) didn't encode: \(error)")
            return nil
        }
    }

    private func resendRefusalsTheAppNowEncodesDifferently() async {
        let unchecked = seeded.filter { !refusalsRechecked.contains($0) && mayWrite($0) && adapters[$0] != nil }
        guard !unchecked.isEmpty else { return }
        refusalsRechecked.formUnion(unchecked)
        let refused = (read { try $0.refusedKeys() } ?? []).filter { unchecked.contains($0.type) }
        for type in Set(refused.map(\.type)).sorted() {
            guard let adapter = adapters[type] else { continue }
            let ids = Set(refused.filter { $0.type == type }.map(\.id))
            let items = await MainActor.run { adapter.adapter.items(type, ids: ids) }
            let moved = items.keys.sorted().filter { id in
                let key = RecordKey(type: type, id: id)
                guard let item = items[id], let encoding = encode(item, key) else { return false }
                let refusedEncoding = read { try $0.record(key)?.localEncoding } ?? nil
                return refusedEncoding != encoding
            }
            guard !moved.isEmpty else { continue }
            _ = intents.note(type, moved, .changed)
            log("\(type): \(moved.count) refused record(s) read differently now, sent again")
        }
    }

    private struct LocalWork: @unchecked Sendable {
        var type: String
        var intents: [String: LocalIntents.Entry]
        var items: [String: any Encodable & Sendable]
    }

    private struct TakenEdits: @unchecked Sendable {
        var work: [LocalWork]
        var touched: [String: Set<String>]
        var settled: [String: [String: LocalIntents.Entry]]
    }

    private func collectLocalEdits() async {
        let paused = Set(adapters.keys.filter { !hasAccess($0) })
        let writable = Set(adapters.keys.filter { seeded.contains($0) && mayWrite($0) })
        let unseeded = Set(adapters.keys.filter { !seeded.contains($0) })
        let neverSent = Set(adapters.keys.filter { seeded.contains($0) && !mayWrite($0) })
        let healthHeld = healthConsent ? [] : config.catalog.healthTypes
        let awaiting = awaitingPhoneSet
        let adapters = self.adapters
        let intents = self.intents
        let catalog = config.catalog
        let kept = journal?.entries() ?? [:]
        let taken = await MainActor.run { () -> TakenEdits in
            var touched: [String: Set<String>] = [:]
            var settled: [String: [String: LocalIntents.Entry]] = [:]
            let all = LocalIntents.merged(intents.takeAll(), kept)
            let work = all.sorted { $0.key < $1.key }.compactMap { type, byID -> LocalWork? in
                if paused.contains(type) {
                    intents.restore(type, byID)
                    return nil
                }
                guard writable.contains(type), let adapter = adapters[type] else {
                    if unseeded.contains(type) { intents.restore(type, byID) }
                    if awaiting.contains(type) { touched[type, default: []].formUnion(byID.keys) }
                    if catalog[type] == nil || neverSent.contains(type) || healthHeld.contains(type) { settled[type] = byID }
                    return nil
                }
                let wanted = Set(byID.filter { $0.value.intent != .deleted }.map(\.key))
                return LocalWork(type: type, intents: byID, items: wanted.isEmpty ? [:] : adapter.adapter.items(type, ids: wanted))
            }
            return TakenEdits(work: work, touched: touched, settled: settled)
        }
        let work = taken.work
        if !taken.touched.isEmpty {
            saveMeta { tx in
                var kept = try tx.meta(Meta.touchedAwaiting, as: [String: Set<String>].self) ?? [:]
                for (type, ids) in taken.touched { kept[type, default: []].formUnion(ids) }
                try tx.setMeta(Meta.touchedAwaiting, kept)
            }
        }
        for (type, byID) in taken.settled { journal?.resolve(type, byID.mapValues(\.gen)) }
        for unit in work {
            let kind = config.catalog[unit.type]?.merge ?? .field
            let ids = unit.intents.keys.sorted()
            for start in stride(from: 0, to: ids.count, by: config.batchSize) {
                let chunk = Array(ids[start..<min(start + config.batchSize, ids.count)])
                let inChunk = Set(chunk)
                let encodings = Dictionary(uniqueKeysWithValues: chunk.compactMap { id -> (String, [String: JSONValue])? in
                    guard let item = unit.items[id], let fields = encode(item, RecordKey(type: unit.type, id: id)) else { return nil }
                    return (id, fields)
                })
                do {
                    try mirror.write { tx in
                        for id in chunk {
                            try self.collect(RecordKey(type: unit.type, id: id), intent: unit.intents[id]!.intent,
                                             encoding: encodings[id], kind: kind, tx: tx)
                        }
                        try tx.setMeta(Meta.hlc, self.clock.state)
                    }
                    journal?.resolve(unit.type, unit.intents.filter { inChunk.contains($0.key) }.mapValues(\.gen))
                } catch {
                    log("couldn't write \(chunk.count) \(unit.type) edit(s) to the mirror, kept for the next pass: \(error)")
                    intents.restore(unit.type, unit.intents.filter { inChunk.contains($0.key) })
                }
            }
        }
    }

    private func collect(_ key: RecordKey, intent: LocalIntents.Intent, encoding: [String: JSONValue]?,
                         kind: RecordMerge.Kind, tx: MirrorTransaction) throws {
        let stored = try tx.record(key)
        let wasRefused = try tx.isRefused(key)
        try tx.clearRefusals(key)
        switch intent {
        case .deleted:
            guard let stored, stored.state.isVisible else { return }
            let d = clock.issue(now: config.now()).text
            let (state, _) = RecordMerge.apply(RecordChange(delete: d), to: stored.state, kind: kind)
            try tx.save(RecordMirror.Stored(key: key, state: state, seq: stored.seq, localEncoding: nil, waiting: .no))
            try tx.enqueueDelete(key, clock: d, offset: clock.state.offset)
        case .changed, .offered:
            guard let encoding else { return }
            let diff = FieldDiff.changes(from: wasRefused ? nil : previous(stored), to: encoding)
            guard !diff.isEmpty else { return }
            let at = intent == .offered ? HLC.fixed(0, device: config.device).text : clock.issue(now: config.now()).text
            try write(key, fields: diff.fields, clock: at, encoding: encoding, over: stored, kind: kind, tx: tx)
        }
    }

    private func previous(_ stored: RecordMirror.Stored?) -> [String: JSONValue]? {
        guard let stored else { return nil }
        if let encoding = stored.localEncoding { return encoding }
        guard !stored.state.isVisible else { return nil }
        return stored.state.fields.filter { !$0.value.isNull }
    }

    private func write(_ key: RecordKey, fields: [String: JSONValue], clock at: String, encoding: [String: JSONValue],
                       over stored: RecordMirror.Stored?, kind: RecordMerge.Kind, tx: MirrorTransaction,
                       seed: Bool = false) throws {
        let change = RecordChange(set: fields, clocks: fields.mapValues { _ in at })
        let (state, _) = RecordMerge.apply(change, to: stored?.state, kind: kind)
        let lost = fields.contains { state.fields[$0.key] != $0.value }
        try tx.save(RecordMirror.Stored(key: key, state: state, seq: stored?.seq, localEncoding: encoding,
                                       waiting: lost ? .redeliver : (stored?.waiting ?? .no)))
        try tx.enqueue(key, fields: fields, clock: at, offset: clock.state.offset)
        if seed { try tx.addSeedPending(key) }
        if config.catalog[key.type]?.isHealth == true { healthRows = true }
        let blobFields = config.catalog[key.type]?.blobFields ?? [:]
        for (field, value) in encoding where blobFields[field] != nil {
            if let sha = value.blobReference?.sha256 { try tx.setLocalBlob(key, field: field, sha: sha) }
        }
    }

    private func seedWaitingTypes() async {
        for type in wantSeed.sorted() {
            guard let entry = config.catalog[type] else { wantSeed.remove(type); continue }
            guard let adapter = adapters[type] else { continue }
            if !hasAccess(type) || (entry.isHealth && !healthConsent) { continue }
            if entry.writers == .hub && !config.isHub {
                finishSeeding(type)
                continue
            }
            var mode = entry.seed
            if !config.isHub, !seedsWithoutHub.contains(type) {
                switch hub {
                case .unknown: continue
                case .seeded(let types) where !types.contains(type): continue
                case .seeded:
                    if mode == .phoneSet {
                        wantSeed.remove(type)
                        awaitingPhoneSet.insert(type)
                        saveMeta { tx in
                            try tx.setMeta(Meta.wantSeed, self.wantSeed)
                            try tx.setMeta(Meta.awaitingPhoneSet, self.awaitingPhoneSet)
                        }
                        continue
                    }
                case .none:
                    break
                }
            }
            if mode == .phoneSet { mode = .edited }
            await joinAccount(type: type, adapter: adapter)
            let snapshot = await takeSeedSnapshot(type: type, adapter: adapter, ids: nil)
            seedItems(type: type, snapshot: snapshot, mode: mode, trackAcknowledgement: true)
            finishSeeding(type)
            log("seeded \(type): \(snapshot.items.count) item(s)")
        }
    }

    private func joinAccount(type: String, adapter: AdapterRef) async {
        guard let stored = read({ try $0.records(type: type) }), !stored.isEmpty else { return }
        let records = stored.map { AccountRecord(id: $0.key.id, fields: $0.state.fields, isDeleted: !$0.state.isVisible) }
        let intents = self.intents
        let kept = journal?.entries()[type] ?? [:]
        await MainActor.run {
            let deletedHere = intents.deletedIDs(type).union(kept.filter { $0.value.intent == .deleted }.keys)
            let gone = adapter.adapter.joinAccount(type, records: records, deletedHere: deletedHere)
            if !gone.isEmpty { intents.note(type, gone.sorted(), .deleted) }
        }
    }

    private func finishSeeding(_ type: String) {
        wantSeed.remove(type)
        seeded.insert(type)
        saveMeta { tx in
            try tx.setMeta(Meta.wantSeed, self.wantSeed)
            try tx.setMeta(Meta.seeded, self.seeded)
        }
    }

    private func seedArrivals() async {
        let waiting = arrivals
        arrivals = [:]
        for (type, ids) in waiting.sorted(by: { $0.key < $1.key }) {
            guard hasAccess(type) else {
                arrivals[type, default: []].formUnion(ids)
                continue
            }
            guard let entry = config.catalog[type], let adapter = adapters[type], mayWrite(type) else { continue }
            let snapshot = await takeSeedSnapshot(type: type, adapter: adapter, ids: ids)
            seedItems(type: type, snapshot: snapshot, mode: entry.seed == .phoneSet ? .edited : entry.seed,
                      trackAcknowledgement: false)
        }
    }

    private struct SeedSnapshot: Sendable {
        var items: [String: any Encodable & Sendable]
        var dates: [String: Date]
        var ranks: [String: Int]
        var defaults: [String: JSONValue]?
    }

    private func takeSeedSnapshot(type: String, adapter: AdapterRef, ids: Set<String>?) async -> SeedSnapshot {
        await MainActor.run {
            let items = ids.map { adapter.adapter.items(type, ids: $0) } ?? adapter.adapter.snapshot(type)
            var dates: [String: Date] = [:], ranks: [String: Int] = [:]
            for id in items.keys {
                if let date = adapter.adapter.seedClock(type, id: id) { dates[id] = date }
                let rank = adapter.adapter.seedRank(type, id: id)
                if rank != 0 { ranks[id] = rank }
            }
            return SeedSnapshot(items: items, dates: dates, ranks: ranks, defaults: adapter.adapter.defaultEncoding(type))
        }
    }

    private func seedItems(type: String, snapshot: SeedSnapshot, mode: DataCatalog.Seed, trackAcknowledgement: Bool) {
        let kind = config.catalog[type]?.merge ?? .field
        let lowClock = HLC.fixed(config.isHub ? 1 : 0, device: config.device).text
        let ids = snapshot.items.keys.sorted()
        for start in stride(from: 0, to: ids.count, by: config.batchSize) {
            let chunk = ids[start..<min(start + config.batchSize, ids.count)]
            let encodings = Dictionary(uniqueKeysWithValues: chunk.compactMap { id -> (String, [String: JSONValue])? in
                encode(snapshot.items[id]!, RecordKey(type: type, id: id)).map { (id, $0) }
            })
            saveMeta { tx in
                for id in chunk {
                    guard let encoding = encodings[id] else { continue }
                    let key = RecordKey(type: type, id: id)
                    let stored = try tx.record(key)
                    var fields = FieldDiff.changes(from: self.previous(stored), to: encoding).fields
                    let at: String
                    if mode == .default {
                        if let defaults = snapshot.defaults {
                            fields = fields.filter { field, value in
                                defaults[field].map { CanonicalJSON.string($0) != CanonicalJSON.string(value) } ?? true
                            }
                        }
                        at = lowClock
                    } else if let date = snapshot.dates[id] {
                        let hlc = HLC(ms: self.clock.seedMs(date, now: self.config.now()), counter: snapshot.ranks[id] ?? 0,
                                      device: self.config.device)
                        self.clock.observe(hlc.text)
                        at = hlc.text
                    } else {
                        at = lowClock
                    }
                    if fields.isEmpty {
                        var kept = stored ?? RecordMirror.Stored(key: key, state: RecordState(), seq: nil, localEncoding: nil, waiting: .no)
                        kept.localEncoding = encoding
                        try tx.save(kept)
                        continue
                    }
                    try self.write(key, fields: fields, clock: at, encoding: encoding, over: stored, kind: kind,
                                   tx: tx, seed: trackAcknowledgement)
                }
                try tx.setMeta(Meta.hlc, self.clock.state)
            }
        }
    }

    private func tellPullCompleted() async {
        let refs = adapters.filter { seeded.contains($0.key) }
        guard !refs.isEmpty else { return }
        await MainActor.run {
            for (type, ref) in refs.sorted(by: { $0.key < $1.key }) { ref.adapter.pullCompleted(type) }
        }
    }

    private func adoptPhoneSets() async {
        for type in awaitingPhoneSet.sorted() {
            guard let adapter = adapters[type], let serverIDs = read({ try $0.ids(type: type) }) else { continue }
            if serverIDs.isEmpty {
                guard case .seeded(let types) = hub, types.contains(type) else { continue }
                let snapshot = await takeSeedSnapshot(type: type, adapter: adapter, ids: nil)
                seedItems(type: type, snapshot: snapshot, mode: .edited, trackAcknowledgement: true)
                awaitingPhoneSet.remove(type)
                saveMeta { tx in
                    try tx.setMeta(Meta.awaitingPhoneSet, self.awaitingPhoneSet)
                    var kept = try tx.meta(Meta.touchedAwaiting, as: [String: Set<String>].self) ?? [:]
                    kept[type] = nil
                    try tx.setMeta(Meta.touchedAwaiting, kept)
                }
                finishSeeding(type)
                log("the phone's \(type) set is empty: seeded this device's \(snapshot.items.count)")
                passAgain = true
                continue
            }
            let intents = self.intents
            let keptTouched = ((read({ try $0.meta(Meta.touchedAwaiting, as: [String: Set<String>].self) }) ?? nil)?[type] ?? [])
                .union(journal?.ids(type: type) ?? [])
            let (drop, touched) = await MainActor.run { () -> ([String], Set<String>) in
                let touched = intents.pendingIDs(type).union(keptTouched)
                let drop = Set(adapter.adapter.snapshot(type).keys).subtracting(serverIDs).subtracting(touched).sorted()
                intents.suppress(type, Set(drop))
                defer { intents.suppress(type, []) }
                if !drop.isEmpty { adapter.adapter.remove(type, ids: drop) }
                return (drop, touched)
            }
            awaitingPhoneSet.remove(type)
            saveMeta { tx in
                var kept = try tx.meta(Meta.touchedAwaiting, as: [String: Set<String>].self) ?? [:]
                kept[type] = nil
                try tx.setMeta(Meta.touchedAwaiting, kept)
            }
            let kept = touched.subtracting(serverIDs)
            if !kept.isEmpty {
                let snapshot = await takeSeedSnapshot(type: type, adapter: adapter, ids: kept)
                seedItems(type: type, snapshot: snapshot, mode: .edited, trackAcknowledgement: true)
                passAgain = true
            }
            seeded.insert(type)
            saveMeta { tx in
                try tx.setMeta(Meta.awaitingPhoneSet, self.awaitingPhoneSet)
                try tx.setMeta(Meta.seeded, self.seeded)
            }
            log("took the phone's \(type) set; dropped \(drop.count) of this device's own, kept \(kept.count) touched here")
            await replayWaiting(type: type, only: nil)
        }
    }

    private func computeIsSeeded() -> Bool {
        let waitingTypes = wantSeed.filter { type in
            !(config.catalog[type]?.isHealth == true && !healthConsent)
        }
        guard waitingTypes.isEmpty, !seeded.isEmpty, let counts = read({ try $0.seedCounts() }) else { return false }
        return counts.waiting == 0 && counts.rejected == 0
    }

    private func reportSeedIfAcknowledged() async {
        guard !seedAcknowledgedReported, computeIsSeeded() else { return }
        seedAcknowledgedReported = true
        saveMeta { try $0.setMeta(Meta.seedAcknowledged, true) }
        log("every seeded record acknowledged")
        if let handler = onSeedAcknowledged { Task { await handler() } }
    }

    private func withdraw(confirmedAt: Int64?) {
        let health = config.catalog.healthTypes
        healthConsent = false
        healthRows = false
        consentWithdrawnAt = consentWithdrawnAt ?? nowMs
        if let confirmedAt { withdrawalConfirmedAt = max(withdrawalConfirmedAt ?? 0, confirmedAt) }
        wantSeed.formUnion(seeded.intersection(health).filter { adapters[$0] != nil })
        seeded.subtract(health)
        storageRetries = storageRetries.filter { !health.contains($0.key.type) }
        saveMeta { tx in
            try tx.drop(types: health)
            try tx.setMeta(Meta.healthConsent, false)
            try tx.setMeta(Meta.consentWithdrawnAt, self.consentWithdrawnAt)
            try tx.setMeta(Meta.withdrawalConfirmedAt, self.withdrawalConfirmedAt)
            try tx.setMeta(Meta.seeded, self.seeded)
            try tx.setMeta(Meta.wantSeed, self.wantSeed)
        }
        log("no Health consent: health records stay on this device")
    }

    private func saveMeta(_ body: (MirrorTransaction) throws -> Void) {
        do { try mirror.write(body) } catch { log("mirror write failed: \(error)") }
    }

    private func read<T>(_ body: (MirrorTransaction) throws -> T) -> T? {
        do { return try mirror.read(body) } catch {
            log("mirror read failed: \(error)")
            return nil
        }
    }

    nonisolated static func failureLine(reason: String, changes: [SyncRequest.Change], error: Error) -> String {
        let status = failureStatus(error)
        guard !changes.isEmpty else { return "\(reason): sync failed (\(status)); nothing was waiting to go up" }
        let byType = Dictionary(grouping: changes, by: \.type)
        let kinds = byType.keys.sorted().map { type -> String in
            let ids = byType[type]!.map { String($0.id.prefix(8)) }.sorted()
            let more = ids.count > 5 ? " +\(ids.count - 5)" : ""
            return "\(type) ×\(ids.count) (\(ids.prefix(5).joined(separator: ", "))\(more))"
        }
        return "\(reason): sync failed (\(status)); \(changes.count) record(s) wait: \(kinds.joined(separator: "; "))"
    }

    nonisolated static func failureStatus(_ error: Error) -> String {
        if let failure = error as? URLError { return "network error \(failure.code.rawValue)" }
        guard let failure = error as? SyncTransportError else { return String(describing: error) }
        switch failure {
        case .noSession: return "no session"
        case .malformed: return "unreadable answer"
        case .status(let code, let reason): return "HTTP \(code)" + (reason.map { " \($0)" } ?? "")
        }
    }

    private nonisolated func log(_ text: String) {
        Self.logger.notice("\(text, privacy: .public)")
        config.log(text)
    }
}

struct AdapterRef: @unchecked Sendable {
    let adapter: any RecordAdapter
    init(_ adapter: any RecordAdapter) { self.adapter = adapter }
}

final class LocalIntents: @unchecked Sendable {
    enum Intent: String, Sendable { case changed, deleted, offered }

    struct Entry: Equatable, Sendable {
        var intent: Intent
        var gen: Int64
    }

    private let lock = NSLock()
    private let journal: LocalEditJournal?
    private var byType: [String: [String: Entry]] = [:]
    private var suppressed: (type: String, ids: Set<String>)?

    init(journal: LocalEditJournal? = nil) { self.journal = journal }

    @discardableResult
    func note(_ type: String, _ ids: [String], _ intent: Intent) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var noted: [String] = []
        for id in ids {
            if let suppressed, suppressed.type == type, suppressed.ids.contains(id) { continue }
            if intent == .offered, let current = byType[type]?[id], current.intent != .offered { continue }
            noted.append(id)
        }
        guard !noted.isEmpty else { return false }
        let gen = journal?.note(type, noted, intent) ?? 0
        for id in noted { byType[type, default: [:]][id] = Entry(intent: intent, gen: gen) }
        return true
    }

    static func merged(_ memory: [String: [String: Entry]], _ kept: [String: [String: Entry]]) -> [String: [String: Entry]] {
        var out = kept
        for (type, byID) in memory {
            for (id, entry) in byID {
                out[type, default: [:]][id] = out[type]?[id].map { combine(entry, $0) } ?? entry
            }
        }
        return out
    }

    static func combine(_ memory: Entry, _ kept: Entry) -> Entry {
        let (older, newer) = memory.gen > kept.gen ? (kept, memory) : (memory, kept)
        let intent = newer.intent == .offered && older.intent != .offered ? older.intent : newer.intent
        return Entry(intent: intent, gen: newer.gen)
    }

    func isSuppressed(_ type: String, _ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let suppressed else { return false }
        return suppressed.type == type && suppressed.ids.contains(id)
    }

    func suppress(_ type: String, _ ids: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        suppressed = ids.isEmpty ? nil : (type, ids)
    }

    func restore(_ type: String, _ intents: [String: Entry]) {
        lock.lock()
        defer { lock.unlock() }
        for (id, entry) in intents where byType[type]?[id] == nil { byType[type, default: [:]][id] = entry }
    }

    func takeAll() -> [String: [String: Entry]] {
        lock.lock()
        defer { lock.unlock() }
        let taken = byType
        byType = [:]
        return taken
    }

    func deletedIDs(_ type: String) -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set((byType[type] ?? [:]).filter { $0.value.intent == .deleted }.keys)
    }

    func pendingIDs(_ type: String) -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return byType[type].map { Set($0.keys) } ?? []
    }

    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return byType.isEmpty
    }
}
